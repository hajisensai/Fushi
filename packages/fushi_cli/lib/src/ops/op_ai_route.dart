/// 外部 AI 操作 Fushi 时，用到 AI 的那部分由谁做：用 API，还是外部 AI 自己做
/// （`docs/specs/2026-12-30-ai-agent-route-choice-design.md`）。
///
/// 分三件事，各只有一处：
/// - **声明**：操作写 [OpAiUse]（用哪个功能、AI 是主要工作还是顺带），参数
///   [kAiRouteParam] / [kAiRouteScopeParam] 由声明派生；
/// - **入口**：[CtlRoute] 在调处理器之前按声明解析选择，没决定的回
///   [kAiRouteRequiredCode]，主要工作交给外部 AI 的回 [kAiRouteAgentCode]；
/// - **上下文**：[AiCallContext] 随 zone 带进处理器与它的异步续体，发请求的地方
///   （`AiChatClient`）照它核对。脱离 zone 的执行路径（任务队列）把它随任务带走，
///   app 自己的后台任务用 [AiCallContext.detached] 起。
///
/// 只有外部 AI 发起的调用（[CtlCallOrigin.isExternalAi]）受约束。
library;

import 'dart:async';
import 'dart:collection';

import 'package:fushi_cli/src/ctl_routes.dart';
import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

/// 一次调用从哪来。
enum CtlCallOrigin {
  /// app 自己：界面、后台任务、撤销、组合操作的内部调用，以及配对设备在它自己的界面里
  /// 经互联发起的调用。
  app,

  /// app 内置的 AI 助手：用户在那里说话就是在用 API。
  assistant,

  /// 外部 AI 经 MCP。
  mcp,

  /// 外部 AI（或人在终端里）经本机控制通道，即 `fushi_cli`。
  cli;

  /// 受选择机制约束的来源。
  bool get isExternalAi => this == mcp || this == cli;
}

/// AI 那部分由谁做。
enum AiRoute {
  /// 用 Fushi 里配置的 AI 提供商。
  api,

  /// 外部 AI 自己做，Fushi 不发请求。
  agent;

  static AiRoute? fromWire(Object? value) {
    for (final AiRoute route in values) {
      if (route.name == value) return route;
    }
    return null;
  }
}

/// 一次选择管多大范围。
enum AiRouteScope {
  once,
  feature,
  all;

  static AiRouteScope? fromWire(Object? value) {
    for (final AiRouteScope scope in values) {
      if (scope.name == value) return scope;
    }
    return null;
  }
}

/// AI 在一个操作里是什么角色。
enum OpAiRole {
  /// 没有 AI 这个操作就没有意义。
  primary,

  /// 规则先判，判不出来才问 AI。
  assist,
}

/// 一个操作用到的一项 AI 功能。
class OpAiUse {
  const OpAiUse.primary(this.feature, {this.when}) : role = OpAiRole.primary;
  const OpAiUse.assist(this.feature, {this.when}) : role = OpAiRole.assist;

  /// 功能键（引擎的 `AiFeature.storageKey`；本包不依赖引擎，由守卫核对）。
  final String feature;
  final OpAiRole role;

  /// 按参数判这次会不会真用到；null = 每次都会。要看 app 状态的写进 [OpAiRuntime]。
  final bool Function(CtlCall call)? when;
}

/// 要看宿主状态才知道的部分，绑定实现时给。
class OpAiRuntime {
  const OpAiRuntime({this.needed, this.estimate});

  /// 这次调用会不会真用到 [OpAiUse.feature]。
  final FutureOr<bool> Function(CtlCall call, String feature)? needed;

  /// 预计发几次请求；算不出来回 null，不编数字。
  final FutureOr<int?> Function(CtlCall call, String feature)? estimate;
}

/// 这次由谁做 AI 那部分。声明了 [OpAiUse] 的操作自动带上。
const OpParam kAiRouteParam = OpParam.string(
  'aiRoute',
  description:
      'Who does the AI part of this operation: "api" = the AI provider '
      'configured in Fushi (may cost the user money), "agent" = you do it '
      'yourself through the operations named in agentPath, Fushi sends no AI '
      'request. Ask the user; never choose for them. Omit it to use what the '
      'user decided earlier.',
  enumValues: <String>['api', 'agent'],
);

