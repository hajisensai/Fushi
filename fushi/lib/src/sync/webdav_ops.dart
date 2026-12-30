import 'dart:async' show TimeoutException;
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi/src/media/video/youtube_range_relay.dart'
    show parseContentRange;
import 'package:fushi/src/sync/sync_asset_range_reader.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi_engine/sync/interconnect_denial.dart';
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart';
import 'package:fushi/src/sync/sync_transient_error.dart';
import 'package:fushi/src/sync/sync_utils.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:xml/xml.dart';

/// 服务端错误响应体里读出来的拒绝原因（BUG-1323 / BUG-2631）。
///
/// [reason] 是要给用户看的那句话：纯文本响应就是截断后的原文；HTML 网页只取
/// `<title>`（读不出就为 null），整页标记永远不会出现在这里。[isHtmlPage] 标记
/// 「服务端回的是网页而不是协议响应」——这决定 403 落成哪一种
/// [SyncAuthFailureKind]（见 [WebDavOps.checkStatus]）。
class SyncErrorBody {
  const SyncErrorBody({
    required this.reason,
    required this.isHtmlPage,
    this.denial,
  });

  /// 纯文本原因（既有调用面：测试与「服务端就说了一句话」的场景）。
  const SyncErrorBody.text(String this.reason, {this.denial})
    : isHtmlPage = false;

  final String? reason;
  final bool isHtmlPage;

  /// 响应体是互联 host 端点表的判门拒绝（`{error, message}`，`InterconnectDenial`）时的那一项；
  /// 别的服务端 / 别的错误体为 null。调用方按它分支，不去 [reason] 里找子串。
  final InterconnectDenial? denial;

  /// 给用户看的原因：判门拒绝取它的 `message`，其余取 [reason] 原文。
  String? get displayReason => denial?.message ?? reason;

  /// 403 应落成的种类：网页 → [SyncAuthFailureKind.htmlPage]；否则按策略拒绝算。
  SyncAuthFailureKind get forbiddenKind =>
      isHtmlPage ? SyncAuthFailureKind.htmlPage : SyncAuthFailureKind.forbidden;
}

/// 服务端在错误响应体里给出的拒绝原因，读不出来就返回 null。
///
/// BUG-1323：以前所有 4xx 响应体都被 `drain()` 丢掉，403 的「HTTPS required for
/// service config」这种**唯一可操作的信息**从来没到过用户面前。
///
/// BUG-2631：响应体是一份 HTML 文档（Cloudflare 挑战页 / 反代错误页 / URL 压根是个
/// 网站）时，「截 300 字」截出来的是 `<!DOCTYPE html><html lang="en-US"><head>...`
/// 一串标记——对用户零信息，还把 SnackBar 撑成半屏。这种体只取 `<title>` 当原因，
/// 并标记 [SyncErrorBody.isHtmlPage] 让上层换一套可操作文案。
///
/// 三条纪律：
/// - **永不抛**。读原因失败绝不能盖掉原本要报的那个错——那才是用户要看的。
/// - **有上限**。纯文本原因截到 [_kMaxServerReasonChars] 字符，免得把 SnackBar /
///   日志行撑爆。
/// - **有超时**。挂死的响应流不能把同步整轮拖住。
Future<SyncErrorBody?> readSyncErrorBody(HttpClientResponse response) async {
  try {
    final bool declaredHtml =
        response.headers.contentType?.mimeType.toLowerCase() == 'text/html';
    final String body = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 5));
    return parseSyncErrorBody(body, declaredHtml: declaredHtml);
  } catch (_) {
    return null;
  }
}

/// [readSyncErrorBody] 的纯函数部分：把响应体文本归成 [SyncErrorBody]。
/// [declaredHtml] = 响应头 `Content-Type: text/html`；没有它也能凭正文形状识别
/// （Cloudflare 的挑战页两者都有，反代错误页有时只有正文）。
SyncErrorBody? parseSyncErrorBody(String body, {bool declaredHtml = false}) {
  final String trimmed = body.trim();
  if (declaredHtml || looksLikeHtmlDocument(trimmed)) {
    final String? title = htmlDocumentTitle(trimmed);
    // nginx / Apache 默认错误页的标题恒为「NNN 状态语」（`403 Forbidden`）：那是真
    // WebDAV 服务端经反代给出的拒绝（ACL / 目录无 DAV 权限），不是「地址填成了网站」
    // ——归成网页会让用户去核对一个本来就对的地址。这种按拒绝算、原因取标题；
    // Cloudflare 的「Just a moment...」与网站首页标题都不是这个形状（PR #1602 审查）。
    if (title != null && _kHttpStatusTitle.hasMatch(title)) {
      return SyncErrorBody.text(title);
    }
    return SyncErrorBody(reason: title, isHtmlPage: true);
  }
  if (trimmed.isEmpty) return null;
  if (trimmed.length <= _kMaxServerReasonChars) {
    return SyncErrorBody.text(
      trimmed,
      denial: InterconnectDenial.parseBody(trimmed),
    );
  }
  return SyncErrorBody.text(
    '${trimmed.substring(0, _kMaxServerReasonChars)}...',
  );
}

/// 正文开头是不是一份 HTML 文档（`<!DOCTYPE html` / 前 512 字内出现 `<html`）。
/// 只看开头：WebDAV 的 207 multistatus 是 XML，`<D:multistatus` 不会命中。
bool looksLikeHtmlDocument(String trimmed) {
  final String head = trimmed.length > 512
      ? trimmed.substring(0, 512)
      : trimmed;
  final String lower = head.toLowerCase();
  return lower.startsWith('<!doctype html') || lower.contains('<html');
}

