import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:fushi_cli/src/ctl_shelf.dart';
import 'package:fushi_cli/src/ops/op_ai_route.dart';
import 'package:fushi_cli/src/ctl_endpoint.dart';
import 'package:fushi_cli/src/ctl_protocol.dart';
import 'package:fushi_cli/src/ctl_routes.dart';
import 'package:fushi_cli/src/mcp/mcp_http.dart';

/// app 侧实现的动作面。服务端只做鉴权、解析与状态码，不懂任何 app 语义。
abstract interface class CtlDesktopHandler {
  CtlAppStatus status();

  /// 打开一个「候选 argv」：视频路径或 `fushi://` 深链 / 卡片来源 URL。
  Future<CtlOpenResult> open(String target);

  Future<void> lookup(String word);

  /// 走与关窗口同一条落库再退出的路径。服务端先回 202 再调用它。
  Future<void> quit();

  /// 按域注册的其余路由（书库、词典、设置……），见 [CtlRoute]。
  List<CtlRoute> get routes;
}

/// 本机控制通道：只绑 127.0.0.1，随机端口，每次启动新 token。
///
/// 浏览器即便猜到端口也拿不到 token；另外带 `Origin` 头的请求一律 403——CLI 不发
/// 这个头，只有网页里的 fetch 会带，直接拒掉省得依赖 token 之外的任何假设。
class CtlServer {
  CtlServer({
    required this.handler,
    required this.stateDir,
    String? token,
    this.appVersion,
    int? processId,
    this.mcp,
  }) : token = token ?? generateCtlToken(),
       pid = processId ?? currentProcessId();

  final CtlDesktopHandler handler;
  final String stateDir;
  final String token;
  final String? appVersion;
  final int pid;

  /// 外部 AI 的 MCP 入口（`/mcp`）：复用本通道的监听，但用自己的配对令牌鉴权
  /// （[McpHttpEndpoint.authorize]），不认控制通道 token。null = 不挂。
  final McpHttpEndpoint? mcp;

  HttpServer? _server;
  CtlEndpoint? _endpoint;

  /// 按域注册的路由走与服务端 admin API 共用的分发器（[CtlShelfDispatcher]）：匹配、
  /// 「未就绪」门、可用性门、读 body、调处理器；本通道的回包形状在
  /// [_CtlServerPresenter]。
  late final CtlShelfDispatcher _dispatcher = CtlShelfDispatcher(
    routes: () => handler.routes,
    presenter: const _CtlServerPresenter(),
    origin: CtlCallOrigin.cli,
    ready: () => handler.status().initialised,
  );

  CtlEndpoint? get endpoint => _endpoint;

  /// 绑定端口并写发现文件。重复调用无效。
  Future<CtlEndpoint> start() async {
    final CtlEndpoint? running = _endpoint;
    if (running != null) return running;
    final HttpServer server = await shelf_io.serve(
      _handle,
      InternetAddress.loopbackIPv4,
      0,
    );
    _server = server;
    final CtlEndpoint endpoint = CtlEndpoint(
      port: server.port,
      token: token,
      pid: pid,
      startedAt: DateTime.now().millisecondsSinceEpoch,
      appVersion: appVersion,
    );
    try {
      await writeCtlEndpoint(stateDir, endpoint);
    } catch (_) {
      await server.close(force: true);
      _server = null;
      rethrow;
    }
    _endpoint = endpoint;
    return endpoint;
  }

  Future<void> stop() async {
    final HttpServer? server = _server;
    _server = null;
    final CtlEndpoint? endpoint = _endpoint;
    _endpoint = null;
    if (endpoint != null) {
      await deleteCtlEndpointIfOwned(stateDir, endpoint.pid);
    }
    await server?.close(force: true);
  }

  Future<shelf.Response> _handle(shelf.Request request) async {
    if (request.headers.containsKey('origin')) {
      return _error(403, 'forbidden');
    }
    final McpHttpEndpoint? mcpEndpoint = mcp;
    if (mcpEndpoint != null && '/${request.url.path}' == kMcpHttpPath) {
      return mcpEndpoint.handle(request);
    }
    if (!_authorized(request.headers['authorization'])) {
      return _error(401, kCtlErrorUnauthorized);
    }
    final String path = '/${request.url.path}';
    final String method = request.method.toUpperCase();
    try {
      if (path == kCtlStatusPath && method == 'GET') {
        return _json(200, handler.status().toJson());
      }
      if (method == 'POST') {
        switch (path) {
          case kCtlOpenPath:
            return await _open(request);
          case kCtlLookupPath:
            return await _lookup(request);
          case kCtlQuitPath:
            // 先把 202 送出去再退出：quit 会 exit(0)，晚了 CLI 只能看到连接断开。
            Timer.run(() => unawaited(handler.quit()));
            return _json(202, const <String, Object?>{'ok': true});
        }
      }
      return await _dispatcher.handle(request);
    } on CtlFailure catch (failure) {
      return _json(failure.status, failure.toJson());
    } on Object catch (error) {
      return _error(500, 'internal', message: '$error');
    }
  }

