import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/sync/interconnect_host_channel.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/webdav_ops.dart';
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:http/http.dart' as http;

/// The lookup POST reached its paired peer, but the short-lived audio asset
/// failed at the transport layer. This is deliberately distinct from a
/// reachable HTTP response with no usable asset.
class InterconnectAssetUnreachableError implements Exception {
  const InterconnectAssetUnreachableError({
    required this.uri,
    required this.cause,
  });

  final Uri uri;
  final Object cause;

  @override
  String toString() =>
      'InterconnectAssetUnreachableError: $uri is unreachable ($cause)';
}

/// 资产**字节传输**阶段的独立预算。
///
/// 与 RPC 往返超时（`FushiRemoteLookupClient` 默认 3s）不是一个量纲：那个量的是
/// 「对端还活着吗」的握手 + 首字节延迟，这个量的是最多 16 MiB 的整包下载。用同一
/// 个 3s 去卡整包下载，会把「活着但网慢的 peer」判成「设备死了」。
const Duration kInterconnectAssetTransferTimeout = Duration(seconds: 30);

Never _throwAssetUnreachable(Uri uri, Object error, StackTrace stack) {
  debugPrint('[Fushi] interconnect audio asset unreachable: $uri ($error)');
  Error.throwWithStackTrace(
    InterconnectAssetUnreachableError(uri: uri, cause: error),
    stack,
  );
}

/// 互联客户端**跨 host** 的逐台 fallback：对每台已启用的已配对 host 建一条
/// [InterconnectHostChannel]，按序发同一个请求，第一台给出可用 JSON 的即结果。
/// 查词、制卡这类「哪台已配对设备能答就用哪台」的请求走这里。
///
/// 这里**没有传输代码**：组内选路、per-peer 凭据、证书钉扎、明文闸、整段超时、
/// 换地址与可达性上报全部是通道那一份（架构重构 B4）；本类只管「换下一台 host」
/// 与把通道的结局折成调用方要的三个量（可用结果 / 全部不可达 / 可能已送达）。
///
/// 「到**某一台** host」的请求直接用 [InterconnectHostChannel]，不经这里。
class InterconnectHostFanout {
  InterconnectHostFanout({
    required SyncRepository repo,
    http.Client? httpClient,
    http.Client Function(String expectedFingerprint)? pinnedClientFactory,
    InterconnectAddressProbe? probe,
  }) : _repo = repo,
       _httpClient = httpClient,
       _pinnedClientFactory = pinnedClientFactory,
       _probe = probe;

  final SyncRepository _repo;

  /// 测试缝：换掉通道的明文 client。null（生产）→ 通道租用进程级共享的明文 client
  /// （keep-alive 连接跨调用复用，TODO-744）。通道**绝不**把它用于带指纹的 https
  /// 地址（TODO-961 gap①）。
  final http.Client? _httpClient;

  /// 在途调用的通道：[cancelPending] 把它们一并硬关。
  final Set<InterconnectHostChannel> _live = <InterconnectHostChannel>{};

  /// 立即收尾在途的调用（各自按「没有结果」返回 / 抛出）。之后的调用照常另建通道。
  /// 页面退到后台、不再要这些结果时用。
  void cancelPending() {
    for (final InterconnectHostChannel channel
        in List<InterconnectHostChannel>.of(_live)) {
      channel.close();
    }
    _live.clear();
  }

  /// https 地址的钉扎 client 工厂（测试注入）。null → 通道的默认真钉扎 client。
  final http.Client Function(String expectedFingerprint)? _pinnedClientFactory;

  /// 选路时核对地址身份的探测（null → 通道默认的真 `/api/ping`）。
  final InterconnectAddressProbe? _probe;

  InterconnectHostChannel _channelFor(
    FushiClientUrl representative, {
    InterconnectHostBinding? binding,
    InterconnectRowFilter? rowFilter,
    bool skipUnreachableRoutes = false,
  }) {
    final InterconnectHostChannel channel = InterconnectHostChannel(
      repo: _repo,
      host: InterconnectHostRef.ofRow(representative),
      binding: binding,
      plainClientFactory: interconnectTestPlainClientFactory(_httpClient),
      pinnedClientFactory: _pinnedClientFactory,
      probe: _probe,
      rowFilter: rowFilter,
      skipUnreachableRoutes: skipUnreachableRoutes,
    );
    _live.add(channel);
    return channel;
  }

  void _done(InterconnectHostChannel channel) {
    _live.remove(channel);
    channel.close();
  }

