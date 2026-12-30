/// admin API 的路由表与线上形状（架构重构 C2）。
///
/// `/api/admin/*` 的每条端点是一个 [OpSpec] 声明（admin_endpoints.dart）挂上处理器
/// 得到的 [CtlRoute]，由与 app 控制通道共用的 [CtlShelfDispatcher] 分发；这里只放
/// admin 自己的线上契约：body 怎么读、成功 / 错误体长什么样、未知路由回什么。
///
/// 同一张表有两个入口：
/// - HTTP（[AdminRouteTable.handle]，WebUI 与 `fushi_server ctl`）；
/// - 进程内（[AdminRouteTable.invoke]，远端 AI 助手的 `server.*` 操作、它们的撤销与
///   任务状态读数）：按端点声明直接调同一个处理器，不拼假的 shelf 请求。
library;

import 'dart:async';
import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:shelf/shelf.dart' as shelf;

/// 一条 JSON 端点的 body 怎么读。各组端点的 400 文案是既有的线上契约，原样保留。
enum AdminBody {
  /// 不读 body（GET / DELETE，以及不收参数的动作）：垃圾 body 不会让它报错。
  none,

  /// JSON 对象；空 body = `{}`；不是对象回 400 `JSON object body required`。
  object,

  /// 同 [object]，但只含空白的 body 也算空，非对象的文案是 `body must be a JSON object`
  /// （复习那一组端点）。
  objectTrimmed,

  /// 空白 = `{}`，是 JSON 但不是对象也当 `{}`（备份的启动请求）。
  lenient,
}

/// 进程内调一条 admin 端点：回 JSON（已规整成纯 JSON 值）；>= 400 抛 [CtlFailure]
/// （短码按状态码，消息取错误体的 `error`）。GET / DELETE 的参数走 query。
typedef AdminInvoke =
    Future<Object?> Function(
      OpSpec endpoint, {
      Map<String, String> pathArgs,
      Map<String, Object?> body,
    });

/// admin JSON 端点的处理器：回 [CtlReply]（自带状态码）或可 JSON 编码的值。
typedef AdminHandler = FutureOr<Object?> Function(CtlCall call);

/// 端点要在**读 body 之前**先判的事（[AdminRouteTable.json] 的 `beforeBody`）：拿到
/// 路径参数，回一个 [CtlReply] 就直接回它、不读 body，抛错照常映射，回 null 继续。
/// 「几种错误同时成立时先报哪个」是线上契约——备份进行中再发起先回 409 而不是先嫌
/// body 不对，路径里的 id 解不出来先于 body 报错。
typedef AdminBeforeBody = CtlReply? Function(Map<String, String> params);

/// [AdminBeforeBody] 回了一个回包：不读 body，直接回它。
class _AdminEarlyReply implements Exception {
  const _AdminEarlyReply(this.reply);

  final CtlReply reply;
}

/// 把处理器抛的错映射成 admin 的错误回包（admin_api.dart 提供：它认得各域的异常）。
typedef AdminErrorMapper =
    CtlReply Function(
      Object error,
      StackTrace stack,
      String method,
      String path,
    );

/// admin 的回包编码：JSON 体 + `Content-Type`；没有体（204）就什么头都不带。
shelf.Response adminResponse(CtlReply reply) {
  final Object? body = reply.body;
  if (body == null) return shelf.Response(reply.status);
  return shelf.Response(
    reply.status,
    body: jsonEncode(body),
    headers: const <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
    },
  );
}

CtlReply _asReply(Object? result) => result is CtlReply
    ? result
    : CtlReply(200, result ?? const <String, Object?>{'ok': true});

/// engine 共用操作的拒绝（[CtlFailure]）编码成 admin 的错误体：`{error, reason}`（`error`
/// 是给人看的消息，`reason` 是各宿主一致的短码；与复习库端点同形）。
CtlReply adminFailureReply(CtlFailure failure) =>
    CtlReply(failure.status, <String, Object?>{
      'error': failure.message ?? failure.code,
      'reason': failure.code,
      if (failure.details != null) 'details': failure.details,
    });

/// admin 的路由表：登记端点、HTTP 分发、进程内调用。
class AdminRouteTable {
  AdminRouteTable({required AdminErrorMapper onError}) : _onError = onError;

