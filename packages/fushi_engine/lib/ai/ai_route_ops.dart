/// 「外部 AI 操作时，用到 AI 的部分由谁做」的操作与选择记录：app 控制通道与无头服务端
/// admin 共用的唯一实现（声明在 `packages/fushi_cli/lib/src/ops/specs/ai_route_ops.dart`）。
/// 决定存在哪里由宿主的 [AiAgentRouteHost] 给。
library;

import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_action_confirmation.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';

/// 一次选择进操作记录（时间、来源、范围）。记住的那种带撤销凭据，与设置操作的撤销是同一份
/// 载荷；只管这一次的没有可撤销的东西。参数全是固定的键与枚举值，没有要抹掉的内容。
Future<int> recordAiRouteChoice(
  FushiDatabase db,
  AiRouteChoice choice,
  AiRouteSaved saved, {
  required String sessionId,
  AiRouteOpMount mount = AiRouteOpMount.app,
  DateTime Function() clock = DateTime.now,
}) {
  final OpUndoRecord? undo = choice.scope == AiRouteScope.once
      ? null
      : aiRouteUndoRecord(saved.before, saved.after);
  return db.insertAiAgentAction(
    AiAgentActionsCompanion.insert(
      sessionId: sessionId,
      opId: mount.set.id,
      argsJson: jsonEncode(<String, Object?>{
        'op': choice.op,
        'features': choice.features,
        'route': choice.route.name,
        'scope': choice.scope.name,
        'origin': choice.origin.name,
      }),
      risk: OpRisk.write.name,
      // 选择是命令行 / MCP 的调用带来的：只有长期用 API 那种 app 弹过确认。
      confirmation:
          (saved.userConfirmed
                  ? AiActionConfirmation.user
                  : AiActionConfirmation.auto)
              .dbValue,
      resultCode: 'ok',
      undoPayloadJson: Value<String?>(
        undo == null ? null : jsonEncode(undo.storagePayload),
      ),
      beforeText: Value<String?>(undo?.before),
      afterText: Value<String?>(undo?.after),
      createdAt: clock().millisecondsSinceEpoch,
    ),
  );
}

/// 操作本体：宿主按参数注入，挂在哪一面由 [mount] 定。[pendingView]：还没答的那一页给出去之前
/// 过一遍（app 用它遮掉问完之后才上锁的作品）。
List<FushiOp> buildAiRouteOpsFor({
  required AiAgentRouteHost host,
  AiRouteOpMount mount = AiRouteOpMount.app,
  Future<Map<String, Object?>> Function(Map<String, Object?> page)? pendingView,
}) => <FushiOp>[
  mount.list.bind(handler: (OpArgs args) async => _json(host)),
  mount.set.bind(
    handler: (OpArgs args) async {
      final AiFeature? feature = _featureOf(args, mount.feature);
      final AiRoute route = AiRoute.fromWire(
        args.requiredText(AiRouteOps.route),
      )!;
      await _save(
        host,
        args,
        (AiAgentRoutes now) => feature == null
            ? now.withFallback(route)
            : now.withFeature(feature, route),
      );
      return _json(host);
    },
    undo: _undo(host),
  ),
  mount.clear.bind(
    handler: (OpArgs args) async {
      final AiFeature? feature = _featureOf(args, mount.feature);
      await _save(
        host,
        args,
        (AiAgentRoutes now) => feature == null
            ? const AiAgentRoutes()
            : now.withFeature(feature, null),
      );
      return _json(host);
    },
    undo: _undo(host),
  ),
  mount.pending.bind(
    handler: (OpArgs args) async {
      final Map<String, Object?> page = _pendingLog(args).page(
        after: args.integer(AiRouteOps.pendingAfter) ?? 0,
        limit: (args.integer(AiRouteOps.pendingLimit) ?? 50).clamp(1, 200),
      );
      return pendingView == null ? page : await pendingView(page);
    },
  ),
  mount.pendingDone.bind(
    handler: (OpArgs args) async {
      final AiPendingLog log = _pendingLog(args);
      final int n = args.integer(AiRouteOps.pendingNumber)!;
      final List<String> keys = args.strings(AiRouteOps.pendingKeys);
      final Set<String>? done;
      try {
        done = await log.done(n, keys: keys.isEmpty ? null : keys);
      } on AiPendingUnknownKeys catch (e) {
        throw CtlFailure.badRequest(
          '第 $n 份没有这些键：${e.unknown.join('、')}；还没答的是 ${e.known.join('、')}',
        );
      }
      if (done == null) throw CtlFailure.notFound('没有还没答的第 $n 份');
      return <String, Object?>{
        'n': n,
        'done': done.toList(),
        'left': log.total,
      };
    },
    undo: opCustomUndo(
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          <String, Object?>{
            'id':
                '${call.body[AiRouteOps.pendingId.name] ?? call.query[AiRouteOps.pendingId.name]}',
            if (result is Map<String, Object?>) ...<String, Object?>{
              'n': result['n'],
              'done': result['done'],
            },
          },
      describe: (Map<String, Object?> p) => 'aiPending #${p['n']}',
      ownedFields: const <String>{'answered'},
      restore: ConditionalRestore((
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        final Object? n = payload['n'], done = payload['done'];
        if (n is! int || done is! List) {
          return const OpUndoOutcome.failed('撤销载荷不完整');
        }
        final bool ok =
            await AiPendingLog.byId(
              '${payload['id']}',
            )?.reopen(n, done.map((Object? key) => '$key')) ??
            false;
        return ok
            ? const OpUndoOutcome.done()
            : const OpUndoOutcome.superseded(
                '收不回来了：这份待判断项已经不在，或者整理已经按「判断完了」做完了那一步',
              );
      }),
    ),
  ),
];