const OpParam kAiRouteScopeParam = OpParam.string(
  'aiRouteScope',
  description:
      'How far the aiRoute choice goes, also asked from the user: "once" '
      '(default, only this call), "feature" (remember for this AI feature) or '
      '"all" (remember for every AI feature).',
  enumValues: <String>['once', 'feature', 'all'],
);

const List<OpParam> kAiRouteParams = <OpParam>[
  kAiRouteParam,
  kAiRouteScopeParam,
];

/// 还没决定由谁做（HTTP 422，CLI 退出码 `kExitChoiceRequired`）。
const String kAiRouteRequiredCode = 'ai_route_required';

/// 用户选了外部 AI 自己做，而这个操作的主要工作就是 AI：不执行，指向读写操作。
const String kAiRouteAgentCode = 'ai_route_agent';

/// 结果里交给外部 AI 判断的项。
const String kAiPendingKey = 'aiPending';

/// 一项功能交给外部 AI 时走哪些操作，以及问用户时要说清的事。
class AiFeatureRouteInfo {
  const AiFeatureRouteInfo({
    required this.sends,
    this.provider,
    this.agentPath = const <String>[],
    this.agentNote,
    this.unavailableReason,
  });

  /// 选 API 时会发给提供商什么。
  final String sends;

  /// 当前指派的提供商；null = 还没指派，选 API 前要先去设置里配。
  final String? provider;

  /// 外部 AI 自己做时用的操作 id，按读、写的顺序。
  final List<String> agentPath;

  /// 路径不是操作 id 的部分（设置项、现有命令）。
  final String? agentNote;

  /// 外部 AI 做不了的理由；null = 做得了。
  final String? unavailableReason;
}

/// 外部 AI 带来的一次选择。
class AiRouteChoice {
  const AiRouteChoice({
    required this.op,
    required this.origin,
    required this.features,
    required this.route,
    required this.scope,
  });

  final String op;
  final CtlCallOrigin origin;

  /// 这次选择要记到的功能（[AiRouteScope.once] 时是这次用到的功能）。
  final List<String> features;
  final AiRoute route;
  final AiRouteScope scope;
}

/// 宿主：解析与保存选择。实现在引擎（`ai_agent_route.dart`），解析顺序只在那里写一次。
abstract interface class OpAiRouteHost {
  /// AI 模块开着。关着时顺带用 AI 的操作本来就不发请求，不问。
  bool get aiEnabled;

  /// 本次 > 功能级 > 全部 > 未决定（null）。
  AiRoute? resolve(String feature, {AiRoute? once});

  AiFeatureRouteInfo describe(String feature);

  /// 记下一次选择：每次都进操作记录，[AiRouteScope.feature] / [AiRouteScope.all] 另存决定。
  Future<void> remember(AiRouteChoice choice);
}

/// 一项交给外部 AI 判断的工作：规则判不出来、原本要问提供商的。
class AiPendingItem {
  const AiPendingItem({
    required this.feature,
    required this.question,
    required this.input,
    required this.writeBack,
  });

  final String feature;

  /// 要判断什么。
  final String question;

  /// 判断所需的输入，与原本发给提供商的内容同源。
  final Map<String, Object?> input;

  /// 用哪个操作写回：`{op, args}`，args 里已知的填好、要判断的写成 `<...>`。
  final List<Map<String, Object?>> writeBack;

  Map<String, Object?> toJson() => <String, Object?>{
    'feature': feature,
    'question': question,
    'input': input,
    'writeBack': writeBack,
  };
}

/// 一次调用攒下的 [AiPendingItem]。组合操作里的内层调用同时记到外层。
final class AiPendingLog {
  AiPendingLog([this._outer]);

  final AiPendingLog? _outer;
  final List<AiPendingItem> _items = <AiPendingItem>[];

  List<AiPendingItem> get items => UnmodifiableListView<AiPendingItem>(_items);
  bool get isEmpty => _items.isEmpty;

  void add(AiPendingItem item) {
    _items.add(item);
    _outer?.add(item);
  }

  List<Map<String, Object?>> toJson() => <Map<String, Object?>>[
    for (final AiPendingItem item in _items) item.toJson(),
  ];
}

/// 当前上下文对一项 AI 功能的结论。
enum AiPermission {
  /// 不是外部 AI 发起的，不受约束。
  unrestricted,

  /// 用户选了用 API。
  api,

  /// 用户选了外部 AI 自己做：不发请求，要问的记进 [AiCallContext.pending]。
  agent,

  /// 外部 AI 发起、用户没为这项功能做过选择（操作漏了声明）：不发请求。
  undecided,
}

