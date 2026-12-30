/// 「外部 AI 操作时，用到 AI 的部分由谁做」：选择机制在 app 的宿主（[aiAgentRouteHostOf]）与
/// `settings.ai.route.*` 的实现。声明在
/// `packages/fushi_cli/lib/src/ops/specs/ai_route_ops.dart`，设置页一侧是
/// `ai_agent_route_section.dart`，三处读写同一份偏好（[PreferencesRepository.aiAgentRoutes]）。
library;

import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';

import 'package:fushi/src/ai/agent/ai_agent_toolbox.dart'
    show redactAiAgentArgs;
import 'package:fushi/src/ai/mcp/ai_mcp_tool_host.dart'
    show kAiMcpSessionPrefix;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart' show kCliOpSessionId;

/// app 的宿主：决定存在本机偏好里，每次选择记进 AI 操作记录。
AiAgentRouteHost aiAgentRouteHostOf(OpContext context) => aiAgentRouteHostFor(
  prefs: () => context.preferences,
  database: () => context.appModel.database,
);

AiAgentRouteHost aiAgentRouteHostFor({
  required PreferencesRepository Function() prefs,
  required FushiDatabase Function() database,
  DateTime Function() clock = DateTime.now,
}) => AiAgentRouteHost(
  read: () => prefs().aiAgentRoutes,
  write: (AiAgentRoutes routes) => prefs().setAiAgentRoutes(routes),
  // 说给人听的「现在用哪家」：读用户真实存的指派，不受当前调用影响。
  providerOf: (AiFeature feature) => prefs().storedAiFeatureAssignments
      .configured(feature, prefs().aiProviders),
  isAiEnabled: () => prefs().moduleEnabled(ModuleId.ai),
  onChoice: (AiRouteChoice choice, AiAgentRoutes before, AiAgentRoutes after) =>
      recordAiRouteChoice(database(), choice, before, after, clock: clock),
);

/// 一次选择进操作记录（时间、来源、范围）。记住的那种带撤销凭据，与
/// [AiRouteOps.set] 的撤销是同一份载荷；只管这一次的没有可撤销的东西。
Future<int> recordAiRouteChoice(
  FushiDatabase db,
  AiRouteChoice choice,
  AiAgentRoutes before,
  AiAgentRoutes after, {
  DateTime Function() clock = DateTime.now,
}) {
  final OpUndoRecord? undo = choice.scope == AiRouteScope.once
      ? null
      : aiRouteUndoRecord(before, after);
  return db.insertAiAgentAction(
    AiAgentActionsCompanion.insert(
      sessionId: choice.origin == CtlCallOrigin.mcp
          ? '${kAiMcpSessionPrefix}anonymous'
          : kCliOpSessionId,
      opId: AiRouteOps.set.id,
      argsJson: jsonEncode(
        redactAiAgentArgs(<String, Object?>{
          'op': choice.op,
          'features': choice.features,
          'route': choice.route.name,
          'scope': choice.scope.name,
          'origin': choice.origin.name,
        }),
      ),
      risk: OpRisk.write.name,
      confirmation: 'user',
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

List<FushiOp> buildAiRouteOps(OpContext context) =>
    buildAiRouteOpsFor(host: aiAgentRouteHostOf(context));

/// 操作本体：宿主按参数注入（测试给内存里的一份）。
List<FushiOp> buildAiRouteOpsFor({required AiAgentRouteHost host}) => <FushiOp>[
  AiRouteOps.list.bind(handler: (OpArgs args) async => _json(host)),
  AiRouteOps.set.bind(
    handler: (OpArgs args) async {
      final AiFeature? feature = _featureOf(args);
      final AiRoute route = AiRoute.fromWire(
        args.requiredText(AiRouteOps.route),
      )!;
      final AiAgentRoutes routes = host.read();
      await host.write(
        feature == null
            ? routes.withFallback(route)
            : routes.withFeature(feature, route),
      );
      return _json(host);
    },
    undo: _undo(read: host.read, write: host.write),
  ),
  AiRouteOps.clear.bind(
    handler: (OpArgs args) async {
      final AiFeature? feature = _featureOf(args);
      await host.write(
        feature == null
            ? const AiAgentRoutes()
            : host.read().withFeature(feature, null),
      );
      return _json(host);
    },
    undo: _undo(read: host.read, write: host.write),
  ),
];

AiFeature? _featureOf(OpArgs args) {
  final String? key = args.text(AiRouteOps.feature);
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
    _undo(read: () => after, write: (_) async {}).record(
      OpArgs.direct(
        AiRouteOps.set,
        body: const <String, Object?>{'route': 'api'},
      ),
      <String, Object?>{'routes': before.toJson()},
      null,
    );

OpUndoRecord _receipt(AiAgentRoutes before, AiAgentRoutes after) {
  final List<String> changed = after.changedKeys(before);
  Map<String, Object?> of(AiAgentRoutes routes) => <String, Object?>{
    for (final String key in changed) key: routes.routeAt(key)?.name,
  };
  return OpUndoRecord(
    payload: <String, Object?>{'before': of(before), 'after': of(after)},
    before: _summary(of(before)),
    after: _summary(of(after)),
  );
}

String _summary(Map<String, Object?> routes) => <String>[
  for (final MapEntry<String, Object?> e in routes.entries)
    '${e.key}: ${e.value ?? '-'}',
].join(', ');

OpUndo _undo({
  required AiAgentRoutes Function() read,
  required Future<void> Function(AiAgentRoutes routes) write,
}) => OpUndo(
  capture: (OpArgs args) async => <String, Object?>{'routes': read().toJson()},
  record: (OpArgs args, Map<String, Object?> before, Object? result) =>
      _receipt(AiAgentRoutes.fromJson(before['routes'] as String?), read()),
  ownedFields: const <String>{'routes'},
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final Object? before = payload['before'], after = payload['after'];
    if (before is! Map || after is! Map || !fields.contains('routes')) {
      return const OpUndoOutcome.failed('撤销载荷不完整');
    }
    AiAgentRoutes routes = read();
    for (final MapEntry<Object?, Object?> e in after.entries) {
      if (routes.routeAt('${e.key}')?.name != e.value) {
        return const OpUndoOutcome.superseded('这个决定之后又改过，没有放回');
      }
    }
    for (final MapEntry<Object?, Object?> e in before.entries) {
      routes = routes.withRouteAt('${e.key}', AiRoute.fromWire(e.value));
    }
    await write(routes);
    return const OpUndoOutcome.done();
  }),
);
