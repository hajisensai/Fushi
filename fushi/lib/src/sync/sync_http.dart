import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_net_trust/fushi_net_trust.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:meta/meta.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_transient_error.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi_engine/utils/net/app_proxy.dart';

/// Connection-establishment timeout for cloud sync HTTP requests.
const Duration kSyncConnectionTimeout = Duration(seconds: 60);

/// 建一个**独占**的云同步 HTTP client：60s 连接超时 + 全应用代理出口。
///
/// BUG-1348 根因就在这里。云同步的每个出站请求原先都用裸 `HttpClient()` / `http.Client()`，
/// 而 Dart 的 `HttpClient` 默认 `findProxy` 为空——**连 `HTTPS_PROXY` 环境变量都不读**，更不
/// 读 clash/v2ray 写进 Windows 注册表的系统代理。于是同一台机器上，浏览器那半程 OAuth 走
/// 系统代理拿到了授权码，app 这半程直连 `oauth2.googleapis.com` 换 token 必然被切
/// （`errno = 121` 信号灯超时）。所有云同步出站请求必须经这里建 client，才不会再漏出一条
/// 直连暗路。
///
/// 60s 超时只覆盖**连接建立**（DNS + TCP + TLS 握手），响应体传输故意不设时限，大文件
/// 上传/下载才能跑完并持续汇报进度，而不是被一刀切断。
///
/// 返回的 client 归调用方所有（用完自己 `close()`）。需要与旁人共享连接池的，用
/// [obtainSyncHttpClient]。
Future<http.Client> createSyncHttpClient() async {
  final HttpClient io = createTrustedHttpClient()
    ..connectionTimeout = kSyncConnectionTimeout;
  await applyAppProxy(io);
  return IOClient(io);
}

/// 云同步后端（OneDrive / Dropbox）共享的 HTTP client。
///
/// 惰性构造：代理解析要跑 `reg query` / `scutil` / `gsettings`，是异步的，没法在顶层
/// `final` 初始化里完成——这正是它以前是个裸同步单例、也就没有代理的原因。首次调用解析
/// 一次并缓存，之后零开销。
///
/// **不要 `close()` 它**（那会掐断其他后端正在用的连接）；需要独占所有权时用
/// [createSyncHttpClient]。
///
/// 缓存的是 **`Future<http.Client>` 而不是 `http.Client`**：代理解析是异步的（要跑
/// `reg query` / `scutil` / `gsettings`），缓存成品的话 `_x ??= await create()` 里那个
/// `await` 就是一个交出执行权的窗口 —— 两个后端同时首调会各建一个 client，先落地的那个
/// 被后落地的覆盖，从此没有任何引用能 `close()` 它（`resetSyncHttpClient` 也只看得到
/// 后者），连接与 socket 就此泄漏。缓存 in-flight future 则让并发首调共享同一次构造。
Future<http.Client> obtainSyncHttpClient() {
  final Future<http.Client>? cached = _sharedClient;
  if (cached != null) return cached;
  late final Future<http.Client> creating;
  creating = createSyncHttpClient().onError<Object>((
    Object error,
    StackTrace stackTrace,
  ) {
    // 构造失败不能被永久钉进缓存：`await` 版本失败时压根没写缓存，下次调用会重试，
    // 这里必须保住同一行为，否则一次瞬时失败会让之后每次取用都复读同一个错误。
    // 只在缓存仍指向本次构造时清，免得踩掉期间 reset 后新建的那个。
    if (identical(_sharedClient, creating)) _sharedClient = null;
    Error.throwWithStackTrace(error, stackTrace);
  });
  _sharedClient = creating;
  return creating;
}

Future<http.Client>? _sharedClient;

/// 测试注入：让 [obtainSyncHttpClient] 返回 [client]（传 null 恢复惰性构造）。
@visibleForTesting
void debugSetSyncHttpClient(http.Client? client) {
  _sharedClient = client == null ? null : Future<http.Client>.value(client);
}

