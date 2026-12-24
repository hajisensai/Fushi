import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/pages/implementations/home_dashboard_widgets.dart';
import 'package:fushi/src/utils/adaptive/adaptive_navigation.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_apple_toast_hud.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

// Apple 强调色只给主要操作、当前选中与状态（HIG Color）：工具栏按钮、普通提示、
// 没有数据的占位一律中性。

Future<void> _pump(WidgetTester tester, Widget child) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.purple),
        textTheme: Typography.material2021().black,
        glassDesign: true,
        glass: FushiGlassMaterial.standard,
      ).copyWith(platform: TargetPlatform.windows),
      home: FushiGlassScope(
        child: FushiFocusRoot(child: Scaffold(body: child)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

FushiAppleColors _apple(WidgetTester tester, Finder at) =>
    appleColorsOf(tester.element(at));

void main() {
  testWidgets('侧栏 / 标签栏切换按钮是工具栏按钮，用单色', (WidgetTester tester) async {
    await _pump(
      tester,
      AppleSidebarTabsShell(
        items: const <AdaptiveNavItem>[
          AdaptiveNavItem(icon: Icons.home_outlined, label: 'Home'),
          AdaptiveNavItem(icon: Icons.settings_outlined, label: 'Settings'),
        ],
        currentIndex: 0,
        onTap: (_) {},
        sections: const <AppleSidebarSection>[
          AppleSidebarSection(indices: <int>[0]),
        ],
        footer: const <int>[1],
        tabBar: false,
        onToggle: () {},
        child: const SizedBox.expand(),
      ),
    );
    final Finder toggle = find.byWidgetPredicate(
      (Widget w) => w is FushiIcon && w.icon == FushiIcons.menuOpen,
    );
    expect(toggle, findsOneWidget);
    expect(
      tester.widget<FushiIcon>(toggle).color,
      _apple(tester, toggle).label,
    );
  });

  testWidgets('普通提示不染强调色；带动作时只有动作是强调色', (WidgetTester tester) async {
    await _pump(
      tester,
      const Center(
        child: FushiAppleNotice(message: 'hello', type: GlassToastType.info),
      ),
    );
    expect(
      tester.widget<GlassToast>(find.byType(GlassToast)).type,
      GlassToastType.neutral,
    );

    for (final GlassToastType type in <GlassToastType>[
      GlassToastType.info,
      GlassToastType.neutral,
    ]) {
      await _pump(
        tester,
        Center(
          child: FushiAppleNotice(
            message: 'hello',
            type: type,
            action: GlassToastAction(label: 'Open', onPressed: () {}),
          ),
        ),
      );
      final Finder notice = find.byType(FushiAppleNotice);
      final FushiAppleColors apple = _apple(tester, notice);
      final Finder icon = find.descendant(
        of: notice,
        matching: find.byType(FushiIcon),
      );
      expect(IconTheme.of(tester.element(icon)).color, apple.secondaryLabel);
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: find.byType(CupertinoButton),
                matching: find.text('Open'),
              ),
            )
            .style!
            .color,
        apple.accent,
      );
    }
  });

  testWidgets('没设目标时旗子是次要灰', (WidgetTester tester) async {
    await _pump(tester, const Center(child: HomeGoalRing(fraction: null)));
    final Finder ring = find.byType(HomeGoalRing);
    expect(
      tester
          .widget<FushiIcon>(
            find.descendant(of: ring, matching: find.byType(FushiIcon)),
          )
          .color,
      _apple(tester, ring).secondaryLabel,
    );
  });

  testWidgets('近 7 天：没记录的过去日子是中性灰，有记录的浅强调色，今天恒为强调色', (
    WidgetTester tester,
  ) async {
    await _pump(
      tester,
      const Center(
        child: SizedBox(
          width: 300,
          child: HomeWeekBars(
            values: <int>[0, 5, 0],
            labels: <String>['a', 'b', 'c'],
            semanticLabel: 'week',
          ),
        ),
      ),
    );
    final Finder bars = find.byKey(const ValueKey<String>('home-week-bars'));
    final FushiAppleColors apple = _apple(tester, bars);
    final List<Color?> colors = tester
        .widgetList<DecoratedBox>(
          find.descendant(of: bars, matching: find.byType(DecoratedBox)),
        )
        .map((DecoratedBox b) => (b.decoration as BoxDecoration).color)
        .toList();
    expect(colors, <Color?>[
      apple.fill,
      apple.accent.withValues(alpha: 0.3),
      apple.accent,
    ]);
  });
}