  Future<shelf.Response> _open(shelf.Request request) async {
    final String? target = await _stringField(request, 'target');
    if (target == null) {
      return _error(400, kCtlErrorBadRequest, message: 'target 缺失');
    }
    if (!handler.status().initialised) return _error(409, kCtlErrorNotReady);
    final CtlOpenResult result = await handler.open(target);
    final CtlOpenKind? kind = result.kind;
    if (kind == null) {
      return _error(422, kCtlErrorRejected, message: result.reason);
    }
    return _json(200, <String, Object?>{'ok': true, 'kind': kind.wireName});
  }

  Future<shelf.Response> _lookup(shelf.Request request) async {
    final String? word = await _stringField(request, 'word');
    if (word == null) {
      return _error(400, kCtlErrorBadRequest, message: 'word 缺失');
    }
    if (!handler.status().initialised) return _error(409, kCtlErrorNotReady);
    await handler.lookup(word);
    return _json(200, const <String, Object?>{'ok': true});
  }

  bool _authorized(String? header) {
    if (header == null) return false;
    const String prefix = 'Bearer ';
    if (!header.startsWith(prefix)) return false;
    return _constantTimeEquals(header.substring(prefix.length).trim(), token);
  }

  static bool _constantTimeEquals(String a, String b) {
    final List<int> x = utf8.encode(a);
    final List<int> y = utf8.encode(b);
    int diff = x.length ^ y.length;
    for (int i = 0; i < x.length && i < y.length; i++) {
      diff |= x[i] ^ y[i];
    }
    return diff == 0;
  }

  static Future<String?> _stringField(
    shelf.Request request,
    String name,
  ) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(await request.readAsString());
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, Object?>) return null;
    final Object? value = decoded[name];
    if (value is! String || value.trim().isEmpty) return null;
    return value.trim();
  }

  static shelf.Response _json(int status, Map<String, Object?> body) =>
      _jsonAny(status, body);

  static shelf.Response _jsonAny(int status, Object? body) => shelf.Response(
    status,
    body: body == null ? null : jsonEncode(body),
    headers: const <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
    },
  );

  static shelf.Response _error(int status, String code, {String? message}) =>
      _json(status, <String, Object?>{
        'error': code,
        if (message != null) 'message': message,
      });
}

/// 本机控制通道的回包形状：成功体原样 JSON（null = `{"ok": true}`），错误
/// `{error: 短码, message?}`；路径对得上、方法不对回 405。
class _CtlServerPresenter extends CtlShelfPresenter {
  const _CtlServerPresenter();

  @override
  Future<Map<String, Object?>> readBody(
    shelf.Request request,
    CtlRoute route,
    Map<String, String> params,
  ) async {
    final String text = await request.readAsString();
    if (text.trim().isEmpty) return const <String, Object?>{};
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw const CtlFailure.badRequest('body 不是合法 JSON');
    }
    if (decoded is! Map<String, Object?>) {
      throw const CtlFailure.badRequest('body 必须是 JSON 对象');
    }
    return decoded;
  }

  @override
  shelf.Response reply(CtlRoute route, Object? result) => result is CtlReply
      ? CtlServer._jsonAny(result.status, result.body)
      : CtlServer._jsonAny(200, result ?? const <String, Object?>{'ok': true});

  @override
  shelf.Response failure(
    CtlRoute route,
    Object error,
    StackTrace stack,
    String method,
    String path,
  ) => error is CtlFailure
      ? CtlServer._json(error.status, error.toJson())
      : CtlServer._error(500, 'internal', message: '$error');

  @override
  shelf.Response unknownRoute(
    String method,
    String path, {
    required bool pathKnown,
  }) => pathKnown
      ? CtlServer._error(405, 'method_not_allowed')
      : CtlServer._error(404, 'not_found');

  @override
  shelf.Response notReady(CtlRoute route) =>
      CtlServer._error(409, kCtlErrorNotReady);
}
