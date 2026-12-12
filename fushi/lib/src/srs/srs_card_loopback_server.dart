/// Linux 卡面的本机回环 HTTP 服务（BUG-5964）。与设计系统无关。
///
/// WPE 的 GStreamer 媒体管线不从自定义 URI 协议取源（WebKit bug 146351）：卡面在
/// `fushi-srs://` 上时，模板 / 字段里页面自己的 `<audio>` / `<video>` 报
/// `MEDIA_ERR_SRC_NOT_SUPPORTED`。Linux 上卡面因此改挂在本服务上：每个卡面 State 登记一个
/// 处理器，拿到自己的源 `http://127.0.0.1:<端口>/<令牌>`（[SrsCardOrigin.loopback]），外壳、
/// 媒体、字体都在它下面，媒体走 WebKit 正常的 http 网络层（Range / 206 照常）。
///
/// 本服务只是传输层：把请求路径里令牌之后的部分换成规范地址 `https://srs.local/…` 交给卡面
/// 自己的处理器（与 Android / Windows 拦截器同一份供给逻辑），再把它的 [WebResourceResponse]
/// 原样写回。
///
/// 边界：
/// - 只绑 `127.0.0.1`；`Host` 必须是 `127.0.0.1:<本端口>`（挡 DNS 重绑定）；只认 GET / HEAD。
/// - 令牌每个卡面 128 位随机，没有它一律 404：本机别的进程、app 内浏览器里的网页摸不到卡面。
/// - 卡面页与自己的媒体同源，不需要 CORS：处理器回的 `Access-Control-*` 头一律去掉；每个应答
///   带 `X-Content-Type-Options: nosniff` 与 `Cross-Origin-Resource-Policy: same-origin`。
/// - 端口记在支持目录里，下次启动先试同一个：卡片模板的 `localStorage` 按源（含端口）存，端口
///   不变才留得住（被占了就换一个，那次存的设置随之失效）。
/// - 服务随进程常驻（登记数归零也不关），不定时、不重试。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show WebResourceResponse;
import 'package:meta/meta.dart';

import 'package:fushi/src/srs/srs_card_media.dart' show kSrsMediaHost;
import 'package:fushi/src/srs/srs_card_origin.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 卡面的供给函数：[canonicalUrl] 是规范地址 `https://srs.local/…`，[headers] 是请求头
/// （键小写）。返回 null = 没有这个资源（404）。
typedef SrsCardLoopbackHandler =
    Future<WebResourceResponse?> Function(
      Uri canonicalUrl,
      Map<String, String> headers,
    );

/// 一个卡面在回环服务上的登记。卡面销毁时 [close]。
class SrsCardLoopbackRoute {
  SrsCardLoopbackRoute._(this._server, this._token, this.origin);

  final SrsCardLoopbackServer _server;
  final String _token;

  /// 这个卡面的源（外壳 / 媒体 / 字体都在它下面）。
  final SrsCardOrigin origin;

  /// 注销：之后这个令牌下的请求一律 404。可重复调用。
  void close() => _server._unregister(_token);
}

class SrsCardLoopbackServer {
  SrsCardLoopbackServer({
    Future<File> Function()? portFile,
    Random? random,
    void Function(Object error, StackTrace stack)? onError,
  }) : _portFile = portFile,
       _random = random ?? Random.secure(),
       _onError = onError ?? _logError;

  /// 进程里的那一个（端口记在支持目录）。
  static final SrsCardLoopbackServer instance = SrsCardLoopbackServer(
    portFile: _defaultPortFile,
  );

  final Future<File> Function()? _portFile;
  final Random _random;
  final void Function(Object error, StackTrace stack) _onError;

  Future<HttpServer>? _starting;
  final Map<String, SrsCardLoopbackHandler> _routes =
      <String, SrsCardLoopbackHandler>{};
  final Map<String, SrsCardOrigin> _origins = <String, SrsCardOrigin>{};

  /// 最近登记、仍在用的卡面的媒体前缀；没有为 null。复习页预取下一张卡的正文改写用它
  /// （下一张卡由复习页那一个卡面 State 显示，它就是最近登记的那个）。只影响预取命中率。
  String? get newestMediaPrefix =>
      _origins.isEmpty ? null : _origins.values.last.mediaPrefix;

  /// 服务端口（已启动时）。
  @visibleForTesting
  Future<int> get port async => (await _ensureStarted()).port;

  /// 登记一个卡面：启动服务（首次）并分配令牌。
  Future<SrsCardLoopbackRoute> register(SrsCardLoopbackHandler handler) async {
    final HttpServer server = await _ensureStarted();
    final String token = _newToken();
    final SrsCardOrigin origin = SrsCardOrigin.loopback(
      port: server.port,
      token: token,
    );
    _routes[token] = handler;
    _origins[token] = origin;
    return SrsCardLoopbackRoute._(this, token, origin);
  }

  /// 关掉服务（测试用；生产随进程常驻）。
  @visibleForTesting
  Future<void> close() async {
    final Future<HttpServer>? starting = _starting;
    _starting = null;
    _routes.clear();
    _origins.clear();
    if (starting != null) await (await starting).close(force: true);
  }

  void _unregister(String token) {
    _routes.remove(token);
    _origins.remove(token);
  }