  /// 向所有已启用 host 按序 POST [body] 到 [path]，返回第一个拿到的可用 JSON 响应。
  ///
  /// host 级语义：
  /// - 401 → 记下这台 host 的鉴权拒绝并**换下一台**（BUG-1550：每台对端有自己的
  ///   per-peer 凭据，一台拒绝不代表其余都拒绝）；全部试完仍无可用结果时才抛
  ///   [SyncAuthError]（消息由 [authErrorMessage] 给，各调用方保留自己的文案）。
  /// - 404 / 405 → 这台是旧版 host（无此端点），换下一台。
  /// - 其它非 2xx、响应体不是 JSON 对象 → 换下一台。
  /// - 这台的地址全都连不上 → 换下一台。
  ///
  /// 返回的 `allUnreachable` 仅当「至少有一台 host 被试过、且没有任何一台给出
  /// HTTP 响应」时为 true——未配对 / 无 token 都**不**算不可达。这条区分是音频源
  /// 失败冷却（BUG-575）的依据：设备可达但没这个词 ≠ 设备死了。
  ///
  /// [onlyCandidate] 把请求钉在那一台 host 与它当时的有效凭据上（带 hostId 按 host
  /// 认，老条目按 URL + 指纹认）。吊销 / 重新配对让会话失效，绝不换到另一个媒体库。
  /// [onRejectedResponse] 旁听「可达但不可用」的应答，不改变 fallback 与 401 语义。
  /// [bodyFor] 按 host 改写请求体（制卡带每台主机各自的「保存到」，§4.8），入参是
  /// 那台 host 的代表行；返回 null 用 [body]。
  /// [candidateFilter] 在「已启用」之外再筛一道地址行（远端词典查词只发给开着
  /// [FushiClientUrl.lookupEnabled] 的 host）。
  ///
  /// [skipUnreachableRoutes] 让交互式请求跳过本轮选路已确认网络不通的地址，
  /// 其余地址及后续 host 仍照常尝试。响应超时、鉴权等结果的语义不变。
  ///
  /// [idempotent]：这次 POST 重发一遍是否无害（查词、读模板、设成某个值这类）。HTTP
  /// 方法说明不了这件事，所以每个调用方都得明说。幂等的请求在同一台 host 的某条地址
  /// 回 5xx、或请求体写出后断开时换这台 host 的下一条地址（反代 / 隧道地址挂了，局域网
  /// 地址往往照常可达）；不幂等的（制卡、发起串流…）原样收场，绝不重发（见
  /// [InterconnectHostChannel.send]）。
  Future<InterconnectPostOutcome> post({
    required String path,
    required Map<String, dynamic> body,
    required Duration timeout,
    required String authErrorMessage,
    required bool idempotent,
    bool skipUnreachableRoutes = false,
    FushiClientUrl? onlyCandidate,
    Map<String, dynamic>? Function(FushiClientUrl candidate)? bodyFor,
    InterconnectRowFilter? candidateFilter,
    void Function(int statusCode, Map<String, dynamic>? json)?
    onRejectedResponse,
  }) async {
    final InterconnectDecodedOutcome<Map<String, dynamic>> outcome =
        await postDecoded<Map<String, dynamic>>(
          path: path,
          body: body,
          timeout: timeout,
          authErrorMessage: authErrorMessage,
          idempotent: idempotent,
          onlyCandidate: onlyCandidate,
          skipUnreachableRoutes: skipUnreachableRoutes,
          bodyFor: bodyFor,
          candidateFilter: candidateFilter,
          onRejectedResponse: onRejectedResponse,
          decode: (Uint8List bytes) async {
            final Object? decoded = _jsonOf(bytes);
            return decoded is Map<String, dynamic> ? decoded : null;
          },
        );
    return (
      json: outcome.value,
      allUnreachable: outcome.allUnreachable,
      mayHaveDelivered: outcome.mayHaveDelivered,
      candidate: outcome.candidate,
    );
  }

