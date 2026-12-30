import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:fushi/src/sync/sync_backend.dart';

/// 退避等待注入口：生产走 [Future.delayed]，测试注入记录器以零真实等待验证退避与
/// `Retry-After`。
typedef SyncRetrySleep = Future<void> Function(Duration delay);

/// 云同步出站瞬时重试的默认总尝试次数（首次 + 最多 3 次重试）。
const int kSyncTransientMaxAttempts = 4;

/// 无 `Retry-After` 时的线性退避基数（第 n 次重试等 `backoff * n`）。
const Duration kSyncTransientRetryBackoff = Duration(milliseconds: 400);

/// 服务端 `Retry-After` 头被采信的上限。等待期间不看取消，所以取得短：最坏也只是
/// 几个半分钟；要更久的限流留给下一轮同步。
const Duration kSyncRetryAfterMaxDelay = Duration(seconds: 30);

/// 瞬时 HTTP 状态码（请求超时 / 限流 / 网关或服务端临时故障），适合有界退避重试。
///
/// 显式排除 `507 Insufficient Storage`（配额耗尽不是瞬时故障，同 `GoogleDriveError`
/// BUG-1023）以及所有非 408/429 的 4xx（400/401/403/404/409/412 等不会因盲目重试
/// 变好）。
bool isTransientSyncHttpStatus(int statusCode) =>
    statusCode == 408 ||
    statusCode == 429 ||
    statusCode == 500 ||
    statusCode == 502 ||
    statusCode == 503 ||
    statusCode == 504;

/// 解析 HTTP `Retry-After` 头（秒数或 RFC 1123 HTTP 日期），截到 `[0, maxDelay]`。
///
/// 缺失、为空或无法解析返回 `null`，调用方回落默认退避。[clock] 可注入，测试无墙钟
/// 依赖。
Duration? parseSyncRetryAfter(
  String? headerValue, {
  Duration maxDelay = kSyncRetryAfterMaxDelay,
  DateTime Function()? clock,
}) {
  final String? trimmed = headerValue?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  Duration? hinted;
  final int? seconds = int.tryParse(trimmed);
  if (seconds != null) {
    hinted = Duration(seconds: math.max(0, seconds));
  } else {
    try {
      final DateTime now = (clock ?? DateTime.now)();
      final Duration until = HttpDate.parse(trimmed).difference(now);
      hinted = until.isNegative ? Duration.zero : until;
    } on HttpException {
      hinted = null;
    } on FormatException {
      hinted = null;
    }
  }
  if (hinted == null) return null;
  return hinted > maxDelay ? maxDelay : hinted;
}

/// 瞬时 HTTP 响应失败（408 / 429 / 500 / 502 / 503 / 504，或 Dropbox 409
/// `too_many_write_operations`），可携带服务端给的 `Retry-After` 退避时长。
///
/// 供 [retryTransientSync] / [runSyncOutboundWithRetry] 识别并按 [retryAfter]（或
/// 默认退避）重试；重试耗尽后由 [runSyncOutboundWithRetry] 收口为 `isRetryable: false`
/// 的 [SyncBackendError]，避免落到 `SyncManager.syncBook` 后叠成双重重试（BUG-2169）。
class SyncTransientHttpError extends SyncBackendError {
  SyncTransientHttpError(super.message, {this.statusCode, this.retryAfter})
    : super(isRetryable: true);

  final int? statusCode;
  final Duration? retryAfter;
}

/// Whether [error] is a **transient** network/timeout failure a bounded
/// retry-with-backoff can recover from, as opposed to a permanent one (auth,
/// permission, not-found, malformed request).
///
/// Mirrors the substring taxonomy `sync_error_messages.dart` already trusts for
/// its "timeout" / "network" clauses, plus the concrete `dart:io` exception
/// types. Auth / scope / not-found / other permanent failures are explicitly
/// NOT transient: they have their own refresh / re-consent / missing-resource
/// handling and must never be silently retried (a hard sign-in-expired or 404
/// would just burn every attempt then fail the same way). This is the missing
/// classifier behind BUG-864 & BUG-2169 — a `SocketException` / `TimeoutException`
/// / `HttpException` / `ClientException` arrived unclassified and abandoned the
/// sync round with zero retries.
bool isTransientSyncError(Object error) {
  // Typed permanent / non-retryable sync errors are checked BEFORE any string
  // matching so a 404 path named "...timeout..." or a 400 body mentioning a
  // connection error can never be smuggled into the retry loop (BUG-2169).
  if (error is SyncAuthError || error is SyncNotFoundError) return false;
  if (error is SyncTransientHttpError) return true;
  if (error is SyncBackendError && !error.isRetryable) return false;
  if (error is SocketException ||
      error is TimeoutException ||
      error is HttpException ||
      error is HandshakeException ||
      error is http.ClientException) {
    return true;
  }
  final String l = error.toString().toLowerCase();
  // Permanent auth/permission failures: never retry (own handling path). Checked
  // first so a message that happens to also mention a socket cannot smuggle an
  // auth error into the retry loop.
  if (l.contains('insufficient_scope') ||
      l.contains('unauthorized') ||
      l.contains('invalid_grant') ||
      l.contains('403') && l.contains('insufficient')) {
    return false;
  }
  const List<String> transientMarkers = <String>[
    'timed out',
    'timeout',
    '信号灯超时', // Windows ERROR_SEM_TIMEOUT
    'errno = 121', // ERROR_SEM_TIMEOUT
    'errno = 110', // ETIMEDOUT
    'socketexception',
    'clientexception',
    'handshakeexception',
    'failed host lookup',
    'connection refused',
    'connection closed',
    'connection reset',
    'connection abort', // "software caused connection abort"
    'network is unreachable',
  ];
  for (final String marker in transientMarkers) {
    if (l.contains(marker)) return true;
  }
  return false;
}

