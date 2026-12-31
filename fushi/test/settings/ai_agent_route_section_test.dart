import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/ai_agent_route_section.dart';
import 'package:fushi/src/settings/settings_expansion_state.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/settings_shared.dart'
    show GlassSettingsPopUpButton, SettingsChoiceMenuRow;
import 'package:fushi_cli/fushi_cli.dart' show AiRoute;
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // 展开状态整个进程共用：每个用例都从折叠开始。
    await SettingsExpansionState.instance.setExpanded('ai.agent_routes', false);
  });

  testWidgets('默认折叠、摘要写现状；展开后能改全部、能恢复单项、能全清', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    AiAgentRoutes routes = const AiAgentRoutes(
      byFeature: <AiFeature, AiRoute>{AiFeature.mangaAudio: AiRoute.api},
    );
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) =>
                    AiAgentRouteSection(
                      routes: routes,
                      featureTitle: (AiFeature f) => 'F-${f.name}',
                      onChanged: (AiAgentRoutes next) =>
                          setState(() => routes = next),
                    ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(t.ai_agent_route_section), findsOneWidget);
    expect(find.textContaining('1 项单独决定'), findsOneWidget);
    expect(find.text('F-mangaAudio').hitTestable(), findsNothing);

    await tester.tap(find.text(t.ai_agent_route_section));
    await tester.pumpAndSettle();
    expect(find.text('F-mangaAudio'), findsOneWidget);
    expect(find.text('F-mangaOcr'), findsNothing, reason: '没单独定过的不列');

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey<String>('ai-agent-route-all')),
        matching: find.text(t.ai_agent_route_agent),
      ),
    );
    await tester.pumpAndSettle();
    expect(routes.fallback, AiRoute.agent);

    await tester.tap(find.byTooltip(t.ai_agent_route_follow_all));
    await tester.pumpAndSettle();
    expect(routes.byFeature, isEmpty);

    await tester.tap(find.text(t.ai_agent_route_clear_all));
    await tester.pumpAndSettle();
    expect(routes.isEmpty, isTrue);
  });

  for (final (String name, bool apple, bool eink) in <(String, bool, bool)>[
    ('Fushi', false, false),
    ('Apple', true, false),
    ('墨水屏', false, true),
  ]) {
    testWidgets('$name 外观、手机宽度的窄窗：展开后不溢出，三个选项都点得到', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(360, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      AiAgentRoutes routes = const AiAgentRoutes(
        fallback: AiRoute.api,
        byFeature: <AiFeature, AiRoute>{AiFeature.mangaAudio: AiRoute.api},
      );
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            theme: buildFushiThemeData(
              scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
              textTheme: Typography.material2021().black,
              eink: eink,
              glassDesign: apple,
            ),
            builder: (BuildContext context, Widget? child) =>
                FushiGlassScope(child: child!),
            home: Scaffold(
              body: SingleChildScrollView(
                child: StatefulBuilder(
                  builder: (BuildContext context, StateSetter setState) =>
                      AiAgentRouteSection(
                        routes: routes,
                        featureTitle: (AiFeature f) => 'F-${f.name}',
                        onChanged: (AiAgentRoutes next) =>
                            setState(() => routes = next),
                      ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.ai_agent_route_section));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      for (final (String label, AiRoute? route) in <(String, AiRoute?)>[
        (t.ai_agent_route_agent, AiRoute.agent),
        (t.ai_agent_route_ask, null),
        (t.ai_agent_route_api, AiRoute.api),
      ]) {
        final Finder row = find.byKey(
          const ValueKey<String>('ai-agent-route-all'),
        );
        // 放不下三段时整行变成「点开再选」的菜单行。
        final Finder menu = find.descendant(
          of: row,
          matching: find.byWidgetPredicate(
            (Widget w) =>
                w is SettingsChoiceMenuRow || w is GlassSettingsPopUpButton,
          ),
        );
        if (menu.evaluate().isEmpty) {
          await tester.tap(
            find.descendant(of: row, matching: find.text(label)).last,
          );
        } else {
          await tester.tap(menu);
          await tester.pumpAndSettle();
          await tester.tap(find.text(label).last);
        }
        await tester.pumpAndSettle();
        expect(routes.fallback, route, reason: label);
      }
      expect(tester.takeException(), isNull);
    });
  }
}