/// 写入，并把写下那一刻的前后留给撤销：等用户确认期间别处的改动不算在这次头上。
Future<void> _save(
  AiAgentRouteHost host,
  OpArgs args,
  AiAgentRoutes Function(AiAgentRoutes now) change,
) async {
  final AiRouteSaved? saved = await host.save(change);
  args.undoReceipt?.data['saved'] = saved;
}

AiPendingLog _pendingLog(OpArgs args) =>
    AiPendingLog.byId(args.requiredText(AiRouteOps.pendingId)) ??
    (throw const CtlFailure.notFound(
      '没有这份待判断项（已过期，或之后重启过）：再跑一次原来的操作，没答完的会重新交出来',
    ));

AiFeature? _featureOf(OpArgs args, OpParam param) {
  final String? key = args.text(param);
  if (key == null) return null;
  return AiFeature.fromStorageKey(key) ??
      (throw CtlFailure.badRequest(
        '没有 AI 功能「$key」；可选：'
        '${AiFeature.values.map((AiFeature f) => f.storageKey).join(' | ')}',
      ));
}

Map<String, Object?> _json(AiAgentRouteHost host) {
  final AiAgentRoutes routes = host.read();
  return <String, Object?>{
    // null = 每次询问。
    'all': routes.fallback?.name,
    'features': <Map<String, Object?>>[
      for (final AiFeature feature in AiFeature.values)
        _featureJson(host, routes, feature),
    ],
  };
}

Map<String, Object?> _featureJson(
  AiAgentRouteHost host,
  AiAgentRoutes routes,
  AiFeature feature,
) {
  final AiFeatureRouteInfo info = host.describe(feature.storageKey);
  return <String, Object?>{
    'feature': feature.storageKey,
    'route': routes.resolve(feature)?.name,
    'decidedSeparately': routes.byFeature.containsKey(feature),
    'sends': info.sends,
    'provider': info.provider,
    'agentPath': info.agentPath,
    if (info.agentNote != null) 'agentNote': info.agentNote,
    if (info.unavailableReason != null)
      'agentUnavailable': info.unavailableReason,
  };
}

/// 撤销凭据：只记这次真改到的几项，别的决定之后怎么变都不影响、也不会被带回去。
///
/// 经 [OpUndo.record] 生成，与执行 [AiRouteOps.set] 时记的是同一种凭据。
OpUndoRecord aiRouteUndoRecord(AiAgentRoutes before, AiAgentRoutes after) =>
    _undoWith((_, _, _) => _receipt(before, after)).record(
      OpArgs.direct(
        AiRouteOps.set,
        body: const <String, Object?>{'route': 'api'},
      ),
      const <String, Object?>{},
      null,
    );

OpUndoRecord _receipt(
  AiAgentRoutes before,
  AiAgentRoutes after, {
  bool userConfirmed = false,
}) {
  final List<String> changed = after.changedKeys(before);
  Map<String, Object?> of(AiAgentRoutes routes) => <String, Object?>{
    for (final String key in changed) key: routes.routeAt(key)?.name,
  };
  return OpUndoRecord(
    payload: <String, Object?>{'before': of(before), 'after': of(after)},
    before: _summary(of(before)),
    after: _summary(of(after)),
    userConfirmed: userConfirmed,
  );
}

String _summary(Map<String, Object?> routes) => <String>[
  for (final MapEntry<String, Object?> e in routes.entries)
    '${e.key}: ${e.value ?? '-'}',
].join(', ');

OpUndo _undo(AiAgentRouteHost host) => _undoWith((
  OpArgs args,
  Map<String, Object?> before,
  Object? result,
) {
  final AiRouteSaved saved = args.undoReceipt!.data['saved']! as AiRouteSaved;
  return _receipt(
    saved.before,
    saved.after,
    userConfirmed: saved.userConfirmed,
  );
}, host: host);

OpUndo _undoWith(
  OpUndoRecord Function(OpArgs, Map<String, Object?>, Object?) record, {
  AiAgentRouteHost? host,
}) => OpUndo(
  record: record,
  ownedFields: const <String>{'routes'},
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final Object? before = payload['before'], after = payload['after'];
    if (host == null ||
        before is! Map ||
        after is! Map ||
        !fields.contains('routes')) {
      return const OpUndoOutcome.failed('撤销载荷不完整');
    }
    // 要放回的是「以后都用 API」而用户没点头时抛出来，由 [OpUndo.revert] 记成没撤成：记录
    // 还在，之后仍能撤。
    final AiRouteSaved? saved = await host.save((AiAgentRoutes now) {
      for (final MapEntry<Object?, Object?> e in after.entries) {
        if (now.routeAt('${e.key}')?.name != e.value) return null;
      }
      AiAgentRoutes next = now;
      for (final MapEntry<Object?, Object?> e in before.entries) {
        next = next.withRouteAt('${e.key}', AiRoute.fromWire(e.value));
      }
      return next;
    });
    return saved == null
        ? const OpUndoOutcome.superseded('这个决定之后又改过，没有放回')
        : const OpUndoOutcome.done();
  }),
);