/// Runs [op], retrying up to [maxAttempts] **total** attempts while the thrown
/// error passes [isTransient] (default [isTransientSyncError]). Waits
/// `[retryAfter](error)` when non-null (defaulting to [SyncTransientHttpError.retryAfter]),
/// else `backoff * attempt` (linear backoff) between tries; [sleep] is
/// injectable so tests run without real delay.
///
/// Re-throws the last error the moment attempts are exhausted OR the error is
/// non-transient, so a permanent failure surfaces immediately instead of
/// wasting the whole retry budget. The retried [op] must be idempotent — every
/// caller here is (folder ensure / list / download / overwrite-by-name upload /
/// delete), so a repeated attempt after a partial network blip is safe.
Future<T> retryTransientSync<T>(
  Future<T> Function() op, {
  int maxAttempts = kSyncTransientMaxAttempts,
  Duration backoff = kSyncTransientRetryBackoff,
  bool Function(Object error) isTransient = isTransientSyncError,
  Duration? Function(Object error)? retryAfter,
  SyncRetrySleep? sleep,
}) async {
  assert(maxAttempts >= 1, 'maxAttempts must be at least 1');
  final SyncRetrySleep doSleep =
      sleep ?? (Duration delay) => Future<void>.delayed(delay);
  int attempt = 0;
  while (true) {
    attempt++;
    try {
      return await op();
    } catch (error) {
      if (attempt >= maxAttempts || !isTransient(error)) rethrow;
      final Duration? hinted = retryAfter != null
          ? retryAfter(error)
          : (error is SyncTransientHttpError ? error.retryAfter : null);
      await doSleep(hinted ?? (backoff * attempt));
    }
  }
}

/// 非 Google Drive 云后端（OneDrive / Dropbox / WebDAV）共用的出站请求瞬时重试
/// 外壳（BUG-2169）。
///
/// - 永久错误（[SyncAuthError]、[SyncNotFoundError]、非 408/429 的 4xx、507 等）
///   立即原样抛出，**绝不重试**。
/// - 瞬时错误（[isTransientSyncError]，含网络断流/超时及 [SyncTransientHttpError]
///   对应的 408/429/5xx）按 `Retry-After` 或线性退避有界重试至多 [maxAttempts] 次。
/// - 重试耗尽时（仅在 `maxAttempts > 1` 且 [wrapExhaustedTransient] 为 true 时）
///   收口为明确且 `isRetryable: false` 的 [SyncBackendError]：一方面把裸传输异常
///   规范成同步后端错误，另一方面避免落到 `SyncManager.syncBook` 后触发第二轮重跑
///   （双重重试）。`maxAttempts <= 1`（如互联故障切换模式）直接执行单次请求，保持
///   原有异常类型与通知语义。
Future<T> runSyncOutboundWithRetry<T>(
  String context,
  Future<T> Function() op, {
  int maxAttempts = kSyncTransientMaxAttempts,
  Duration backoff = kSyncTransientRetryBackoff,
  SyncRetrySleep? sleep,
  bool wrapExhaustedTransient = true,
}) async {
  if (maxAttempts <= 1) return op();
  try {
    return await retryTransientSync<T>(
      op,
      maxAttempts: maxAttempts,
      backoff: backoff,
      sleep: sleep,
    );
  } on SyncTransientHttpError catch (e) {
    if (!wrapExhaustedTransient) rethrow;
    throw SyncBackendError(e.message, isRetryable: false);
  } on SyncAuthError {
    rethrow;
  } on SyncNotFoundError {
    rethrow;
  } on SyncBackendError {
    rethrow;
  } catch (e) {
    if (wrapExhaustedTransient && isTransientSyncError(e)) {
      throw SyncBackendError('$context failed: $e', isRetryable: false);
    }
    rethrow;
  }
}
