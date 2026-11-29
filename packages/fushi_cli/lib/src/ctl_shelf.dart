/// 路由表的 shelf 分发器：app 的本机控制通道（[CtlServer]）与服务端的 admin API
/// 共用这一份（架构重构 C2 / C5）。
///
/// 分发器只做与宿主无关的事：按 `METHOD path` 在路由表里找路由、「未就绪」门、
/// **可用性门**（模块开关 / 合规 / 平台，见 [CtlRoute.availability]）、读 body 拼
/// [CtlCall]、调处理器、把结果或错误交给 [CtlShelfPresenter] 编码。回包长什么样（错误
/// 体的字段、状态码映射、带不带 `Cache-Control`）是各宿主自己的线上契约，由
/// presenter 定——分发逻辑不为某个宿主写特例。
library;

import 'package:shelf/shelf.dart' as shelf;

import 'ctl_routes.dart';
import 'ops/fushi_op.dart';

/// 宿主的线上形状：分发器产出的每一种结果怎么编码成 shelf 响应。
abstract class CtlShelfPresenter {
  const CtlShelfPresenter();

  /// 读 JSON 路由的 body，得到 [CtlCall.body]。坏 JSON / 非对象抛出去，由 [failure]
  /// 编码。按 [route] 决定读不读（不收 body 的路由不该因为一个垃圾 body 报错）。
  Future<Map<String, Object?>> readBody(shelf.Request request, CtlRoute route);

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
  }) : _routes = routes,
       _ready = ready ?? _alwaysReady;

  /// 现取：宿主初始化完之前路由表可能还不全。
  final List<CtlRoute> Function() _routes;
  final CtlShelfPresenter presenter;
  final bool Function() _ready;

  static bool _alwaysReady() => true;

  Future<shelf.Response> handle(shelf.Request request) async {
    final String path = '/${request.url.path}';
    final String method = request.method.toUpperCase();
    bool pathKnown = false;
    for (final CtlRoute route in _routes()) {
      final Map<String, String>? params = route.match(path);
      if (params == null) continue;
      pathKnown = true;
      if (!route.acceptsMethod(method)) continue;
      if (route.requiresReady && !_ready()) return presenter.notReady(route);
      try {
        // `return await`：async 函数里 `return future` 的错误不归这个 try 管。
        return await _run(route, request, method, path, params);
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
    final OpAvailability? availability = route.availability?.call();
    if (availability != null && !availability.isAvailable) {
      throw availability.toFailure();
    }
    final CtlRawRouteHandler? raw = route.rawHandler;
    if (raw != null) return raw(request, params);
    final Map<String, Object?> body = await presenter.readBody(request, route);
    return presenter.reply(
      route,
      await route.handler(
        CtlCall(
          method: method,
          path: path,
          params: params,
          query: request.url.queryParameters,
          body: body,
        ),
      ),
    );
  }
}