  /// [post] 的通用版：2xx 响应的**整段字节**交给 [decode] 解码成形，返回 null =
  /// 这台 host 的回包不可用（换下一台，与 [post] 里「响应体不是 JSON 对象」同一
  /// 语义）。大回包的调用方在 [decode] 里把字节交给后台 isolate（远端查词，
  /// `decodeRemoteDictionaryLookupReply`），UI isolate 不再对它 `jsonDecode`。
  ///
  /// [decode] 在通道的传输失败处理之外调用：它抛出的异常（坏数据以外的编程错误）
  /// 原样交给调用方，不会被当成「这台 host 不可达」。
  Future<InterconnectDecodedOutcome<T>> postDecoded<T extends Object>({
    required String path,
    required Map<String, dynamic> body,
    required Duration timeout,
    required String authErrorMessage,
    required bool idempotent,
    required Future<T?> Function(Uint8List body) decode,
    bool skipUnreachableRoutes = false,
    FushiClientUrl? onlyCandidate,
    Map<String, dynamic>? Function(FushiClientUrl candidate)? bodyFor,
    InterconnectRowFilter? candidateFilter,
    void Function(int statusCode, Map<String, dynamic>? json)?
    onRejectedResponse,
  }) async {
    final _FanoutExchange exchange = await _exchange(
      method: 'POST',
      skipUnreachableRoutes: skipUnreachableRoutes,
      idempotent: idempotent,
      path: path,
      timeout: timeout,
      authErrorMessage: authErrorMessage,
      onlyCandidate: onlyCandidate,
      candidateFilter: candidateFilter,
      onRejectedResponse: onRejectedResponse,
      decode: decode,
      bodyOf: (FushiClientUrl host) =>
          InterconnectRequestBody.json(bodyFor?.call(host) ?? body),
    );
    return (
      value: exchange.json as T?,
      allUnreachable: exchange.allUnreachable,
      mayHaveDelivered: exchange.mayHaveDelivered,
      candidate: exchange.candidate,
    );
  }

  /// 只读 GET 版 [post]：同一套 host 筛选 / 401 / 不可达语义，响应体可以是任意
  /// JSON 值（清单端点回数组）。
  Future<InterconnectGetOutcome> getJson({
    required String path,
    required Duration timeout,
    required String authErrorMessage,
    InterconnectRowFilter? candidateFilter,
  }) async {
    final _FanoutExchange exchange = await _exchange(
      method: 'GET',
      idempotent: true,
      path: path,
      timeout: timeout,
      authErrorMessage: authErrorMessage,
      candidateFilter: candidateFilter,
      decode: (Uint8List bytes) async => _jsonOf(bytes),
      bodyOf: (FushiClientUrl _) => null,
    );
    return (
      json: exchange.json,
      allUnreachable: exchange.allUnreachable,
      candidate: exchange.candidate,
    );
  }

  Future<_FanoutExchange> _exchange({
    required String method,
    required bool idempotent,
    required String path,
    required Duration timeout,
    required String authErrorMessage,
    required Future<Object?> Function(Uint8List body) decode,
    required InterconnectRequestBody? Function(FushiClientUrl host) bodyOf,
    bool skipUnreachableRoutes = false,
    FushiClientUrl? onlyCandidate,
    InterconnectRowFilter? candidateFilter,
    void Function(int statusCode, Map<String, dynamic>? json)?
    onRejectedResponse,
  }) async {
    // 身份（哪几条地址是同一台 host）按配对列表现算（[HostIdentity.of] 唯一口径）。
    final HostIdentityBook<FushiClientUrl> book = await _repo
        .getHostIdentityBook();

    final InterconnectHostRef? only = onlyCandidate == null
        ? null
        : InterconnectHostRef.ofRow(onlyCandidate);
    final List<FushiClientUrl> hosts = interconnectPeerRepresentatives(
      book,
      book.rows.where(
        (FushiClientUrl u) =>
            u.enabled &&
            (candidateFilter == null || candidateFilter(u, book)) &&
            (only == null || only.matches(u, book)),
      ),
    );

    bool attempted = false;
    bool anyResponse = false;
    // 对端可能已经执行了这次请求：请求体写出后传输失败 / 等应答超时，或回了一句不
    // 排除执行过的话（404 / 405 = 没有这个端点 / 没接线，什么都没做，不算）。
    bool mayHaveDelivered = false;
    // BUG-1550：某台对端拒了我的凭据不该株连其余对端；全部试完还没结果才抛。
    SyncAuthError? authError;
    for (final FushiClientUrl host in hosts) {
      final InterconnectHostChannel channel = _channelFor(
        host,
        binding: onlyCandidate == null
            ? null
            : (
                token: onlyCandidate.token,
                fingerprint: onlyCandidate.fingerprintSha256,
              ),
        rowFilter: candidateFilter,
        skipUnreachableRoutes: skipUnreachableRoutes,
      );
      final InterconnectChannelResponse response;
      try {
        response = await channel.send(
          method,
          path,
          body: bodyOf(host),
          timeout: timeout,
          idempotent: idempotent,
        );
      } on InterconnectChannelException catch (e) {
        switch (e.kind) {
          case InterconnectChannelFailure.authRejected:
            // 这条通道的凭据只可能是配对 token（BUG-2377）。
            attempted = true;
            anyResponse = true;
            authError = SyncAuthError(
              authErrorMessage,
              kind: SyncAuthFailureKind.pairingRejected,
            );
          case InterconnectChannelFailure.unreachable:
          case InterconnectChannelFailure.certificateMismatch:
            attempted = true;
            if (e.mayHaveDelivered || e.cause is TimeoutException) {
              mayHaveDelivered = true;
            }
          case InterconnectChannelFailure.notPaired:
          case InterconnectChannelFailure.cancelled:
            // 这台带不出凭据 / 会话已失效：不是「设备不可达」。
            break;
        }
        continue;
      } finally {
        _done(channel);
      }
      attempted = true;
      anyResponse = true;
      if (response.statusCode < 200 || response.statusCode >= 300) {
        if (response.statusCode != 404 && response.statusCode != 405) {
          mayHaveDelivered = true;
        }
        onRejectedResponse?.call(response.statusCode, response.jsonObject);
        continue;
      }
      // 2xx：解码放在通道的传输失败处理之外（见 [postDecoded]）。
      final Object? decoded = await decode(response.bodyBytes);
      if (decoded != null) {
        return (
          json: decoded,
          allUnreachable: false,
          mayHaveDelivered: true,
          candidate: response.via,
        );
      }
      mayHaveDelivered = true;
      onRejectedResponse?.call(response.statusCode, null);
    }
    // 凭据被拒过（且没有别的 host 救回来）就把 401 语义还给调用方——它们据此区分
    // 「没查成」与「查过了没有」（BUG-1185）。
    if (authError != null) throw authError;
    return (
      json: null,
      allUnreachable: attempted && !anyResponse,
      mayHaveDelivered: mayHaveDelivered,
      candidate: null,
    );
  }

