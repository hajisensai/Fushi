/// 互联 host 的「内容订阅」模块（`/api/subscriptions*` + 能力位 `subscriptions`）。
///
/// 路由不在这里写：挂的是 [buildSubscriptionOps] 按 [SubscriptionOpMount.interconnect] 声明
/// 绑出来的同一份实现（app 控制通道与服务端 admin 也挂它，见 `subscription_ops.dart`），
/// 这里只放互联这一面的线上形状（[_InterconnectSubscriptionPresenter]）。鉴权由端点表的
/// 门统一做。
///
/// ```
/// GET    /api/subscriptions                 {supported, backend, providers, providerOptions, subscriptions: [...]}
/// POST   /api/subscriptions                 HostSubscriptionCreateRequest → {ok, subscription}
/// POST   /api/subscriptions/check           全部立刻检查 → {ok}
/// POST   /api/subscriptions/<id>/enable     {enabled: bool} → {ok, ...订阅行}
/// POST   /api/subscriptions/<id>/check      → {ok}
/// DELETE /api/subscriptions/<id>            → {ok, subscriptionId}
/// ```
///
/// 错误一律 JSON `{reason, code, message}`（`reason` 与 `code` 同值：老客户端按 `reason`
/// 分流、按 `message` 显示）。
library;

import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/interconnect_op_dispatcher.dart';
import 'package:fushi_engine/sync/remote_lookup_routes.dart'
    show readBoundedBodyString;
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart';
import 'package:fushi_engine/sync/subscriptions/subscription_ops.dart';
import 'package:shelf/shelf.dart' as shelf;

/// 内容订阅（host 自建自跑）的互联模块。
class HostSubscriptionsInterconnectModule extends InterconnectHostModule {
  HostSubscriptionsInterconnectModule(this.host);

  final HostSubscriptionHost? host;

  @override
  String get name => 'subscriptions';

  @override
  List<InterconnectCapability> get capabilities => <InterconnectCapability>[
    InterconnectCapability('subscriptions', capability),
  ];

  /// 能力值；null = 本 host 此刻不提供（键不出现）。
  Future<Object?> capability() async => host?.capability();

  @override
  List<InterconnectRoute<Object?>> get routes => <InterconnectRoute<Object?>>[
    InterconnectRoute.on<InterconnectCaller, HostSubscriptionHost>(
      const InterconnectPath.subtree(SubscriptionOps.interconnectRoot),
      feature: feature,
      gate: InterconnectGate.credential(),
      handler: handle,
    ),
  ];

  /// 「装没装」只在这里声明一遍：没装由端点表回 404，[handle] 收到的功能对象恒非空。
  late final InterconnectFeature<HostSubscriptionHost> feature =
      InterconnectFeature<HostSubscriptionHost>('subscriptions', () => host);

  late final List<CtlRoute> _routes = <CtlRoute>[
    for (final FushiOp op in buildSubscriptionOps(
      SubscriptionOpMount.interconnect,
      SubscriptionOpHost(host: () => host),
    ))
      op.route,
  ];

  late final CtlShelfDispatcher _dispatcher = interconnectOpDispatcher(
    routes: () => _routes,
    presenter: const _InterconnectSubscriptionPresenter(),
  );

  Future<shelf.Response> handle(
    InterconnectRequest request,
    InterconnectCaller caller,
    HostSubscriptionHost h,
  ) => dispatch(request.raw);

  /// 按请求的完整路径分发到订阅路由（门已在端点表过完）。
  Future<shelf.Response> dispatch(shelf.Request request) =>
      _dispatcher.handle(request, path: request.requestedUri.path);
}

shelf.Response _json(Object body, {int status = 200}) => shelf.Response(
  status,
  body: jsonEncode(body),
  headers: const <String, String>{'Content-Type': 'application/json'},
);

shelf.Response _error(int status, String code, String? message) => _json(
  <String, Object?>{'reason': code, 'code': code, 'message': message ?? code},
  status: status,
);

/// 互联这一面的线上形状。
class _InterconnectSubscriptionPresenter extends CtlShelfPresenter {
  const _InterconnectSubscriptionPresenter();

  @override
  Future<Map<String, Object?>> readBody(
    shelf.Request request,
    CtlRoute route,
    Map<String, String> params,
  ) async {
    if (route.method == 'GET' || route.method == 'DELETE') {
      return <String, Object?>{};
    }
    final String text = await readBoundedBodyString(request);
    if (text.trim().isEmpty) return <String, Object?>{};
    final Object? decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw const FormatException('JSON object body required');
    }
    return Map<String, Object?>.from(decoded);
  }

  @override
  shelf.Response reply(CtlRoute route, Object? result) =>
      _json(result ?? const <String, Object?>{'ok': true});

  @override
  shelf.Response failure(
    CtlRoute route,
    Object error,
    StackTrace stack,
    String method,
    String path,
  ) => switch (error) {
    final CtlFailure f => _error(f.status, f.code, f.message),
    final FormatException e => _error(400, 'bad_request', e.message),
    // 其余（请求体超限等）照旧交给互联服务器的统一处理。
    _ => Error.throwWithStackTrace(error, stack),
  };

  @override
  shelf.Response unknownRoute(
    String method,
    String path, {
    required bool pathKnown,
  }) => pathKnown
      ? _error(405, 'method_not_allowed', '$method $path')
      : _error(404, 'not_found', 'Unknown subscriptions route');

  @override
  shelf.Response notReady(CtlRoute route) =>
      _error(409, 'not_ready', 'not_ready');
}
