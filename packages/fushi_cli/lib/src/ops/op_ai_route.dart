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
import 'dart:convert';

import 'package:fushi_cli/src/ctl_routes.dart';
import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';
import 'package:fushi_cli/src/process_local_id.dart';

part 'ai_pending.dart';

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
  const OpAiRuntime({this.needed, this.decided, this.estimate});

  /// 这次调用会不会真用到 [OpAiUse.feature]。
  final FutureOr<bool> Function(CtlCall call, String feature)? needed;

  /// 这次接着做的那件事（一场已开的对话）开头时定下的选择，先于记住的决定；null = 没有。
  /// 它只是「不用再问」：调用显式带了选择时照样以那个为准，不能写成 [needed] = false。
  final AiRoute? Function(CtlCall call, String feature)? decided;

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
      '"all" (every AI feature, also remembered). "all" decides this whole '
      'call, including features the user decided separately before; those '
      'saved separate choices stay as they were for later calls. Remembering '
      '"api" makes Fushi ask the user in its own window and waits up to 2 '
      'minutes; without their approval nothing is saved and this call does '
      'not run.',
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

/// 外部 AI 要把「以后都用 API」长期记下来，而用户没有在 app 里点同意（拒绝、没人回答、
/// 弹不出来）：什么都没存，这次的操作也没执行。
const String kAiRouteNotConfirmedCode = 'ai_route_not_confirmed';

/// 操作漏声明了会用到的 AI 功能，请求已拦下（HTTP 500）。与别的失败不同：处理器已经跑过，
/// 规则那部分可能已经写下了，重试会再写一遍（[AiRouteUndeclaredFailure]）。
const String kAiRouteUndeclaredCode = 'ai_route_undeclared';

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

  /// 这次的答案管的功能：没决定过的那几项；都决定过、或范围是「全部」时是这次用到的全部。
  final List<String> features;
  final AiRoute route;
  final AiRouteScope scope;
}

/// 宿主：解析与保存选择。实现在引擎（`ai_agent_route.dart`），解析顺序只在那里写一次。
abstract interface class OpAiRouteHost {
  /// AI 模块开着。关着时顺带用 AI 的操作本来就不发请求，不问。
  bool get aiEnabled;

  /// 记住的决定：功能级 > 全部 > 未决定（null）。本次的答案由 [OpAiGate.resolve] 叠上去。
  AiRoute? resolve(String feature);

  AiFeatureRouteInfo describe(String feature);

  /// 这个宿主的操作目录里有没有 [op]：引擎共用的流程按 app 的操作写写回，换个宿主可能没有。
  bool hasOp(String op);

  /// 外部 AI 答完一项之后，提问的流程落账失败（写回本身已经生效）：记日志。
  void settleFailed(Object error, StackTrace stack);

  /// 记下一次选择：每次都进操作记录，[AiRouteScope.feature] / [AiRouteScope.all] 另存决定。
  /// 要长期用 API 而用户没在 app 里同意时抛 [kAiRouteNotConfirmedCode]，这次调用随之不执行。
  Future<void> remember(AiRouteChoice choice);
}

/// 外部 AI 发起的操作没声明会用到这项 AI 功能，却走到了发请求：操作目录漏写 `aiUses`，是
/// 编程错误。抛它的同时记在 [AiCallContext.violation] 上：中途被「提供商没给答案就退回规则」
/// 的宽泛 catch 吞掉也不会变成一次正常的成功，由路由的唯一入口重新抛出。
class AiRouteUndeclaredException extends Error {
  AiRouteUndeclaredException(this.feature, this.op);

  /// 功能键；null = 客户端没绑定功能。
  final String? feature;
  final String? op;

  @override
  String toString() =>
      'AiRouteUndeclaredException: ${op ?? '(未登记的端点)'} 没有声明会用到 AI 功能 '
      '${feature ?? '(未绑定)'}，已拦下请求';
}