/// 一次调用的来源与 AI 选择，随 zone 带进处理器和它的异步续体。
///
/// 任务队列会在别的 zone 里执行：入队时取 [current]，执行时 [run] 包起来。app 自己的
/// 后台任务（自动整理、下载后识别作品……）可能是外部 AI 的一次调用顺带触发的，用
/// [detached] 起，行为与在 app 里点按钮相同。
final class AiCallContext {
  AiCallContext({
    required this.origin,
    this.op,
    Map<String, AiRoute> routes = const <String, AiRoute>{},
    AiPendingLog? pending,
    this.host,
  }) : routes = Map<String, AiRoute>.unmodifiable(routes),
       pending = pending ?? AiPendingLog();

  static final Object _zoneKey = Object();

  static AiCallContext? get current => Zone.current[_zoneKey] as AiCallContext?;

  final CtlCallOrigin origin;

  /// 操作 id（给错误文案用）；没进操作目录的端点为 null。
  final String? op;

  /// 这次调用里各功能的选择。
  final Map<String, AiRoute> routes;
  final AiPendingLog pending;

  /// 解析这次选择的宿主：交给外部 AI 的那一问据此给出这个宿主真有的写回操作。
  final OpAiRouteHost? host;

  T run<T>(T Function() body) =>
      runZoned<T>(body, zoneValues: <Object, Object?>{_zoneKey: this});

  /// 在 [context] 下执行；null（入队时不在任何调用里）等于 [detached]。
  static T runIn<T>(AiCallContext? context, T Function() body) =>
      context == null ? detached(body) : context.run(body);

  /// 以 app 自己的身份执行：不继承正在进行的外部调用。
  static T detached<T>(T Function() body) =>
      runZoned<T>(body, zoneValues: <Object, Object?>{_zoneKey: null});

  /// 把 [body] 绑在当前上下文上：以后在哪个 zone 里调都算这次调用的（任务的续跑口）。
  static T Function() bound<T>(T Function() body) {
    final AiCallContext? context = current;
    return () => runIn(context, body);
  }

  AiPermission permissionOf(String feature) => !origin.isExternalAi
      ? AiPermission.unrestricted
      : switch (routes[feature]) {
          AiRoute.api => AiPermission.api,
          AiRoute.agent => AiPermission.agent,
          null => AiPermission.undecided,
        };

  static AiPermission permissionFor(String feature) =>
      current?.permissionOf(feature) ?? AiPermission.unrestricted;
}

/// 一条路由的 AI 声明与宿主（[CtlRoute] 持有，在它的唯一入口里执行）。
final class OpAiGate {
  OpAiGate({required this.op, required this.uses, this.runtime});

  final String op;
  final List<OpAiUse> uses;
  final OpAiRuntime? runtime;

  /// 按声明、参数与宿主状态挑出这次真会用到的。
  Future<List<OpAiUse>> _needed(CtlCall call, OpAiRouteHost? host) async {
    final List<OpAiUse> out = <OpAiUse>[];
    for (final OpAiUse use in uses) {
      if (!(use.when?.call(call) ?? true)) continue;
      if (use.role == OpAiRole.assist && host != null && !host.aiEnabled) {
        continue;
      }
      if (!await (runtime?.needed?.call(call, use.feature) ?? true)) continue;
      out.add(use);
    }
    return out;
  }

