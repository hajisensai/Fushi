import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ai/ai_feature_title.dart';
import 'package:fushi/src/ai/mcp/ai_mcp_tool_host.dart';
import 'package:fushi/src/ai/mcp/external_ai_confirm.dart';
import 'package:fushi/src/ops/op_context.dart';

/// 有人（命令行、MCP、应用内 AI 助手）要把「外部 AI 用到 AI 时一律用 API」长期记下来：在 app
/// 里问用户一次。记住之后不再询问、会持续产生费用，而发起方说「用户选过」程序核实不了，所以
/// 只认用户在这个弹窗里点的。只这一次的选择不到这里来。
Future<AiRouteApiAnswer> confirmAiRouteApi(
  OpContext context,
  AiRouteApiRequest request,
) async {
  final McpCallContext? call = AiMcpToolHost.currentCall;
  final McpCancellation cancellation =
      call?.cancellation ?? const McpCancellation.never();
  final AiMcpConfirmOutcome outcome = await confirmForExternalAi(
    context,
    cancellation: cancellation,
    stillNeeded: request.stillNeeded,
    show: (BuildContext ui) => showAiRouteApiConfirmDialog(
      ui,
      client: switch (request.origin) {
        CtlCallOrigin.mcp => call?.client.label ?? 'MCP',
        CtlCallOrigin.assistant => t.ai_agent_title,
        CtlCallOrigin.cli || CtlCallOrigin.app => 'fushi_cli',
      },
      grant: request.grant,
      cancellation: cancellation,
    ),
  );
  return switch (outcome) {
    AiMcpConfirmOutcome.approved => AiRouteApiAnswer.approved,
    AiMcpConfirmOutcome.declined => AiRouteApiAnswer.declined,
    AiMcpConfirmOutcome.expired => AiRouteApiAnswer.expired,
    AiMcpConfirmOutcome.unavailable => AiRouteApiAnswer.unavailable,
    AiMcpConfirmOutcome.cancelled => AiRouteApiAnswer.cancelled,
  };
}

/// 确认框本身（单独暴露给测试）。[client] 是发起方自报的名字，只作展示。
Future<AiMcpConfirmOutcome> showAiRouteApiConfirmDialog(
  BuildContext ui, {
  required String client,
  required AiRouteApiGrant grant,
  McpCancellation cancellation = const McpCancellation.never(),
  Duration timeout = kExternalAiConfirmTimeout,
}) => showExternalAiConfirmDialog(
  ui,
  cancellation: cancellation,
  timeout: timeout,
  title: t.ai_agent_route_confirm_title,
  confirmLabel: t.ai_agent_route_confirm_approve,
  cancelLabel: t.ai_agent_route_confirm_decline,
  content: (BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          t.ai_agent_route_confirm_body(client: client),
          style: text.bodyLarge,
        ),
        const SizedBox(height: 12),
        for (final String name in <String>[
          if (grant.all) t.ai_agent_route_all,
          for (final AiFeature feature in grant.features)
            aiFeatureTitle(feature),
        ])
          Text(name, style: text.titleSmall),
        const SizedBox(height: 12),
        Text(t.ai_agent_route_confirm_hint, style: text.bodyMedium),
      ],
    );
  },
);