  /// Fetches the short-lived lookup-audio asset issued by [candidate] over the
  /// same host channel (same pin, same credential) that answered [post].
  ///
  /// The JSON lookup hop can succeed through a fingerprint-pinned client, but
  /// handing its self-signed HTTPS URL to a WebView/platform player loses that
  /// pin. iOS then correctly rejects the second TLS handshake. Keep the second
  /// hop here, bound to the winning peer.
  ///
  /// [timeout] 只覆盖**连接阶段**（到拿到响应头为止）——它量的是「对端还活着吗」。
  /// 整包字节下载走独立的 [transferTimeout]，且**传输超时不算不可达**：那是「可达
  /// 但慢」，返回 null 走「这次没音频」，绝不能让上层把一个活着的 peer 关进 45s
  /// 失败冷却（`word_audio_resolver.dart` 的 `kRemoteAudioFailureCooldown`）。
  Future<InterconnectBytesOutcome?> getLookupAudioBytes({
    required FushiClientUrl candidate,
    required Uri uri,
    required Duration timeout,
    Duration transferTimeout = kInterconnectAssetTransferTimeout,
    int maxBytes = 16 * 1024 * 1024,
  }) async {
    final Uri? candidateOrigin = interconnectEndpointUri(candidate.url, '/');
    if (candidateOrigin == null ||
        !_sameOrigin(candidateOrigin, uri) ||
        uri.path != '/api/lookup/audio/file') {
      return null;
    }
    final InterconnectHostChannel channel = _channelFor(
      candidate,
      binding: (
        token: candidate.token,
        fingerprint: candidate.fingerprintSha256,
      ),
    );
    try {
      // 连接阶段：只到响应头。这一段失败才是「设备死了」。通道不跟随重定向。
      final InterconnectChannelStream response;
      try {
        response = await channel.open(
          'GET',
          uri.path,
          query: uri.queryParameters,
          firstByteTimeout: timeout,
        );
      } on InterconnectChannelException catch (e, stack) {
        switch (e.kind) {
          case InterconnectChannelFailure.unreachable:
          case InterconnectChannelFailure.certificateMismatch:
            _throwAssetUnreachable(uri, e.cause ?? e, stack);
          case InterconnectChannelFailure.authRejected:
          case InterconnectChannelFailure.notPaired:
          case InterconnectChannelFailure.cancelled:
            debugPrint('[Fushi] interconnect audio asset refused ($e): $uri');
            return null;
        }
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        response.stream.listen(null).cancel().ignore();
        debugPrint(
          '[Fushi] interconnect audio asset returned HTTP '
          '${response.statusCode}: $uri',
        );
        return null;
      }
      final int? declaredLength = response.contentLength;
      if (declaredLength != null && declaredLength > maxBytes) {
        response.stream.listen(null).cancel().ignore();
        debugPrint(
          '[Fushi] interconnect audio asset rejected: declared '
          'length $declaredLength exceeds $maxBytes bytes ($uri)',
        );
        return null;
      }
      // 传输阶段：独立预算，超时 = 「可达但慢」= 无音频，不是不可达。
      final Uint8List? body;
      try {
        body = await _collectBody(
          response.stream,
          uri: uri,
          maxBytes: maxBytes,
        ).timeout(transferTimeout);
      } on TimeoutException {
        debugPrint(
          '[Fushi] interconnect audio asset transfer exceeded '
          '${transferTimeout.inSeconds}s (peer reachable, link slow): $uri',
        );
        return null;
      }
      if (body == null) return null;
      if (body.isEmpty) {
        debugPrint('[Fushi] interconnect audio asset was empty: $uri');
        return null;
      }
      return (bytes: body, contentType: response.header('content-type'));
    } on HandshakeException catch (error, stack) {
      _throwAssetUnreachable(uri, error, stack);
    } on TlsException catch (error, stack) {
      _throwAssetUnreachable(uri, error, stack);
    } on SocketException catch (error, stack) {
      _throwAssetUnreachable(uri, error, stack);
    } on http.ClientException catch (error, stack) {
      _throwAssetUnreachable(uri, error, stack);
    } finally {
      _done(channel);
    }
  }

