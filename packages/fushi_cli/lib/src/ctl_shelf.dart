/// 路由表的 shelf 分发器：app 的本机控制通道（[CtlServer]）与服务端的 admin API
/// 共用这一份（架构重构 C2 / C5）。
///
/// 分发器只做与宿主无关的事：按 `METHOD path` 在路由表里找路由、读 body 拼
/// [CtlCall]、经路由的唯一入口（[CtlRoute.invokeWith]：「未就绪」门、**可用性门**、
/// 宿主异常翻译都在那里）调处理器、把结果或错误交给 [CtlShelfPresenter] 编码。回包长什么样（错误
/// 体的字段、状态码映射、带不带 `Cache-Control`）是各宿主自己的线上契约，由
/// presenter 定——分发逻辑不为某个宿主写特例。
library;

import 'package:shelf/shelf.dart' as shelf;

import 'ctl_routes.dart';

/// 宿主的线上形状：分发器产出的每一种结果怎么编码成 shelf 响应。
abstract class CtlShelfPresenter {
  const CtlShelfPresenter();

  /// 读 JSON 路由的 body，得到 [CtlCall.body]。坏 JSON / 非对象抛出去，由 [failure]
  /// 编码。按 [route] 决定读不读（不收 body 的路由不该因为一个垃圾 body 报错）。
  /// [params]：这次匹配到的路径参数（宿主有「读 body 之前先判」的端点时用）。
  Future<Map<String, Object?>> readBody(
    shelf.Request request,
    CtlRoute route,
    Map<String, String> params,
  );

  /// 处理器正常返回。[result] 是处理器的返回值：null（= 默认的成功体）、可 JSON
  /// 编码的值，或一个 [CtlReply]（自带状态码）。
  shelf.Response reply(CtlRoute route, Object? result);

  /// 处理器（或读 body、可用性门）抛了错。
  shelf.Response failure(
    CtlRoute route,
    Object error,
    StackTrace stack,
    String method,
    String path,
  );

  /// 没有路由收这个请求。[pathKnown]：路径对得上、方法不对。
  shelf.Response unknownRoute(
    String method,
    String path, {
    required bool pathKnown,
  });

  /// 路由要求宿主已就绪（[CtlRoute.requiresReady]），而宿主还没初始化完。
  shelf.Response notReady(CtlRoute route);
}

/// 路由表的 shelf 分发器，见库文档。
class CtlShelfDispatcher {
  CtlShelfDispatcher({
    required List<CtlRoute> Function() routes,
    required this.presenter,
    bool Function()? ready,
    this.peerWire = false,
  }) : _routes = routes,
       _ready = ready ?? _alwaysReady;

  /// 现取：宿主初始化完之前路由表可能还不全。
  final List<CtlRoute> Function() _routes;
  final CtlShelfPresenter presenter;
  final bool Function() _ready;

  /// 这一面是不同版本的对端之间的 wire（互联 host）：每次调用都带 [CtlCall.peerWire]，
  /// 顶层未声明的键忽略。宽松是挂载面的属性，写在分发器上，不逐条写在操作声明里
  /// （互联模块一律经 engine 的 `interconnectOpDispatcher` 建分发器）。
  final bool peerWire;

  static bool _alwaysReady() => true;

  /// [path]：按哪条路径对路由，缺省是请求相对处理器挂载点的路径（`/${request.url}`）。
  /// 宿主把这张表挂在别人的分发里（互联 host 的模块表）时传请求的完整路径
  /// （`requestedUri.path`，未解码——按段解码由路由做）。
  Future<shelf.Response> handle(shelf.Request request, {String? path}) async {
    path ??= '/${request.url.path}';
    final String method = request.method.toUpperCase();
    bool pathKnown = false;
    for (final CtlRoute route in _routes()) {
      final Map<String, String>? params;
      try {
        params = route.match(path);
      } on Object catch (error, stack) {
        // 对上了字面前缀、参数段解不出来（坏的百分号转义）：不是「没有这条路由」。
        return presenter.failure(route, error, stack, method, path);
      }
      if (params == null) continue;
      pathKnown = true;
      if (!route.acceptsMethod(method)) continue;
      try {
        // `return await`：async 函数里 `return future` 的错误不归这个 try 管。
        return await _run(route, request, method, path, params);
      } on CtlNotReady {
        return presenter.notReady(route);
      } on Object catch (error, stack) {
        return presenter.failure(route, error, stack, method, path);
      }
    }
    return presenter.unknownRoute(method, path, pathKnown: pathKnown);
  }

  Future<shelf.Response> _run(
    CtlRoute route,
    shelf.Request request,
    String method,
    String path,
    Map<String, String> params,
  ) async {
    // 「未就绪」门、可用性门都在路由的唯一入口里（[CtlRoute.invokeWith]）：这里只管
    // 匹配、读 body、编码。
    final bool ready = _ready();
    if (route.isRaw) return route.invokeRaw(request, params, ready: ready);
    return presenter.reply(
      route,
      await route.invokeWith(
        () async => CtlCall(
          method: method,
          path: path,
          params: params,
          query: request.url.queryParameters,
          body: await presenter.readBody(request, route, params),
          peerWire: peerWire,
        ),
        ready: ready,
      ),
    );
  }
}