  final AdminErrorMapper _onError;
  final List<CtlRoute> _routes = <CtlRoute>[];
  final Map<OpSpec, CtlRoute> _byEndpoint = Map<OpSpec, CtlRoute>.identity();
  final Expando<AdminBody> _bodyOf = Expando<AdminBody>();
  final Expando<AdminBeforeBody> _beforeBodyOf = Expando<AdminBeforeBody>();

  final Set<CtlRoute> _engineRoutes = Set<CtlRoute>.identity();

  late final CtlShelfDispatcher _dispatcher = CtlShelfDispatcher(
    origin: CtlCallOrigin.app,
    routes: () => _routes,
    presenter: _AdminPresenter(this),
  );

  List<CtlRoute> get routes => List<CtlRoute>.unmodifiable(_routes);

  /// 登记过的端点声明（守卫测试用）。
  Iterable<OpSpec> get endpoints => _byEndpoint.keys;

  /// 端点声明对应的路由（守卫测试用）。
  CtlRoute? routeOf(OpSpec endpoint) => _byEndpoint[endpoint];

  /// 经 [engine] 登记的路由（守卫测试用：表里的路由要么来自一个端点声明，要么在这里）。
  Set<CtlRoute> get engineRoutes => Set<CtlRoute>.unmodifiable(_engineRoutes);

  void _add(OpSpec? endpoint, CtlRoute route, AdminBody body) {
    for (final CtlRoute other in _routes) {
      if (other.method == route.method && other.pattern == route.pattern) {
        throw StateError('admin 路由重复：${route.method} ${route.pattern}');
      }
    }
    if (endpoint != null) {
      if (_byEndpoint.containsKey(endpoint)) {
        throw StateError('admin 端点重复登记：${endpoint.id}');
      }
      _byEndpoint[endpoint] = route;
    }
    _bodyOf[route] = body;
    _routes.add(route);
  }

  /// 登记一条 JSON 端点。路径怎么对、id 解不解码声明在端点上（[OpSpec.paths]）。
  void json(
    OpSpec endpoint,
    AdminBody body,
    AdminHandler handler, {
    AdminBeforeBody? beforeBody,
  }) {
    final CtlRoute route = endpoint.bindRoute(
      (CtlCall call) async => handler(call),
    );
    if (beforeBody != null) {
      if (body == AdminBody.none) {
        throw ArgumentError('${endpoint.id}：不读 body 的端点用不着 beforeBody');
      }
      _beforeBodyOf[route] = beforeBody;
    }
    _add(endpoint, route, body);
  }

  /// 登记一条原始端点（上传、流式代理、文件下载）。
  void raw(OpSpec endpoint, CtlRawRouteHandler handler) =>
      _add(endpoint, endpoint.bindRaw(handler), AdminBody.none);

  /// 登记一条 engine 里与 app 共用的路由（方法与路径声明在 engine，这里不另写）：
  /// engine 的路由原样经它的唯一入口调，只把它的拒绝（[CtlFailure]）换成 admin 这组
  /// 端点的错误体（[onFailure]）。admin 自己的端点一律走 [json] / [raw]（有 [OpSpec]
  /// 声明）——表上没有「登记任意一条手写路由」的入口。
  void engine(
    CtlRoute route,
    AdminBody body, {
    required CtlReply Function(CtlFailure failure) onFailure,
  }) {
    final CtlRoute wrapped = CtlRoute(
      route.method,
      route.pattern,
      (CtlCall call) async {
        try {
          return await route.invoke(call);
        } on CtlFailure catch (failure) {
          return onFailure(failure);
        }
      },
      // engine 的路由按它自己的声明对路径（按段、忽略空段）。
      paths: route.paths,
    );
    _add(null, wrapped, body);
    _engineRoutes.add(wrapped);
  }

  /// 登记一组跨宿主共用的 engine 操作（架构重构 C3：订阅、宿主任务……同一份声明与实现
  /// 也挂在 app 控制通道 / 互联 host 上）：路由由操作派生，拒绝编码成 admin 的错误体
  /// （[adminFailureReply]）。GET / DELETE 不读 body。
  void engineOps(Iterable<FushiOp> ops) {
    for (final FushiOp op in ops) {
      engine(
        op.route,
        op.decl.method == 'GET' || op.decl.method == 'DELETE'
            ? AdminBody.none
            : AdminBody.object,
        onFailure: adminFailureReply,
      );
    }
  }