  /// 读完响应体；超过 [maxBytes] 返回 null（拒收，不是不可达）。
  static Future<Uint8List?> _collectBody(
    Stream<List<int>> stream, {
    required Uri uri,
    required int maxBytes,
  }) async {
    final BytesBuilder bytes = BytesBuilder(copy: false);
    await for (final List<int> chunk in stream) {
      if (bytes.length + chunk.length > maxBytes) {
        debugPrint(
          '[Fushi] interconnect audio asset rejected: streamed '
          'body exceeds $maxBytes bytes ($uri)',
        );
        return null;
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }
}

/// 响应体（UTF-8 字节）按 JSON 解码；空体 / 不是合法 JSON 返回 null。
Object? _jsonOf(Uint8List body) {
  if (body.isEmpty) return null;
  try {
    return jsonDecode(utf8.decode(body, allowMalformed: true));
  } on FormatException {
    return null;
  }
}

/// [InterconnectHostFanout.post] 的结局：`json` 为拿到并解析成功的响应体；
/// `allUnreachable` 的语义见 [InterconnectHostFanout.post] 的文档。
/// [mayHaveDelivered]：至少一台 host 回了不排除执行过的响应（2xx、或 404 / 405 以外的
/// 非 2xx），或请求发出后传输失败 / 等应答超时——对端可能已经执行了这次请求。只有它为
/// false 时，失败才是「确定没送到」，可以放心重发。401 之后会抛 [SyncAuthError]，不经
/// 这个字段。[candidate] 是给出结果的那条地址（带当时的有效凭据）。
typedef InterconnectPostOutcome = ({
  Map<String, dynamic>? json,
  bool allUnreachable,
  bool mayHaveDelivered,
  FushiClientUrl? candidate,
});

/// [InterconnectHostFanout.postDecoded] 的结局：`value` 是该方法 `decode` 形参
/// 成形的回包，其余字段同 [InterconnectPostOutcome]。
typedef InterconnectDecodedOutcome<T> = ({
  T? value,
  bool allUnreachable,
  bool mayHaveDelivered,
  FushiClientUrl? candidate,
});

/// [InterconnectHostFanout.getJson] 的结局：`json` 为第一个可用响应体（任意 JSON
/// 值），`allUnreachable` / `candidate` 同 [InterconnectPostOutcome]。
typedef InterconnectGetOutcome = ({
  Object? json,
  bool allUnreachable,
  FushiClientUrl? candidate,
});

typedef _FanoutExchange = ({
  Object? json,
  bool allUnreachable,
  bool mayHaveDelivered,
  FushiClientUrl? candidate,
});

typedef InterconnectBytesOutcome = ({Uint8List bytes, String? contentType});

bool _sameOrigin(Uri a, Uri b) =>
    a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
    a.host.toLowerCase() == b.host.toLowerCase() &&
    a.port == b.port;

/// 把候选基址 [baseUrl] 与端点 [path] 拼成请求 URI；基址畸形返回 null。查询串一律
/// 清空——互联端点的入参全部走 JSON 请求体。
Uri? interconnectEndpointUri(String baseUrl, String path) {
  try {
    final Uri base = Uri.parse(WebDavOps.normalizeUrl(baseUrl));
    return base.replace(path: path, queryParameters: const <String, String>{});
  } catch (_) {
    return null;
  }
}
