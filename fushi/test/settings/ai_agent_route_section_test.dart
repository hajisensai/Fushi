import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/ai_agent_route_section.dart';
import 'package:fushi_cli/fushi_cli.dart' show AiRoute;
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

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
}