  Future<shelf.Response> handle(shelf.Request request) =>
      _dispatcher.handle(request);

  /// 见 [AdminInvoke]。
  Future<Object?> invoke(
    OpSpec endpoint, {
    Map<String, String> pathArgs = const <String, String>{},
    Map<String, Object?> body = const <String, Object?>{},
  }) async {
    final CtlRoute? route = _byEndpoint[endpoint];
    if (route == null || route.isRaw) {
      throw StateError('${endpoint.id} 不是登记过的 admin JSON 端点');
    }
    final String method = endpoint.method;
    final String path = endpoint.fillPath(pathArgs);
    final bool hasBody = _bodyOf[route] != AdminBody.none;
    CtlReply reply;
    try {
      reply = _asReply(
        // 与 HTTP 入口同一个调用入口（[CtlRoute.invoke]）：门只在那里执行一次。
        await route.invoke(
          CtlCall(
            method: method,
            path: path,
            params: pathArgs,
            query: hasBody
                ? const <String, String>{}
                : <String, String>{
                    for (final MapEntry<String, Object?> e in body.entries)
                      if (e.value != null) e.key: '${e.value}',
                  },
            body: hasBody
                ? Map<String, Object?>.of(body)
                : const <String, Object?>{},
          ),
        ),
      );
    } on Object catch (error, stack) {
      reply = _onError(error, stack, method, path);
    }
    // 规整成纯 JSON 值：调用方（撤销、任务状态读数）按 Map / List 读，与经 HTTP 读到
    // 的是同一个形状。
    final String text = reply.body == null ? '' : jsonEncode(reply.body);
    final Object? decoded = text.isEmpty ? null : jsonDecode(text);
    if (reply.status >= 400) {
      final String message = decoded is Map && decoded['error'] != null
          ? '${decoded['error']}'
          : text;
      throw CtlFailure(reply.status, switch (reply.status) {
        400 => 'bad_request',
        403 => 'forbidden',
        404 => 'not_found',
        409 => 'conflict',
        422 => 'rejected',
        503 => 'unavailable',
        _ => 'internal',
      }, message);
    }
    return decoded ?? const <String, Object?>{'ok': true};
  }
}

class _AdminPresenter extends CtlShelfPresenter {
  const _AdminPresenter(this._table);

  final AdminRouteTable _table;

  @override
  Future<Map<String, Object?>> readBody(
    shelf.Request request,
    CtlRoute route,
    Map<String, String> params,
  ) async {
    final AdminBody mode = _table._bodyOf[route] ?? AdminBody.none;
    if (mode == AdminBody.none) return <String, Object?>{};
    final CtlReply? early = _table._beforeBodyOf[route]?.call(params);
    if (early != null) throw _AdminEarlyReply(early);
    final String text = await request.readAsString();
    final bool empty = mode == AdminBody.object
        ? text.isEmpty
        : text.trim().isEmpty;
    if (empty) return <String, Object?>{};
    final Object? decoded = jsonDecode(text);
    if (decoded is! Map) {
      if (mode == AdminBody.lenient) return <String, Object?>{};
      throw FormatException(
        mode == AdminBody.object
            ? 'JSON object body required'
            : 'body must be a JSON object',
      );
    }
    return Map<String, Object?>.from(decoded);
  }

  @override
  shelf.Response reply(CtlRoute route, Object? result) =>
      adminResponse(_asReply(result));

  @override
  shelf.Response failure(
    CtlRoute route,
    Object error,
    StackTrace stack,
    String method,
    String path,
  ) => adminResponse(
    error is _AdminEarlyReply
        ? error.reply
        : _table._onError(error, stack, method, path),
  );

  @override
  shelf.Response unknownRoute(
    String method,
    String path, {
    required bool pathKnown,
  }) => adminResponse(
    CtlReply(404, <String, Object?>{
      'error': 'unknown admin route $method $path',
    }),
  );

  @override
  shelf.Response notReady(CtlRoute route) => adminResponse(
    const CtlReply(409, <String, Object?>{'error': 'not_ready'}),
  );
}
