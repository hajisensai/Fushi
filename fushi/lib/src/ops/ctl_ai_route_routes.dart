/// 「外部 AI 操作时，用到 AI 的部分由谁做」：选择机制在 app 的宿主（[aiAgentRouteHostOf]）。
/// `settings.ai.route.*` 的实现在引擎 `ai_route_ops.dart`（与无头服务端共用），声明在
/// `packages/fushi_cli/lib/src/ops/specs/ai_route_ops.dart`，设置页一侧是
/// `ai_agent_route_section.dart`，三处读写同一份偏好（[PreferencesRepository.aiAgentRoutes]）。
library;

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_route_ops.dart';

import 'package:fushi/src/ai/mcp/ai_api_confirm.dart';
import 'package:fushi/src/ai/mcp/ai_mcp_tool_host.dart'
    show kAiMcpSessionPrefix;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_locked_works.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart' show kCliOpSessionId;

export 'package:fushi_engine/ai/ai_route_ops.dart'
    show aiRouteUndoRecord, buildAiRouteOpsFor, recordAiRouteChoice;

/// app 的宿主：决定存在本机偏好里，每次选择记进 AI 操作记录。
/// [routes] 是这个宿主的整张路由表（现取：表里也有要用到本宿主的操作）。
AiAgentRouteHost aiAgentRouteHostOf(
  OpContext context,
  Iterable<CtlRoute> Function() routes,
) => aiAgentRouteHostFor(
  prefs: () => context.preferences,
  database: () => context.appModel.database,
  confirmApi: (AiRouteApiRequest request) =>
      confirmAiRouteApi(context, request),
  ops: () => <String>{
    for (final CtlRoute route in routes())
      if (route.decl case final OpSpec decl) decl.id,
  },
);

AiAgentRouteHost aiAgentRouteHostFor({
  required PreferencesRepository Function() prefs,
  required FushiDatabase Function() database,
  required Set<String> Function() ops,
  required AiRouteApiConfirm confirmApi,
  DateTime Function() clock = DateTime.now,
}) => AiAgentRouteHost(
  read: () => prefs().aiAgentRoutes,
  write: (AiAgentRoutes routes) => prefs().setAiAgentRoutes(routes),
  // 说给人听的「现在用哪家」：读用户真实存的指派，不受当前调用影响。
  providerOf: (AiFeature feature) => prefs().storedAiFeatureAssignments
      .configured(feature, prefs().aiProviders),
  ops: ops,
  confirmApi: confirmApi,
  isAiEnabled: () => prefs().moduleEnabled(ModuleId.ai),
  onChoice: (AiRouteChoice choice, AiRouteSaved saved) => recordAiRouteChoice(
    database(),
    choice,
    saved,
    sessionId: choice.origin == CtlCallOrigin.mcp
        ? '${kAiMcpSessionPrefix}anonymous'
        : kCliOpSessionId,
    clock: clock,
  ),
);

List<FushiOp> buildAiRouteOps(
  AiAgentRouteHost host, {
  required FushiDatabase Function() database,
}) => buildAiRouteOpsFor(
  host: host,
  pendingView: (Map<String, Object?> page) async =>
      (await CtlLockedWorks.load(database())).aiPending(page),
);