/// [AiRouteUndeclaredException] 在入口处的样子：说清数据可能已经写了、不要重试，并带上处理器
/// 的结果与撤销记录。
class AiRouteUndeclaredFailure extends CtlFailure {
  AiRouteUndeclaredFailure(
    this.cause, {
    required this.mayHaveWritten,
    this.returned = false,
    this.result,
    this.sensitiveResult = false,
    this.undo,
    this.undoActionId,
  }) : super(
         500,
         kAiRouteUndeclaredCode,
         '$cause。${mayHaveWritten ? '不用 AI 的那部分可能已经生效，不要重试；'
                   '先看 details 里的结果，不想要就撤销' : '没有写入任何东西'}',
         <String, Object?>{
           'op': cause.op,
           'feature': cause.feature,
           'mayHaveWritten': mayHaveWritten,
           'retry': false,
           if (returned && sensitiveResult)
             'resultWithheld': true
           else if (returned)
             'result': switch (result) {
               final CtlReply reply => reply.body,
               _ => result,
             },
           'undoActionId': ?undoActionId,
         },
       );

  final AiRouteUndeclaredException cause;
  final bool mayHaveWritten;

  /// 处理器跑完并给了 [result]；false = 它自己也抛了。
  final bool returned;
  final Object? result;

  /// [result] 里有一次性凭据（[OpSpec.sensitiveResult]）：只在进程内留着（撤销记录要用），
  /// 不进 [details]，哪个调用面都带不出去。
  final bool sensitiveResult;

  /// 已经生效的那部分怎么撤销；调用器填上，由记操作记录的那一层换成 [undoActionId]。
  final OpUndoRecord? undo;
  final int? undoActionId;

  AiRouteUndeclaredFailure withUndo(OpUndoRecord? undo, {int? actionId}) =>
      AiRouteUndeclaredFailure(
        cause,
        mayHaveWritten: mayHaveWritten,
        returned: returned,
        result: result,
        sensitiveResult: sensitiveResult,
        undo: undo,
        undoActionId: actionId,
      );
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
    this.host,
    AiPendingLog? pending,
  }) : routes = Map<String, AiRoute>.unmodifiable(routes),
       _outer = null,
       pending = pending ?? AiPendingLog();

  /// 组合操作的内层调用：同一次外部调用的一部分，待判断项与漏声明都记在一处。
  AiCallContext.nested(
    AiCallContext outer, {
    this.op,
    required Map<String, AiRoute> routes,
    OpAiRouteHost? host,
  }) : routes = Map<String, AiRoute>.unmodifiable(routes),
       _outer = outer,
       origin = outer.origin,
       host = outer.host ?? host,
       pending = outer.pending;

  static final Object _zoneKey = Object();
  static final Object _callerKey = Object();

  static AiCallContext? get current => switch (Zone.current[_zoneKey]) {
    final AiCallContext context => context,
    _ => null,
  };

  /// 正在执行的这件事是谁发起的；不在任何调用里（app 的界面、后台任务）是
  /// [CtlCallOrigin.app]。与 [current] 只差在撤销：撤销不受 AI 选择约束（[current] 为 null），
  /// 但仍认得出是外部 AI 要撤的——把「用 API」长期存回去同样要用户点头。
  static CtlCallOrigin get caller => switch (Zone.current[_callerKey]) {
    final CtlCallOrigin origin => origin,
    _ => CtlCallOrigin.app,
  };

  final CtlCallOrigin origin;

  /// 操作 id（给错误文案用）；没进操作目录的端点为 null。
  final String? op;

  /// 这次调用里各功能的选择。
  final Map<String, AiRoute> routes;
  final AiPendingLog pending;

  /// 解析这次选择的宿主：交给外部 AI 的那一问据此给出这个宿主真有的写回操作。
  final OpAiRouteHost? host;
  final AiCallContext? _outer;

  /// 这次调用、或它里面的组合调用走到了没声明的 AI 功能（最先那次）；null = 没有。同一个
  /// 外层里别的内层调用出的事不算在这里：它们各自报各自的。
  AiRouteUndeclaredException? get violation => _violation;
  AiRouteUndeclaredException? _violation;

  /// 从最里层到最外层的操作 id。
  Iterable<String?> get opChain sync* {
    for (AiCallContext? at = this; at != null; at = at._outer) {
      yield at.op;
    }
  }

  /// [feature] 没声明却要发请求：在这一层和它的每个外层各记一次，抛出。
  Never refuseUndeclared(String? feature) {
    final AiRouteUndeclaredException error = AiRouteUndeclaredException(
      feature,
      op,
    );
    for (AiCallContext? at = this; at != null; at = at._outer) {
      at._violation ??= error;
    }
    throw error;
  }

  /// 在这个上下文里跑 [body]，跑完核对有没有漏声明：有就抛 [AiRouteUndeclaredFailure]，
  /// 哪怕 [body] 里某个宽泛的 catch 把它吞掉了。凡是替外部 AI 起一次执行的入口都用它，不用
  /// 裸的 [run]。[writes]：[body] 会不会写东西；[sensitiveResult]：结果里有没有一次性凭据。
  Future<T> runGuarded<T>(
    FutureOr<T> Function() body, {
    required bool writes,
    bool sensitiveResult = false,
  }) async {
    final T result;
    try {
      result = await run(body);
    } on Object catch (_, stack) {
      if (_violation case final AiRouteUndeclaredException cause) {
        Error.throwWithStackTrace(
          AiRouteUndeclaredFailure(cause, mayHaveWritten: writes),
          stack,
        );
      }
      rethrow;
    }
    if (_violation case final AiRouteUndeclaredException cause) {
      throw AiRouteUndeclaredFailure(
        cause,
        mayHaveWritten: writes,
        returned: true,
        result: result,
        sensitiveResult: sensitiveResult,
      );
    }
    return result;
  }

  /// 把一项交给外部 AI 判断——进 [pending] 的唯一入口。
  ///
  /// 写回操作在这里按宿主核对，别处不判：引擎共用的流程按 app 的操作写，这个宿主没有的
  /// 去掉；一条都不剩（或本来就没写）时换成宿主自己给这项功能的那套（[OpAiRouteHost.describe]），
  /// 连同做不了的理由。跟着原写回走的说明（[AiPendingItem.note]）这时不再适用。
  void handOver(AiPendingItem item) {
    final OpAiRouteHost? host = this.host;
    final List<AiSettle> settles = _currentSettles();
    if (host == null) return pending._add(item, settles: settles);
    final List<Map<String, Object?>> real = <Map<String, Object?>>[
      for (final Map<String, Object?> step in item.writeBack)
        if (host.hasOp('${step['op']}')) step,
    ];
    if (real.isNotEmpty) {
      return pending._add(
        real.length == item.writeBack.length
            ? item
            : item._withWriteBack(real, note: item.note),
        settles: settles,
      );
    }
    final AiFeatureRouteInfo info = host.describe(item.feature);
    pending._add(
      item._withWriteBack(<Map<String, Object?>>[
        for (final String op in info.agentPath)
          if (host.hasOp(op)) <String, Object?>{'op': op},
      ], note: info.unavailableReason ?? info.agentNote),
      settles: settles,
    );
  }

  T run<T>(T Function() body) => runZoned<T>(
    body,
    zoneValues: <Object, Object?>{_zoneKey: this, _callerKey: origin},
  );

  /// 在 [context] 下执行；null（入队时不在任何调用里）等于 [detached]。
  static T runIn<T>(AiCallContext? context, T Function() body) =>
      context == null ? detached(body) : context.run(body);

  /// [runGuarded]；[context] 为 null 等于 [detached]。
  static Future<T> runGuardedIn<T>(
    AiCallContext? context,
    FutureOr<T> Function() body, {
    required bool writes,
  }) => context == null
      ? detached<Future<T>>(() async => body())
      : context.runGuarded(body, writes: writes);

  /// 以 app 自己的身份执行：不继承正在进行的外部调用。
  static T detached<T>(T Function() body) => runZoned<T>(
    body,
    zoneValues: <Object, Object?>{_zoneKey: null, _callerKey: null},
  );

  /// 撤销：不受 AI 选择约束，但记得是谁要撤的（[caller]）。
  static T reverting<T>(T Function() body) =>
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
        inherited[use.feature] ??
        runtime?.decided?.call(call, use.feature) ??
        host?.resolve(use.feature);
    final List<OpAiUse> undecided = <OpAiUse>[
      for (final OpAiUse use in needed)
        if (storedOf(use) == null) use,
    ];
    // 主要工作已经定了由外部 AI 做：这个操作反正不会执行，别再问其余几项。
    final List<OpAiUse> settledToAgent = <OpAiUse>[
      if (once == null)
        for (final OpAiUse use in needed)
          if (use.role == OpAiRole.primary && storedOf(use) == AiRoute.agent)
            use,
    ];
    if (settledToAgent.isNotEmpty) {
      throw await _handedOver(call, settledToAgent, host);
    }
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
    // 这次的答案管哪几项：说的是「全部」就管这次用到的每一项，以前单独定过的也按刚说的来
    // （存下的单独决定不动，下次照旧，见宿主的 [OpAiRouteHost.remember]）；否则还有没决定的
    // 就只管那几项（问的就是它们，已经定过的用户没被问到），全都决定过才是整次覆盖。
    final Set<String> answered = <String>{
      if (once != null)
        for (final OpAiUse use
            in scope == AiRouteScope.all || undecided.isEmpty
                ? needed
                : undecided)
          use.feature,
    };
    final Map<String, AiRoute> routes = <String, AiRoute>{
      ...inherited,
      for (final OpAiUse use in needed)
        use.feature: answered.contains(use.feature) ? once! : storedOf(use)!,
    };
    if (once != null && remember) {
      await host?.remember(
        AiRouteChoice(
          op: op,
          origin: origin,
          features: answered.toList(growable: false),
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
      throw await _handedOver(call, handedOver, host);
    }
    return routes;
  }

  Future<CtlFailure> _handedOver(
    CtlCall call,
    List<OpAiUse> uses,
    OpAiRouteHost? host,
  ) => _failure(
    kAiRouteAgentCode,
    '用户选了由外部 AI 自己做，没有发出 AI 请求；用 agentPath 里的操作完成',
    call,
    uses,
    host,
    ask: false,
  );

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

/// 把这次攒下的待判断项（第一页）并进结果。
Object? withAiPending(Object? result, AiPendingLog pending) {
  if (pending.isEmpty) return result;
  return switch (result) {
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
      ...pending.page(),
    },
    null => <String, Object?>{'ok': true, ...pending.page()},
    _ => <String, Object?>{'result': result, ...pending.page()},
  };
}