  /// 解析这次调用的选择。没决定、或主要工作交给了外部 AI 时抛 [CtlFailure]。
  ///
  /// [inherited]：组合操作的外层已经定下的选择。[remember] 为 false 时只核对、不保存。
  Future<Map<String, AiRoute>> resolve(
    CtlCall call, {
    required CtlCallOrigin origin,
    required OpAiRouteHost? host,
    Map<String, AiRoute> inherited = const <String, AiRoute>{},
    bool remember = true,
  }) async {
    final (AiRoute? once, AiRouteScope scope) = _explicit(call);
    final List<OpAiUse> needed = await _needed(call, host);
    if (needed.isEmpty) return inherited;

    AiRoute? storedOf(OpAiUse use) =>
        inherited[use.feature] ?? host?.resolve(use.feature);
    final List<OpAiUse> undecided = <OpAiUse>[
      for (final OpAiUse use in needed)
        if (storedOf(use) == null) use,
    ];
    if (once == null && undecided.isNotEmpty) {
      throw await _failure(
        kAiRouteRequiredCode,
        '这个操作会用到 AI，请先问用户：用 API，还是由外部 AI 自己做',
        call,
        undecided,
        host,
        ask: true,
      );
    }
    final Map<String, AiRoute> routes = <String, AiRoute>{
      ...inherited,
      for (final OpAiUse use in needed)
        use.feature:
            host?.resolve(use.feature, once: once ?? inherited[use.feature]) ??
            once ??
            storedOf(use)!,
    };
    if (once != null && remember) {
      await host?.remember(
        AiRouteChoice(
          op: op,
          origin: origin,
          // 问的是还没决定的那几项：答案不改掉用户先前单独定过的。
          features: <String>[
            for (final OpAiUse use
                in scope == AiRouteScope.feature && undecided.isNotEmpty
                    ? undecided
                    : needed)
              use.feature,
          ],
          route: once,
          scope: scope,
        ),
      );
    }
    final List<OpAiUse> handedOver = <OpAiUse>[
      for (final OpAiUse use in needed)
        if (use.role == OpAiRole.primary &&
            routes[use.feature] == AiRoute.agent)
          use,
    ];
    if (handedOver.isNotEmpty) {
      throw await _failure(
        kAiRouteAgentCode,
        '用户选了由外部 AI 自己做，没有发出 AI 请求；用 agentPath 里的操作完成',
        call,
        handedOver,
        host,
        ask: false,
      );
    }
    return routes;
  }

  static (AiRoute?, AiRouteScope) _explicit(CtlCall call) {
    Object? read(OpParam param) {
      final Object? raw = call.body[param.name] ?? call.query[param.name];
      return raw == null || '$raw'.trim().isEmpty
          ? null
          : coerceOpParam(param, raw);
    }

    final AiRoute? route = AiRoute.fromWire(read(kAiRouteParam));
    final Object? scope = read(kAiRouteScopeParam);
    if (scope != null && route == null) {
      throw CtlFailure.badRequest(
        '${kAiRouteScopeParam.name} 要和 ${kAiRouteParam.name} 一起给',
      );
    }
    return (route, AiRouteScope.fromWire(scope) ?? AiRouteScope.once);
  }

  Future<CtlFailure> _failure(
    String code,
    String message,
    CtlCall call,
    List<OpAiUse> uses,
    OpAiRouteHost? host, {
    required bool ask,
  }) async {
    final List<Map<String, Object?>> features = <Map<String, Object?>>[];
    for (final OpAiUse use in uses) {
      final AiFeatureRouteInfo? info = host?.describe(use.feature);
      features.add(<String, Object?>{
        'feature': use.feature,
        'role': use.role.name,
        'sends': info?.sends,
        'provider': info?.provider,
        'estimatedRequests': ask
            ? await runtime?.estimate?.call(call, use.feature)
            : 0,
        'agentPath': info?.agentPath ?? const <String>[],
        if (info?.agentNote != null) 'agentNote': info!.agentNote,
        if (info?.unavailableReason != null)
          'agentUnavailable': info!.unavailableReason,
      });
    }
    return CtlFailure(422, code, message, <String, Object?>{
      'op': op,
      'features': features,
      if (ask) ...<String, Object?>{
        'routes': <String>[for (final AiRoute r in AiRoute.values) r.name],
        'scopes': <String>[
          for (final AiRouteScope s in AiRouteScope.values) s.name,
        ],
        'retryWith': <String, Object?>{
          kAiRouteParam.name: '<user choice: api | agent>',
          kAiRouteScopeParam.name: '<user choice: once | feature | all>',
        },
      },
    });
  }
}

/// 把这次攒下的待判断项并进结果。
Object? withAiPending(Object? result, AiPendingLog pending) {
  if (pending.isEmpty) return result;
  return switch (result) {
    null => <String, Object?>{'ok': true, kAiPendingKey: pending.toJson()},
    final CtlReply reply => CtlReply(
      reply.status,
      withAiPending(reply.body, pending),
    ),
    // 处理器自己带了（后台任务的状态）就不再覆盖。
    final Map<Object?, Object?> map when map.containsKey(kAiPendingKey) =>
      result,
    final Map<Object?, Object?> map => <String, Object?>{
      for (final MapEntry<Object?, Object?> e in map.entries)
        '${e.key}': e.value,
      kAiPendingKey: pending.toJson(),
    },
    _ => <String, Object?>{'result': result, kAiPendingKey: pending.toJson()},
  };
}