/// 把**下载到的文件内容**按 UTF-8 解成 JSON。
///
/// 不能用 `jsonDecode(resp.body)`：OneDrive 的 downloadUrl、Dropbox 的
/// `/files/download` 回的是 `Content-Type: application/octet-stream` 且不带 charset，
/// `package:http` 此时把 `Response.body` 按 **latin1** 解码。上传端是
/// `utf8.encode(jsonEncode(...))`，于是每一轮「下载 → 合并 → 上传」都把所有非 ASCII
/// 字符再多编一层，标题键越滚越长、聚合快照与本地库膨胀（反馈 hbIHtWi2Q7）。
/// 同步 JSON 一律是本端用 UTF-8 写的，这里按 UTF-8 严格解码（坏字节直接报错，不静默替换）。
Object? decodeSyncJsonFileBody(http.Response resp) =>
    jsonDecode(utf8.decode(resp.bodyBytes));

/// 发 [request]，按 [SyncAssetStore.getBytesAsset] 的上限契约把响应体收进内存：
/// `Content-Length` 已超 [kSyncBytesAssetMaxBytes] 就不收，边收边计数，超了抛
/// [SyncAssetTooLarge]（HBK-AUDIT-223）。状态 >= 400 时把错误响应交给 [onError]
/// 抛出（它决定报什么错）。
Future<Uint8List> downloadSyncAssetBytesCapped(
  http.BaseRequest request, {
  required String assetId,
  required Never Function(http.Response errorResponse) onError,
}) async {
  final http.StreamedResponse resp = await (await obtainSyncHttpClient()).send(
    request,
  );
  if (resp.statusCode >= 400) onError(await http.Response.fromStream(resp));
  return readSyncAssetBytesCapped(
    resp.stream,
    assetId: assetId,
    declaredLength: resp.contentLength,
  );
}

/// 丢弃共享 client，让下次调用按**当前**代理设置重建。
///
/// 用户在设置里改了代理却仍走旧出口，就等于这个修复对他不生效；缓存必须能失效。
void resetSyncHttpClient() {
  final Future<http.Client>? pending = _sharedClient;
  _sharedClient = null;
  // 可能仍在构造中，所以是 `then` 而不是直接 `close()`：正在建的那个也必须被关掉，
  // 否则「改代理」这一下就漏一个 client。构造失败的错误已经报给了当初的调用方，
  // 这里吞掉只是避免它变成 unhandled async error。
  pending?.then((http.Client client) => client.close(), onError: (Object _) {});
}

/// Stream [file] as the body of a pre-configured [request] (headers/content
/// length already set), reporting transfer progress as a 0..1 fraction.
///
/// Uses `sink.addStream`, so a file-read error propagates as a thrown
/// exception instead of being silently dropped (which could truncate the
/// upload or surface as an unhandled async error). The in-flight response
/// future is always awaited so it can never linger as an unhandled future.
Future<http.Response> streamUpload(
  http.StreamedRequest request,
  File file,
  int fileLength,
  SyncTransferProgress? onProgress,
) async {
  final responseFuture = (await obtainSyncHttpClient()).send(request);
  var sent = 0;
  Object? pumpError;
  try {
    await request.sink.addStream(
      file.openRead().map((chunk) {
        sent += chunk.length;
        onProgress?.call(fileLength > 0 ? sent / fileLength : 0, sent);
        return chunk;
      }),
    );
  } catch (e) {
    pumpError = e;
  } finally {
    await request.sink.close();
  }

  final http.StreamedResponse streamed;
  try {
    streamed = await responseFuture;
  } catch (e) {
    if (pumpError != null) {
      throw SyncBackendError('Upload failed reading file: $pumpError');
    }
    if (isTransientSyncError(e)) rethrow;
    throw SyncBackendError('Upload failed: $e');
  }
  if (pumpError != null) {
    throw SyncBackendError('Upload failed reading file: $pumpError');
  }
  return http.Response.fromStream(streamed);
}