/// HTML 文档的 `<title>` 文本（空白折叠、基本实体解码、截到 120 字）；没有就 null。
String? htmlDocumentTitle(String html) {
  final RegExpMatch? match = RegExp(
    r'<title[^>]*>(.*?)</title>',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(html);
  if (match == null) return null;
  final String title = _decodeBasicHtmlEntities(
    match.group(1)!,
  ).replaceAll(RegExp(r'\s+'), ' ').trim();
  if (title.isEmpty) return null;
  if (title.length <= _kMaxHtmlTitleChars) return title;
  return '${title.substring(0, _kMaxHtmlTitleChars)}...';
}

String _decodeBasicHtmlEntities(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&amp;', '&');

const int _kMaxServerReasonChars = 300;
const int _kMaxHtmlTitleChars = 120;

/// HTTP 服务器默认错误页的标题形状：三位状态码开头（`403 Forbidden`、`404 Not Found`）。
final RegExp _kHttpStatusTitle = RegExp(r'^\d{3}(?:\s|$)');

class DavEntry {
  const DavEntry({
    required this.href,
    required this.displayName,
    required this.isCollection,
    this.etag,
    this.modifiedAt,
    this.contentLength,
  });

  final String href;
  final String displayName;
  final bool isCollection;

  /// `DAV:getetag`（RFC 4918 §15.6：资源内容一变就必须变）；服务端不报时为 null。
  final String? etag;

  /// `getlastmodified`（RFC 1123 HTTP 日期）换成的 UTC 毫秒；服务器没给或解析不了为 null。
  final int? modifiedAt;

  /// `getcontentlength`（字节）；集合或服务器没给时为 null。
  final int? contentLength;
}

/// 把 WebDAV `getlastmodified` 的值（RFC 1123，如 `Wed, 14 Oct 2026 08:15:30 GMT`；
/// [HttpDate.parse] 也接受 RFC 850 / asctime 两种旧格式）换成 UTC 毫秒。解析不了返回 null，
/// 不拿本机墙钟兜底（SRS 同步要的是服务器时间，拿不到就该如实为空）。
int? parseDavLastModified(String? raw) {
  if (raw == null) return null;
  final String v = raw.trim();
  if (v.isEmpty) return null;
  try {
    DateTime t = HttpDate.parse(v).toUtc();
    // RFC 850 只有两位年份，HttpDate.parse 原样当成公元 00xx 年。按 RFC 7231 §7.1.1.1 的
    // 习惯折回最近的世纪（<70 → 20xx，否则 19xx）。
    if (t.year < 100) {
      t = DateTime.utc(
        t.year + (t.year < 70 ? 2000 : 1900),
        t.month,
        t.day,
        t.hour,
        t.minute,
        t.second,
      );
    }
    return t.millisecondsSinceEpoch;
  } on HttpException {
    return null;
  } on FormatException {
    return null;
  }
}

/// 路径式 WebDAV 文件箱（`WebDavPathBackendMixin`）需要的最小操作集。普通 WebDAV 由
/// [WebDavOps] 实现；互联由经共享通道发请求的实现给出。
abstract interface class DavPathOps {
  Future<List<DavEntry>> propfindChildren(String path);
  Future<void> ensureCollection(String path);
  Future<bool> headFile(String path);
  Future<void> putBytes(String path, List<int> bytes, String contentType);
}

class WebDavOps implements DavPathOps {
  WebDavOps({
    required String baseUrl,
    required String username,
    required String password,
    Duration connectionTimeout = const Duration(seconds: 60),
    String? pinnedFingerprint,
    void Function()? onConnectivityError,
    SyncAuthFailureKind unauthorizedKind = SyncAuthFailureKind.credentials,
    Duration? requestTimeout,
    int transientRetryMaxAttempts = 1,
    Duration transientRetryBackoff = kSyncTransientRetryBackoff,
    SyncRetrySleep? retrySleep,
    DateTime Function()? clock,
  }) : _baseUrl = baseUrl,
       _requestTimeout = requestTimeout,
       _connectionTimeout =
           requestTimeout != null && requestTimeout < connectionTimeout
           ? requestTimeout
           : connectionTimeout,
       _pinnedFingerprint = pinnedFingerprint,
       _onConnectivityError = onConnectivityError,
       _unauthorizedKind = unauthorizedKind,
       // 默认不重试：媒体库浏览 / 扫描、连接测试与互联故障切换都要尽快知道地址不通，
       // NAS 离线时原地重试只会让一次列目录慢几倍。要重试的（云同步的 WebDAV 后端）
       // 自己传次数（BUG-2169）。
       _transientRetryMaxAttempts = transientRetryMaxAttempts,
       _transientRetryBackoff = transientRetryBackoff,
       _retrySleep = retrySleep,
       _clock = clock,
       // 用户名和密码都空 = 匿名 / 无鉴权 WebDAV：根本不带 Authorization 头，
       // 而不是发 `Basic base64(':')`（很多匿名服务器仍会因此回 401）。任一凭据
       // 非空时行为完全不变（BUG-1016）。
       _authHeader = (username.isEmpty && password.isEmpty)
           ? null
           : 'Basic ${base64Encode(utf8.encode('$username:$password'))}';

  final String _baseUrl;
  final String? _authHeader;
  final Duration _connectionTimeout;
  final int _transientRetryMaxAttempts;
  final Duration _transientRetryBackoff;
  final SyncRetrySleep? _retrySleep;
  final DateTime Function()? _clock;

  /// XVEF3huDTF：本类自有的小请求（PROPFIND / MKCOL / MOVE / JSON GET / PUT 字节 /
  /// HEAD / DELETE，请求体都在内存里、响应体 ≤ [maxJsonDownloadSize]）的单阶段封顶：
  /// 连接、等响应头、读响应体各自不超过它。null = 不封顶（云 WebDAV 维持原语义）。
  ///
  /// 没有它时，一条已建立的连接在对端掉线（host 换 IP、Wi-Fi 休眠、NAT 半开）后，
  /// 读写要等到 OS 级 TCP 重传超时（Android 上是分钟级，日志里的 `errno = 110`）
  /// 才失败；整轮同步串行地发几十个这样的小请求，一次挂起就是几分钟。超时按连接类
  /// 失败上报 [_onConnectivityError]，互联会话随即换路。只作用于本类的方法——经
  /// [buildRequest] 自行发送的流式传输不受影响。
  final Duration? _requestTimeout;

  /// BUG-1693（审计项：故障切换失效）：连接类失败（拒连/握手失败/超时/断流）的
  /// 通知回调。互联 backend 用它把 `_sessionResolved` 置脏——已解析地址一掉线，
  /// 下一次操作自动重探全部候选（否则页面级读取失败后永远钉死在死地址上，
  /// 第二条候选到手动同步/重启前不会被尝试）。HTTP 状态码错误（4xx/5xx）**不算**
  /// ——服务器能回状态码说明连接是好的。null = 不通知（云 WebDAV 等无候选概念）。
  final void Function()? _onConnectivityError;

  /// TODO-961 M1: https 端点的证书 SHA-256 钉扎指纹（aa:bb:.. 形式）。null = 明文
  /// 普通 WebDAV，遵循应用出站代理与局域网绕过；非 null = 用 pinned client，仅
  /// 接受指纹相等的自签证书。由数据（URL 是否带指纹）决定，不靠平台分支。
  final String? _pinnedFingerprint;

  /// BUG-2377：本传输层收到 401 时该抛哪一种鉴权失败语义。
  ///
  /// [WebDavOps] 是**传输层**，它只知道「服务端说凭据不行」，不知道这份凭据是什么
  /// 模型——WebDAV 是用户名/密码，互联是配对时对端发的 per-peer token。以前它对
  /// 两者一律抛默认的 [SyncAuthFailureKind.credentials]，于是互联对端把本机从已配对
  /// 列表里删掉之后，用户看到的是「登录已过期，请重新登录」——而互联根本没有登录
  /// 这个操作。凭据语义归**后端拥有者**声明，传输层只转达。
  ///
  /// 默认 [SyncAuthFailureKind.credentials] 让 WebDAV / 网络媒体源库等既有调用点
  /// 行为逐字不变。
  final SyncAuthFailureKind _unauthorizedKind;

  HttpClient? _httpClient;

  String get baseUrl => _baseUrl;

  /// [force] aborts in-flight connections (used by short-timeout reachability
  /// probes so a hung connect doesn't linger; plain close only stops accepting
  /// new requests and won't cancel a socket stuck on connect).
  void close({bool force = false}) {
    _httpClient?.close(force: force);
    _httpClient = null;
  }

  HttpClient _client() {
    final HttpClient? existing = _httpClient;
    if (existing != null) return existing;
    final String? fp = _pinnedFingerprint;
    // 配对端保留证书钉扎；普通 WebDAV 也可能部署在公网，统一选择出站代理。
    // 连接超时只约束 connect，不约束正文传输。
    final HttpClient client = fp != null && fp.isNotEmpty
        ? createPinnedHttpClient(
            expectedFingerprint: fp,
            connectionTimeout: _connectionTimeout,
          )
        : createAppHttpClient(connectionTimeout: _connectionTimeout);
    return _httpClient = client;
  }

  Future<HttpClientRequest> buildRequest(String method, String url) async {
    try {
      final request = await _client().openUrl(method, Uri.parse(url));
      request.followRedirects = false;
      final String? auth = _authHeader;
      if (auth != null) request.headers.set('Authorization', auth);
      return request;
    } on Object catch (e) {
      _notifyIfConnectivity(e);
      rethrow;
    }
  }

  /// 统一的响应获取漏斗：全部 `request.close()` 走这里，连接类失败（拒连/超时/
  /// 握手失败/传输中断流）先通知 [_onConnectivityError] 再原样 rethrow。
  Future<HttpClientResponse> closeRequest(HttpClientRequest request) async {
    try {
      final Duration? limit = _requestTimeout;
      if (limit == null) return await request.close();
      return await request.close().timeout(
        limit,
        onTimeout: () {
          request.abort();
          throw TimeoutException(
            'WebDAV request timed out after $limit: ${request.method} '
            '${request.uri.path}',
            limit,
          );
        },
      );
    } on Object catch (e) {
      _notifyIfConnectivity(e);
      rethrow;
    }
  }

  /// 让经 [buildRequest] 自行发送请求的调用方（互联端点）也走同一条连接类失败
  /// 通知：[e] 是连接类失败时触发 `onConnectivityError`，否则什么也不做。
  void reportConnectivityFailure(Object e) => _notifyIfConnectivity(e);

  void _notifyIfConnectivity(Object e) {
    if (e is SocketException ||
        e is HandshakeException ||
        e is TimeoutException ||
        e is HttpException) {
      _onConnectivityError?.call();
    }
  }

  /// 在 [_requestTimeout] 内消费完 [response] 的响应体（null = 不封顶）。超时同样
  /// 按连接类失败上报：响应头到了但体断流，与连不上是同一种「这条路坏了」。
  Future<T> _bounded<T>(Future<T> body) async {
    final Duration? limit = _requestTimeout;
    try {
      return limit == null ? await body : await body.timeout(limit);
    } on TimeoutException catch (e) {
      _notifyIfConnectivity(e);
      rethrow;
    }
  }

  Future<void> _drain(HttpClientResponse response) =>
      _bounded(response.drain<void>());

  /// 按本实例的瞬时重试配置执行一次幂等出站操作（BUG-2169）。
  Future<T> runWithTransientRetry<T>(String context, Future<T> Function() op) =>
      runSyncOutboundWithRetry<T>(
        context,
        op,
        maxAttempts: _transientRetryMaxAttempts,
        backoff: _transientRetryBackoff,
        sleep: _retrySleep,
      );

  /// 响应状态码属于瞬时 HTTP 故障（408/429/500/502/503/504）时抛携带
  /// `Retry-After` 的 [SyncTransientHttpError]，供 [runWithTransientRetry] 重试。
  void throwIfTransientStatus(HttpClientResponse response, String context) {
    if (isTransientSyncHttpStatus(response.statusCode)) {
      throw SyncTransientHttpError(
        '$context failed: HTTP ${response.statusCode}',
        statusCode: response.statusCode,
        retryAfter: parseSyncRetryAfter(
          response.headers.value(HttpHeaders.retryAfterHeader),
          clock: _clock,
        ),
      );
    }
  }

  /// PUT / MKCOL 的 409 = 父目录不存在（RFC 4918 §9.7.1、§9.3.1；有的服务器回 404）：
  /// 缓存的文件夹被别处删掉后，写操作就是这样失败的。
  void throwIfParentMissing(int statusCode, String context) {
    if (statusCode == 409 || statusCode == 404) {
      throw SyncNotFoundError(
        'Parent folder not found: $context',
        statusCode: statusCode,
      );
    }
  }

  Future<void> testConnection() async {
    try {
      final request = await buildRequest('PROPFIND', _baseUrl);
      request.headers.set('Depth', '0');
      request.headers.set('Content-Type', 'application/xml; charset=utf-8');
      request.add(utf8.encode(propfindBody));
      final response = await closeRequest(request);

      if (response.statusCode == 401) {
        await _drain(response);
        throw SyncAuthError('Authentication failed', kind: _unauthorizedKind);
      }
      // BUG-1323：403 是服务端的策略拒绝，用户要看到的是**服务端说了什么**，而不是
      // 「登录已过期，请重新登录」。「测试连接」正是最该把原文摆出来的地方，故这条
      // 分支不 drain，先把响应体读成拒绝原因；体是网页时由 [checkStatus] 落成
      // [SyncAuthFailureKind.htmlPage]（BUG-2631）。
      if (response.statusCode == 403) {
        checkStatus(
          403,
          'PROPFIND $_baseUrl',
          serverReason: await readSyncErrorBody(response),
        );
      }
      await _drain(response);
      if (response.statusCode >= 400) {
        throw SyncBackendError('Server returned ${response.statusCode}');
      }
    } on SyncAuthError {
      rethrow;
    } on SyncBackendError {
      rethrow;
    } catch (e) {
      throw SyncBackendError('Connection failed: $e');
    }
  }

  @override
  Future<void> ensureCollection(String path) async {
    final bool exists = await runWithTransientRetry('PROPFIND $path', () async {
      final checkReq = await buildRequest('PROPFIND', path);
      checkReq.headers.set('Depth', '0');
      checkReq.headers.set('Content-Type', 'application/xml; charset=utf-8');
      checkReq.add(utf8.encode(propfindBody));
      final checkResp = await closeRequest(checkReq);
      await _drain(checkResp);
      if (checkResp.statusCode == 207) return true;
      throwIfTransientStatus(checkResp, 'PROPFIND $path');
      return false;
    });
    if (exists) return;

    await runWithTransientRetry('MKCOL $path', () async {
      final mkcolReq = await buildRequest('MKCOL', path);
      final mkcolResp = await closeRequest(mkcolReq);
      await _drain(mkcolResp);
      if (mkcolResp.statusCode == 405) return;
      throwIfTransientStatus(mkcolResp, 'MKCOL $path');
      throwIfParentMissing(mkcolResp.statusCode, 'MKCOL $path');
      if (mkcolResp.statusCode >= 400) {
        throw SyncBackendError(
          'Failed to create folder: ${mkcolResp.statusCode}',
        );
      }
    });
  }

  /// PROPFIND depth-0 探测 collection 是否存在（207 = 在）。与 [ensureCollection]
  /// 的探测同一形状：401/403/404 等非 207 永久状态一律按「不存在」处理，让调用方走
  /// 创建/迁移路径时再由写操作抛出真实错误；瞬时网络/429/5xx 故障走有界重试。
  Future<bool> collectionExists(String path) =>
      runWithTransientRetry('PROPFIND $path', () async {
        final request = await buildRequest('PROPFIND', path);
        request.headers.set('Depth', '0');
        request.headers.set('Content-Type', 'application/xml; charset=utf-8');
        request.add(utf8.encode(propfindBody));
        final response = await closeRequest(request);
        await _drain(response);
        if (response.statusCode == 207) return true;
        throwIfTransientStatus(response, 'PROPFIND $path');
        return false;
      });

  /// WebDAV MOVE（RFC 4918）：把 [fromPath] 整树改名/移动到 [toPath]。
  /// `Overwrite: F`——目标已存在时服务端答 412，绝不覆盖既有数据。
  /// 成功为 201（Created）/ 204（No Content）；其余状态抛 [SyncBackendError]。
  Future<void> movePath(String fromPath, String toPath) =>
      runWithTransientRetry('MOVE $fromPath -> $toPath', () async {
        final request = await buildRequest('MOVE', fromPath);
        // 头里只能放 ASCII：按 URI 编码（请求行由 buildRequest 的 Uri.parse 编码），
        // 地址含中日文目录时原样写入会被 dart:io 拒绝。
        request.headers.set('Destination', Uri.parse(toPath).toString());
        request.headers.set('Overwrite', 'F');
        final response = await closeRequest(request);
        await _drain(response);
        throwIfTransientStatus(response, 'MOVE $fromPath -> $toPath');
        checkStatus(response.statusCode, 'MOVE $fromPath -> $toPath');
      });

  @override
  Future<List<DavEntry>> propfindChildren(String path) =>
      propfindDepth(path, '1');

  /// PROPFIND [path]，`Depth` 头取 [depth]（`'0'` / `'1'` / `'infinity'`）。
  ///
  /// 回包里有哪些层级完全取决于服务器：很多 WebDAV 服务器拒绝或降级 `infinity`
  /// （RFC 4918 §9.1 允许 403 `propfind-finite-depth`），老版互联 host 更是把它当
  /// Depth 0。调用方必须先经能力协商确认服务器会完整回答，不能凭回包形状猜。
  Future<List<DavEntry>> propfindDepth(String path, String depth) =>
      runWithTransientRetry('PROPFIND $path', () async {
        final request = await buildRequest('PROPFIND', path);
        request.headers.set('Depth', depth);
        request.headers.set('Content-Type', 'application/xml; charset=utf-8');
        request.add(utf8.encode(propfindBody));
        final response = await closeRequest(request);

        if (response.statusCode == 401) {
          await _drain(response);
          throw SyncAuthError('Authentication failed', kind: _unauthorizedKind);
        }
        // BUG-1323：403 带上服务端原文。读响应体放在这条分支里而不是提前统一读——
        // 401 的判定必须先于任何可能抛异常的流读取，否则一个畸形错误体就能把鉴权
        // 失败盖成 FormatException。
        if (response.statusCode == 403) {
          checkStatus(
            403,
            'PROPFIND $path',
            serverReason: await readSyncErrorBody(response),
          );
        }
        if (response.statusCode == 404) {
          await _drain(response);
          throw SyncNotFoundError('PROPFIND failed: 404');
        }
        if (isTransientSyncHttpStatus(response.statusCode)) {
          await _drain(response);
          throw SyncTransientHttpError(
            'PROPFIND failed: ${response.statusCode}',
            statusCode: response.statusCode,
            retryAfter: parseSyncRetryAfter(
              response.headers.value(HttpHeaders.retryAfterHeader),
              clock: _clock,
            ),
          );
        }

        final body = await _bounded(response.transform(utf8.decoder).join());
        if (response.statusCode != 207) {
          throw SyncBackendError('PROPFIND failed: ${response.statusCode}');
        }
        return parsePropfindResponse(body, path);
      });

  /// 解析 PROPFIND 的 207 multistatus。
  ///
  /// 元素只按 local name 匹配：命名空间前缀是任意的（`D:` / `d:` / `lp1:` / 无前缀），
  /// 属性也可以随便带（rclone 的目录是 `<D:collection xmlns:D="DAV:"/>`，BUG-6817）。
  /// 回包不是合法 XML 时抛 [SyncBackendError]，不当成空目录。
  static List<DavEntry> parsePropfindResponse(String xml, String basePath) {
    final XmlDocument document;
    try {
      document = XmlDocument.parse(xml);
    } on XmlException catch (e) {
      throw SyncBackendError('Invalid PROPFIND response: $e');
    }
    final entries = <DavEntry>[];
    for (final XmlElement response in _davChildren(
      document.rootElement,
      'response',
    )) {
      final String? rawHref = _davChildren(
        response,
        'href',
      ).firstOrNull?.innerText.trim();
      if (rawHref == null) continue;

      final List<XmlElement> props = <XmlElement>[
        for (final XmlElement propstat in _davChildren(response, 'propstat'))
          ..._davChildren(propstat, 'prop'),
      ];
      // 服务端没有的属性会以空元素出现在 404 的 propstat 里，跳过空值即可。
      String? prop(String name) => props
          .expand((XmlElement e) => _davChildren(e, name))
          .map((XmlElement e) => e.innerText.trim())
          .where((String v) => v.isNotEmpty)
          .firstOrNull;

      final href = decodedDavHref(rawHref);
      final isCollection = props
          .expand((XmlElement e) => _davChildren(e, 'resourcetype'))
          .any((XmlElement e) => _davChildren(e, 'collection').isNotEmpty);

      String? displayName = prop('displayname');
      if (displayName == null) {
        var cleaned = href;
        if (cleaned.endsWith('/')) {
          cleaned = cleaned.substring(0, cleaned.length - 1);
        }
        displayName = readableDavSegment(cleaned.split('/').last);
      }

      // 负数不是大小（服务端拿它表示「未知」），按没给算。
      final int? length = int.tryParse(prop('getcontentlength') ?? '');
      entries.add(
        DavEntry(
          href: resolveHref(href, basePath),
          displayName: displayName,
          isCollection: isCollection,
          etag: prop('getetag'),
          modifiedAt: parseDavLastModified(prop('getlastmodified')),
          contentLength: isCollection || length == null || length < 0
              ? null
              : length,
        ),
      );
    }
    return entries;
  }

  static Iterable<XmlElement> _davChildren(XmlElement parent, String name) =>
      parent.findElements(name, namespace: '*');

  /// PROPFIND 返回的 href 解码成 [DavEntry.href]（之后原样当 URL 交给 [buildRequest]）。
  ///
  /// 解码让中文 / 空格等字符以可读形式出现（既有 id 形态，按 id 比较的调用方依赖它），但
  /// `%`、`#`、`?` 解码出来就成了 URL 分隔符：`Uri.parse` 会把 `#1/` 当片段、把 `?` 后当查询，
  /// 请求打到截断后的路径（BUG-3576：复习同步写入者目录名 `<deviceId>#<化身号>`，第二轮起
  /// PROPFIND 404）。这三个字符解码后重新转义，其余保持原样。
  ///
  /// 解码是**逐个合法 `%XX` 转义**做的，不走 [Uri.decodeFull]：后者遇到任何裸非 ASCII 字符
  /// 或不成对的 `%` 就整串抛 `ArgumentError: Illegal percent encoding in URI`。有的 WebDAV
  /// 服务端把 href 里的日文 / 中文原样吐出来（未百分号编码），列同步根时只要有一本这种书，
  /// 整个 PROPFIND 回包解析失败、根目录清理与对比差异全挂（BUG-4105，反馈 N9pbmAMEHZ）。
  /// 这里裸字符原样保留（[buildRequest] 的 [Uri.parse] 会把它编码回去），不成对的 `%` 当字面
  /// `%`（转成 `%25`），解出来不是合法 UTF-8 的转义串保持原转义不动——都保证 href 原样当
  /// URL 用时仍指向服务端那条资源。
  static String decodedDavHref(String rawHref) =>
      _lenientDavDecode(rawHref, reescapeDelimiters: true);

  /// [decodedDavHref] 产出的 href 末段还原成可读名字（PROPFIND 没带 `displayname` 时的
  /// 回退）：`%25` / `%23` / `%3F` 解回 `%` / `#` / `?`，与原先 `Uri.decodeFull` 的结果一致，
  /// 但同样不因裸非 ASCII 字符或非法转义抛错。
  static String readableDavSegment(String segment) =>
      _lenientDavDecode(segment, reescapeDelimiters: false);

  static bool _isHexDigit(int c) =>
      (c >= 0x30 && c <= 0x39) ||
      (c >= 0x41 && c <= 0x46) ||
      (c >= 0x61 && c <= 0x66);

  /// 单趟宽松解码：连续的合法 `%XX` 收成一串字节按 UTF-8 解；解不出来就保留原转义文本。
  /// [reescapeDelimiters] 为 true 时，解出（或原样出现）的 `%` `#` `?` 重新转义成
  /// `%25` `%23` `%3F`，结果可直接交给 [Uri.parse]。
  static String _lenientDavDecode(
    String input, {
    required bool reescapeDelimiters,
  }) {
    final StringBuffer out = StringBuffer();
    void writeDecodedChar(int codeUnit) {
      if (reescapeDelimiters) {
        switch (codeUnit) {
          case 0x25: // %
            out.write('%25');
            return;
          case 0x23: // #
            out.write('%23');
            return;
          case 0x3F: // ?
            out.write('%3F');
            return;
        }
      }
      out.writeCharCode(codeUnit);
    }

    int i = 0;
    final int n = input.length;
    while (i < n) {
      final int c = input.codeUnitAt(i);
      if (c == 0x25 &&
          i + 2 < n &&
          _isHexDigit(input.codeUnitAt(i + 1)) &&
          _isHexDigit(input.codeUnitAt(i + 2))) {
        final int start = i;
        final List<int> bytes = <int>[];
        while (i + 2 < n &&
            input.codeUnitAt(i) == 0x25 &&
            _isHexDigit(input.codeUnitAt(i + 1)) &&
            _isHexDigit(input.codeUnitAt(i + 2))) {
          bytes.add(int.parse(input.substring(i + 1, i + 3), radix: 16));
          i += 3;
        }
        final String decoded;
        try {
          decoded = utf8.decode(bytes);
        } on FormatException {
          // 不是合法 UTF-8：保留服务端原转义（它本就是合法 URL 片段）。
          out.write(input.substring(start, i));
          continue;
        }
        for (final int unit in decoded.codeUnits) {
          writeDecodedChar(unit);
        }
        continue;
      }
      // 裸字符（含不成对的 `%`、裸非 ASCII）原样当字面字符。
      writeDecodedChar(c);
      i++;
    }
    return out.toString();
  }

  static String resolveHref(String href, String basePath) {
    final baseUri = Uri.parse(basePath);
    if (href.startsWith('http://') || href.startsWith('https://')) {
      final hrefUri = Uri.parse(href);
      // Port is part of the origin: a server on :8080 that returns a
      // default-port (implicit :80) href must not be treated as same-origin,
      // else the reconstructed URL would target the wrong port (HBK-AUDIT-160).
      // Uri.port fills in the scheme default, so this compares effective ports.
      if (hrefUri.host != baseUri.host ||
          hrefUri.scheme != baseUri.scheme ||
          hrefUri.port != baseUri.port) {
        throw SyncBackendError('Server returned cross-origin href: $href');
      }
      return href;
    }
    // Uri.origin 自带方括号包住的 IPv6 字面量并省略默认端口；手拼 `host` 会丢掉
    // 方括号（`Uri.host` 返回裸地址），互联走 IPv6 地址时拼出
    // `https://fd4d:…:38765/…`，下一次 Uri.parse 抛 Invalid port（崩溃分诊 n1i0ET11Ea）。
    return '${baseUri.origin}$href';
  }

  // Metadata JSON files (progress/stats/audiobook) are tiny by spec; cap the
  // download so a hostile/buggy remote can't OOM the app by streaming a giant
  // body before jsonDecode. Mirrors GoogleDriveHandler._downloadJson.
  // HBK-AUDIT-139.
  static const int maxJsonDownloadSize = 10 * 1024 * 1024; // 10 MB

  Future<dynamic> downloadJson(String fileId) async => jsonDecode(
    utf8.decode(await downloadBytes(fileId, maxBytes: maxJsonDownloadSize)),
  );

  /// GET [fileId] 的整份响应体（原样字节），超过 [maxBytes] 即中止并抛错。
  Future<Uint8List> downloadBytes(String fileId, {required int maxBytes}) =>
      runWithTransientRetry('GET $fileId', () async {
        final request = await buildRequest('GET', fileId);
        final response = await closeRequest(request);
        if (response.statusCode >= 400) {
          await _drain(response);
          throwIfTransientStatus(response, 'GET $fileId');
          checkStatus(response.statusCode, 'GET $fileId');
        }
        final BytesBuilder builder = BytesBuilder(copy: false);
        await _bounded(() async {
          await for (final List<int> chunk in response) {
            builder.add(chunk);
            if (builder.length > maxBytes) {
              throw SyncBackendError('GET $fileId failed: response too large');
            }
          }
        }());
        return builder.takeBytes();
      });

  /// 按 `Range` 读 [url] 的 `[start, end]` 闭区间（[end] 为 null = 到文件尾）。
  ///
  /// - 206：按 `Content-Range` 交出这一段（解析不了就抛错，不猜字节落在哪）。
  /// - 200：服务器无视了 `Range`、回的是整文件。所求正是 `[0, 文件尾]` 时它就是答案；
  ///   否则**立刻取消响应体**并抛 [SyncAssetRangeUnsupported]——不为一段几十 KB 的
  ///   区间把整个文件拉下来再截（云端旧漫画包判型 / 云盘视频流播都据此明确放弃）。
  /// - 416：抛 [SyncAssetRangeNotSatisfiable]（带 `Content-Range: bytes */<total>`
  ///   里的总长）。其余状态走 [checkStatus]。
  ///
  /// 要 `Accept-Encoding: identity`：压缩编码下 `Content-Range` / `Content-Length`
  /// 描述的是压缩后的字节，与文件偏移对不上。返回的字节流只能订阅一次，调用方不再
  /// 需要时取消订阅即断开传输。
  Future<SyncAssetRange> openRange(
    String url, {
    required int start,
    int? end,
  }) async {
    if (start < 0 || (end != null && end < start)) {
      throw ArgumentError('invalid range [$start, $end]');
    }
    return runWithTransientRetry('GET $url', () async {
      final HttpClientRequest request = await buildRequest('GET', url);
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-${end ?? ''}');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final HttpClientResponse response = await closeRequest(request);
      final int status = response.statusCode;
      final String? type = response.headers.value(
        HttpHeaders.contentTypeHeader,
      );
      if (status == HttpStatus.partialContent) {
        final ({int start, int end, int? total})? range = parseContentRange(
          response.headers.value(HttpHeaders.contentRangeHeader),
        );
        if (range == null) {
          await _cancelBody(response);
          throw SyncBackendError(
            'GET $url failed: HTTP 206 without a parsable Content-Range',
          );
        }
        return SyncAssetRange(
          start: range.start,
          end: range.end,
          totalBytes: range.total ?? range.end + 1,
          contentType: type,
          bytes: response,
        );
      }
      if (status == HttpStatus.ok) {
        final int total = response.contentLength;
        if (start == 0 && end == null && total > 0) {
          return SyncAssetRange(
            start: 0,
            end: total - 1,
            totalBytes: total,
            contentType: type,
            bytes: response,
          );
        }
        await _cancelBody(response);
        if (total == 0) throw const SyncAssetRangeNotSatisfiable(0);
        if (start == 0 && end == null) {
          // 整文件请求、但没报长度（chunked）：交不出总长。
          throw SyncBackendError('GET $url failed: unknown length');
        }
        throw SyncAssetRangeUnsupported(
          'GET $url: server ignored Range (HTTP 200)',
        );
      }
      if (status == HttpStatus.requestedRangeNotSatisfiable) {
        await _drain(response);
        throw SyncAssetRangeNotSatisfiable(
          unsatisfiedRangeTotal(
            response.headers.value(HttpHeaders.contentRangeHeader),
          ),
        );
      }
      await _drain(response);
      throwIfTransientStatus(response, 'GET $url');
      checkStatus(status, 'GET $url');
      throw SyncBackendError('GET $url failed: unexpected HTTP $status');
    });
  }

  /// 不读完就丢掉响应体：取消订阅让 [HttpClient] 断开这条连接，不把剩下的字节下完。
  static Future<void> _cancelBody(HttpClientResponse response) =>
      response.listen(null).cancel();

  Future<void> uploadJson(
    String folderId,
    String fileName,
    dynamic data,
  ) async {
    await uploadBytes(
      folderId,
      fileName,
      utf8.encode(jsonEncode(data)),
      'application/json',
    );
  }

  /// 把 [bytes] 原样 PUT 成 [folderId] 下的 [fileName]（覆盖）。
  Future<void> uploadBytes(
    String folderId,
    String fileName,
    List<int> bytes,
    String contentType,
  ) =>
      putBytes('$folderId${Uri.encodeComponent(fileName)}', bytes, contentType);

  @override
  Future<void> putBytes(String path, List<int> bytes, String contentType) =>
      runWithTransientRetry('PUT $path', () async {
        final request = await buildRequest('PUT', path);
        request.headers.set('Content-Type', contentType);
        request.headers.set('Content-Length', '${bytes.length}');
        request.add(bytes);
        final response = await closeRequest(request);
        await _drain(response);
        throwIfTransientStatus(response, 'PUT $path');
        throwIfParentMissing(response.statusCode, 'PUT $path');
        checkStatus(response.statusCode, 'PUT $path');
      });

  @override
  Future<bool> headFile(String path) => runWithTransientRetry(
    'HEAD $path',
    () async {
      final request = await buildRequest('HEAD', path);
      final response = await closeRequest(request);
      await _drain(response);
      if (response.statusCode >= 200 && response.statusCode < 300) return true;
      throwIfTransientStatus(response, 'HEAD $path');
      return false;
    },
  );

  Future<void> deleteFile(String path) =>
      runWithTransientRetry('DELETE $path', () async {
        final request = await buildRequest('DELETE', path);
        final response = await closeRequest(request);
        await _drain(response);
        if (response.statusCode == 404) return;
        throwIfTransientStatus(response, 'DELETE $path');
        if (response.statusCode >= 400) {
          throw SyncBackendError('DELETE failed: ${response.statusCode}');
        }
      });

  /// HTTP 状态码 → 同步层异常契约。webdav / interconnect / source_library 共用。
  ///
  /// [serverReason] 是服务端在响应体里给出的拒绝原因（调用方读得到就传，读不到就
  /// 不传）。本方法是同步的、拿不到响应流，故不能自己读；已有的三十余处调用点
  /// 一行都不用改。体是 HTML 网页时（BUG-2631）403 落成
  /// [SyncAuthFailureKind.htmlPage]，原因只带网页标题。
  void checkStatus(
    int statusCode,
    String context, {
    SyncErrorBody? serverReason,
  }) => checkSyncHttpStatus(
    statusCode,
    context,
    serverReason: serverReason,
    unauthorizedKind: _unauthorizedKind,
  );

  /// [checkSyncHttpStatus] 的正文（保留在类内，注释与分支逐字不动）。
  static void _checkStatus(
    int statusCode,
    String context, {
    required SyncErrorBody? serverReason,
    required SyncAuthFailureKind unauthorizedKind,
  }) {
    if (statusCode == 401) {
      throw SyncAuthError('Authentication failed', kind: unauthorizedKind);
    }
    // BUG-1323：403 ≠ 401。403 是「凭据已被接受，但服务端按策略拒绝了这一次请求」
    // （host 对明文会话返回 `HTTPS required for service config` 就是有意拒绝，不是
    // 故障）。压成同一条 'Authentication failed' 有两个后果：文案把用户引去重配一个
    // 根本没问题的凭据；上层 manual_sync_ui 还会把好端端的会话 signOut 掉。
    // 顺带把 [context] 带上——以前这条分支连它一起丢了。
    if (statusCode == 403) {
      throw SyncAuthError(
        'Server refused (403): $context',
        kind: serverReason?.forbiddenKind ?? SyncAuthFailureKind.forbidden,
        serverReason: serverReason?.displayReason,
      );
    }
    if (statusCode == 404) {
      throw SyncNotFoundError('Not found: $context');
    }
    if (statusCode >= 400) {
      final String? detail = serverReason?.displayReason;
      throw SyncBackendError(
        detail != null && detail.isNotEmpty
            ? '$context failed: HTTP $statusCode: $detail'
            : '$context failed: HTTP $statusCode',
        isRetryable: isTransientSyncHttpStatus(statusCode),
      );
    }
  }

  static const propfindBody =
      '<?xml version="1.0" encoding="utf-8"?>'
      '<d:propfind xmlns:d="DAV:">'
      '<d:prop>'
      '<d:resourcetype/>'
      '<d:displayname/>'
      '<d:getetag/>'
      '<d:getlastmodified/>'
      '<d:getcontentlength/>'
      '</d:prop>'
      '</d:propfind>';

  // MIME 猜测收敛到 sync_utils.guessSyncContentType；保留薄 shim 供既有调用方。
  static String guessContentType(String fileName) =>
      guessSyncContentType(fileName);

  static String normalizeUrl(String url) {
    var normalized = url.trim();
    if (normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    final scheme = Uri.parse(normalized).scheme;
    if (scheme != 'http' && scheme != 'https') {
      throw SyncBackendError('WebDAV URL must use http:// or https://');
    }
    return normalized;
  }
}

/// HTTP 状态码 -> 同步层异常契约（[WebDavOps.checkStatus] 的无实例版）：互联通道与
/// 后台 isolate 下载没有 [WebDavOps] 实例，与它共用同一份判据。[unauthorizedKind]
/// 是 401 落成哪一种鉴权失败。
void checkSyncHttpStatus(
  int statusCode,
  String context, {
  SyncErrorBody? serverReason,
  SyncAuthFailureKind unauthorizedKind = SyncAuthFailureKind.credentials,
}) => WebDavOps._checkStatus(
  statusCode,
  context,
  serverReason: serverReason,
  unauthorizedKind: unauthorizedKind,
);
