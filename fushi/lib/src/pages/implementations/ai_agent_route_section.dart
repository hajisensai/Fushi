import 'package:fushi_cli/fushi_cli.dart' show AiRoute;
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/settings/settings_section_container.dart';
import 'package:fushi/src/settings/settings_section_footer.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';

/// 设置 › AI「外部 AI 操作时」：外部 AI 经命令行 / MCP 操作 Fushi 时，用到 AI 的部分由
/// 谁做（`docs/specs/2026-12-30-ai-agent-route-choice-design.md`）。
///
/// 与 `settings.ai.route.*` 读写同一份 [AiAgentRoutes]。首行管全部功能；下面只列单独定过
/// 的功能（外部 AI 询问时用户选了「只这个功能」留下的），各自可以改、可以回到跟随全部。
///
/// 只负责布局：折叠分组、分段行、行尾按钮都是分设计系统的公共组件，本身与设计系统无关。
class AiAgentRouteSection extends StatelessWidget {
  const AiAgentRouteSection({
    super.key,
    required this.routes,
    required this.featureTitle,
    required this.onChanged,
  });

  final AiAgentRoutes routes;
  final String Function(AiFeature feature) featureTitle;
  final ValueChanged<AiAgentRoutes> onChanged;

  static String _label(AiRoute? route) => switch (route) {
    null => t.ai_agent_route_ask,
    AiRoute.api => t.ai_agent_route_api,
    AiRoute.agent => t.ai_agent_route_agent,
  };

  String _summary() {
    final String all = _label(routes.fallback);
    final int own = routes.byFeature.length;
    return own == 0 ? all : t.ai_agent_route_summary_own(all: all, n: own);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      SettingsSectionContainer(
        key: const ValueKey<String>('ai-agent-route-list'),
        id: 'ai.agent_routes',
        title: t.ai_agent_route_section,
        summary: _summary(),
        presentation: SettingsSectionPresentation.collapsed,
        children: <Widget>[
          // 分段选择不收 null，「每次询问」用空串占位。
          AdaptiveSettingsSegmentedRow<String>(
            key: const ValueKey<String>('ai-agent-route-all'),
            title: t.ai_agent_route_all,
            subtitle: t.ai_agent_route_all_summary,
            segments: <ButtonSegment<String>>[
              for (final AiRoute? route in <AiRoute?>[null, ...AiRoute.values])
                ButtonSegment<String>(
                  value: route?.name ?? '',
                  label: Text(_label(route)),
                ),
            ],
            selected: routes.fallback?.name ?? '',
            onChanged: (String value) =>
                onChanged(routes.withFallback(AiRoute.fromWire(value))),
          ),
          for (final AiFeature feature in AiFeature.values)
            if (routes.byFeature[feature] case final AiRoute route)
              SettingsModifiedRow(
                key: ValueKey<String>('ai-agent-route-${feature.storageKey}'),
                modified: true,
                resetTooltip: t.ai_agent_route_follow_all,
                onReset: () => onChanged(routes.withFeature(feature, null)),
                child: AdaptiveSettingsSegmentedRow<AiRoute>(
                  title: featureTitle(feature),
                  subtitle: t.ai_agent_route_own,
                  segments: <ButtonSegment<AiRoute>>[
                    for (final AiRoute option in AiRoute.values)
                      ButtonSegment<AiRoute>(
                        value: option,
                        label: Text(_label(option)),
                      ),
                  ],
                  selected: route,
                  onChanged: (AiRoute value) =>
                      onChanged(routes.withFeature(feature, value)),
                ),
              ),
          if (!routes.isEmpty)
            AdaptiveSettingsRow(
              key: const ValueKey<String>('ai-agent-route-clear'),
              title: t.ai_agent_route_clear_all,
              onTap: () => onChanged(const AiAgentRoutes()),
            ),
        ],
      ),
      SettingsSectionFooter(t.ai_agent_route_section_summary),
    ],
  );
}
