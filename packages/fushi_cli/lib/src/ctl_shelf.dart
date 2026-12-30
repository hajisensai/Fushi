/// 路由表的 shelf 分发器：app 的本机控制通道（[CtlServer]）与服务端的 admin API
/// 共用这一份（架构重构 C2 / C5）。
///
/// 分发器只做与宿主无关的事：按 `METHOD path` 在路由表里找路由、读 body 拼
/// [CtlCall]（带 [CtlCall.ignoredParams]：调用方多给的未声明参数告警不拒绝，写进回包头
/// [kCtlIgnoredParamsHeader]——三个宿主的 HTTP 面同一个口径）、经路由的唯一入口（[CtlRoute.invokeWith]：「未就绪」门、**可用性门**、
/// 宿主异常翻译都在那里）调处理器、把结果或错误交给 [CtlShelfPresenter] 编码。回包长什么样（错误
/// 体的字段、状态码映射、带不带 `Cache-Control`）是各宿主自己的线上契约，由
/// presenter 定——分发逻辑不为某个宿主写特例。
library;

import 'package:shelf/shelf.dart' as shelf;
import 'package:fushi_cli/src/ctl_protocol.dart';
import 'package:fushi_cli/src/ctl_routes.dart';
import 'package:fushi_cli/src/ops/op_ai_route.dart';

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
    required this.origin,
    bool Function()? ready,
  }) : _routes = routes,
       _ready = ready ?? _alwaysReady;

  /// 现取：宿主初始化完之前路由表可能还不全。
  final List<CtlRoute> Function() _routes;
  final CtlShelfPresenter presenter;

  /// 经这张表进来的调用算谁的（[CtlCallOrigin]）：本机控制通道是外部 AI，互联各模块是
  /// 配对设备的用户在它自己的界面里操作。每个挂载面各自写明。
  final CtlCallOrigin origin;
  final bool Function() _ready;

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
      // 这次调用里被忽略的未声明参数（[CtlCall.ignoredParams]）：经 HTTP 进来的调用
      // 一律告警不拒绝，成功、失败的回包都带上。
      final List<String> ignored = <String>[];
      final shelf.Response response = await _attempt(
        route,
        request,
        method,
        path,
        params,
        ignored,
      );
      return ignored.isEmpty
          ? response
          : response.change(
              headers: <String, String>{
                kCtlIgnoredParamsHeader: ignored.join(','),
              },
            );
    }
    return presenter.unknownRoute(method, path, pathKnown: pathKnown);
  }

  /// 调一次路由，错误交给 [presenter] 编码（成功、失败都回一个响应）。
  Future<shelf.Response> _attempt(
    CtlRoute route,
    shelf.Request request,
    String method,
    String path,
    Map<String, String> params,
    List<String> ignored,
  ) async {
    try {
      // `return await`：async 函数里 `return future` 的错误不归这个 try 管。
      return await _run(route, request, method, path, params, ignored);
    } on CtlNotReady {
      return presenter.notReady(route);
    } on Object catch (error, stack) {
      return presenter.failure(route, error, stack, method, path);
    }
  }

  Future<shelf.Response> _run(
    CtlRoute route,
    shelf.Request request,
    String method,
    String path,
    Map<String, String> params,
    List<String> ignored,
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
          ignoredParams: ignored,
          origin: origin,
        ),
        ready: ready,
      ),
    );
  }
}