  String _newToken() {
    final StringBuffer b = StringBuffer();
    for (int i = 0; i < 16; i++) {
      b.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return b.toString();
  }

  Future<HttpServer> _ensureStarted() async {
    final Future<HttpServer> starting = _starting ??= _start();
    try {
      return await starting;
    } catch (_) {
      // 绑定失败不缓存失败结果：下一个卡面再试。
      if (identical(_starting, starting)) _starting = null;
      rethrow;
    }
  }

  Future<HttpServer> _start() async {
    final File? file = await _resolvePortFile();
    final int? preferred = file == null ? null : await _readPort(file);
    HttpServer? server;
    if (preferred != null) {
      try {
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, preferred);
      } on SocketException {
        server = null; // 被占：换一个，下面记新端口。
      }
    }
    server ??= await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (file != null && server.port != preferred) {
      try {
        await file.parent.create(recursive: true);
        await file.writeAsString('${server.port}', flush: true);
      } catch (e, stack) {
        _onError(e, stack); // 记不住只影响下次启动的端口。
      }
    }
    server.autoCompress = false;
    final HttpServer bound = server;
    bound.listen(
      (HttpRequest request) => unawaited(_handle(bound.port, request)),
      onError: _onError,
    );
    return bound;
  }

  Future<File?> _resolvePortFile() async {
    final Future<File> Function()? resolve = _portFile;
    if (resolve == null) return null;
    try {
      return await resolve();
    } catch (e, stack) {
      _onError(e, stack);
      return null;
    }
  }

  static Future<int?> _readPort(File file) async {
    try {
      if (!await file.exists()) return null;
      final int? port = int.tryParse((await file.readAsString()).trim());
      return port != null && port >= 1024 && port <= 65535 ? port : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _handle(int port, HttpRequest request) async {
    final HttpResponse response = request.response;
    try {
      response.headers
        ..set('X-Content-Type-Options', 'nosniff')
        ..set('Cross-Origin-Resource-Policy', 'same-origin');
      final String method = request.method.toUpperCase();
      if (request.headers.host != '127.0.0.1' || request.headers.port != port) {
        response.statusCode = HttpStatus.misdirectedRequest;
        return;
      }
      if (method != 'GET' && method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        response.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
        return;
      }
      final ({SrsCardLoopbackHandler handler, Uri url})? target = _route(
        request.uri,
      );
      if (target == null) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      final Map<String, String> headers = <String, String>{};
      request.headers.forEach((String name, List<String> values) {
        headers[name.toLowerCase()] = values.join(', ');
      });
      final WebResourceResponse? reply = await target.handler(
        target.url,
        headers,
      );
      if (reply == null) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      _write(response, reply, head: method == 'HEAD');
    } catch (e, stack) {
      _onError(e, stack);
      try {
        response.statusCode = HttpStatus.internalServerError;
      } catch (_) {
        // 头已发出：只能就此结束。
      }
    } finally {
      try {
        await response.close();
      } catch (_) {
        // 对端已断开。
      }
    }
  }

  /// 请求路径 `/<令牌>/<其余>` → 那个卡面的处理器 + 规范地址；令牌不认识返回 null。
  ({SrsCardLoopbackHandler handler, Uri url})? _route(Uri uri) {
    final String path = uri.path; // 保持 percent-encoding，规范地址照原样解析。
    if (!path.startsWith('/')) return null;
    final int slash = path.indexOf('/', 1);
    if (slash < 0) return null;
    final SrsCardLoopbackHandler? handler = _routes[path.substring(1, slash)];
    if (handler == null) return null;
    final String query = uri.hasQuery ? '?${uri.query}' : '';
    return (
      handler: handler,
      url: Uri.parse('https://$kSrsMediaHost${path.substring(slash)}$query'),
    );
  }

  static void _write(
    HttpResponse response,
    WebResourceResponse reply, {
    required bool head,
  }) {
    response.statusCode = reply.statusCode ?? HttpStatus.ok;
    final String? reason = reply.reasonPhrase;
    if (reason != null && reason.isNotEmpty) response.reasonPhrase = reason;
    reply.headers?.forEach((String name, String value) {
      final String key = name.toLowerCase();
      if (key.startsWith('access-control-') ||
          key == HttpHeaders.contentLengthHeader ||
          key == HttpHeaders.contentTypeHeader ||
          key == HttpHeaders.transferEncodingHeader) {
        return;
      }
      response.headers.set(name, value);
    });
    final String? type = reply.contentType;
    if (type != null && type.isNotEmpty) {
      // WebResourceResponse 的 contentEncoding 缺省就是 utf-8：只有文本类型才附 charset，
      // 媒体 / 字体照原类型（`audio/mpeg; charset=utf-8` 是错的）。
      final String? encoding = reply.contentEncoding;
      response.headers.set(
        HttpHeaders.contentTypeHeader,
        encoding == null ||
                encoding.isEmpty ||
                encoding == 'binary' ||
                !_isTextType(type)
            ? type
            : '$type; charset=$encoding',
      );
    }
    final Uint8List body = reply.data ?? Uint8List(0);
    response.contentLength = body.length;
    if (!head && body.isNotEmpty) response.add(body);
  }

  static bool _isTextType(String type) {
    final String t = type.toLowerCase();
    return t.startsWith('text/') ||
        t.contains('javascript') ||
        t.contains('json') ||
        t.contains('xml');
  }

  static Future<File> _defaultPortFile() async {
    final Directory root = await AppPaths.supportRootDirectory();
    return File(AppStorageArea.srsCardLoopbackPort.pathUnder(root.path));
  }

  static void _logError(Object error, StackTrace stack) =>
      ErrorLogService.instance.log('SrsCardLoopbackServer', error, stack);
}
