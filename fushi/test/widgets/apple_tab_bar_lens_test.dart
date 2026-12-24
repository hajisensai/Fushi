import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/adaptive_navigation.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial;
import 'package:fushi/src/utils/adaptive/nav_shape.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiTooltip;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show AnimatedGlassIndicator, GlassSegmentedControl;

// 2026-11-24 用户：Cupertino 宽窗顶部主导航「看看用什么样式可以有液态玻璃
// 一样，跟分段选择器一样」。顶部标签栏落定后就是库的可滚动分段选择器
// [GlassSegmentedControl]：静止实色底，换项滑动 / 按住 / 拖动时浮起玻璃透镜，
// 都是库的；M3E 主导航仍是 navShapeOf 多边形。
const List<AdaptiveNavItem> _items = <AdaptiveNavItem>[
  AdaptiveNavItem(icon: Icons.home_outlined, label: 'Home'),
  AdaptiveNavItem(icon: Icons.book_outlined, label: 'Books'),
  AdaptiveNavItem(icon: Icons.movie_outlined, label: 'Videos'),
  AdaptiveNavItem(icon: Icons.settings_outlined, label: 'Settings'),
];

Future<ValueNotifier<int>> _pumpTabBar(
  WidgetTester tester, {
  required GlobalKey rootKey,
  FushiGlassMaterial material = FushiGlassMaterial.standard,
}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final ValueNotifier<int> index = ValueNotifier<int>(0);
  addTearDown(index.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        textTheme: Typography.material2021().black,
        glassDesign: true,
        glass: material,
      ).copyWith(platform: TargetPlatform.windows),
      home: FushiGlassScope(
        child: FushiFocusRoot(
          child: ValueListenableBuilder<int>(
            key: rootKey,
            valueListenable: index,
            builder: (BuildContext context, int current, _) =>
                AppleSidebarTabsShell(
                  items: _items,
                  currentIndex: current,
                  onTap: (int i) => index.value = i,
                  sections: const <AppleSidebarSection>[
                    AppleSidebarSection(indices: <int>[0, 1, 2]),
                  ],
                  footer: const <int>[3],
                  tabBar: true,
                  onToggle: () {},
                  child: const SizedBox.expand(),
                ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return index;
}

GlassSegmentedControl _strip(WidgetTester tester) =>
    tester.widget<GlassSegmentedControl>(find.byType(GlassSegmentedControl));

/// 选中胶囊（库的 [AnimatedGlassIndicator]）落在 [label] 那一格上。
void _expectLensOver(WidgetTester tester, String label, int index) {
  final GlassSegmentedControl strip = _strip(tester);
  expect(strip.selectedIndex, index);
  expect(strip.indicatorColor, isNot(Colors.transparent));
  final AnimatedGlassIndicator lens = tester.widget<AnimatedGlassIndicator>(
    find.byType(AnimatedGlassIndicator).first,
  );
  final double left =
      tester.getTopLeft(find.byType(GlassSegmentedControl)).dx +
      lens.exactOffset!;
  final Rect text = tester.getRect(find.text(label));
  expect(left, lessThanOrEqualTo(text.left));
  expect(left + lens.exactWidth!, greaterThanOrEqualTo(text.right));
}

double _lensThickness(WidgetTester tester) => tester
    .widgetList<AnimatedGlassIndicator>(find.byType(AnimatedGlassIndicator))
    .map((AnimatedGlassIndicator i) => i.thickness)
    .reduce((double a, double b) => a > b ? a : b);

void main() {
  group('Apple 宽窗顶部标签栏选中 lens', () {
    testWidgets('选中块是液态玻璃 lens：静止实色底，换项时透镜浮起滑到新项', (WidgetTester tester) async {
      final GlobalKey rootKey = GlobalKey();
      final ValueNotifier<int> index = await _pumpTabBar(
        tester,
        rootKey: rootKey,
      );
      expect(find.byType(GlassSegmentedControl), findsOneWidget);
      _expectLensOver(tester, 'Home', 0);
      // 静止：透镜没有浮起，只有实色底。
      expect(_lensThickness(tester), closeTo(0, 0.01));

      index.value = 2;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      // 滑动途中浮起玻璃透镜。
      expect(_lensThickness(tester), greaterThan(0.05));

      await tester.pumpAndSettle();
      expect(_lensThickness(tester), closeTo(0, 0.01));
      _expectLensOver(tester, 'Videos', 2);
    });

    testWidgets('焦点 + Enter 切换目的地，lens 跟到新项', (WidgetTester tester) async {
      final GlobalKey rootKey = GlobalKey();
      final ValueNotifier<int> index = await _pumpTabBar(
        tester,
        rootKey: rootKey,
      );
      final FushiFocusController controller = FushiFocusRoot.controllerOf(
        rootKey.currentContext!,
      );
      expect(controller.requestById(const FushiFocusId('nav-rail-1')), isTrue);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(index.value, 1);
      _expectLensOver(tester, 'Books', 1);
      // 读屏语义与 tooltip 仍在目的地上（lens 层不吃语义）。
      final SemanticsHandle semantics = tester.ensureSemantics();
      expect(find.bySemanticsLabel('Books'), findsOneWidget);
      // Apple 档 FushiTooltip 的内层 Tooltip 只带玻璃气泡 WidgetSpan（message 为空），
      // find.byTooltip 认不出，按 FushiTooltip.message 找。
      expect(
        find.byWidgetPredicate(
          (Widget w) => w is FushiTooltip && w.message == 'Books',
        ),
        findsOneWidget,
      );
      semantics.dispose();
    });

    testWidgets('实色档换项后选中胶囊照样滑到新项', (WidgetTester tester) async {
      final GlobalKey rootKey = GlobalKey();
      final ValueNotifier<int> index = await _pumpTabBar(
        tester,
        rootKey: rootKey,
        material: FushiGlassMaterial.off,
      );
      index.value = 2;
      await tester.pumpAndSettle();
      _expectLensOver(tester, 'Videos', 2);
    });
  });

  testWidgets('M3E 主导航仍是 navShapeOf 多边形高亮，不出 Apple lens', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: FushiFocusRoot(
          child: Scaffold(
            body: Row(
              children: <Widget>[
                Builder(
                  builder: (BuildContext context) => adaptiveNavRail(
                    context: context,
                    currentIndex: 1,
                    onTap: (_) {},
                    items: _items,
                  ),
                ),
                const Expanded(child: SizedBox.expand()),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(GlassSegmentedControl), findsNothing);
    expect(find.byType(AnimatedGlassIndicator), findsNothing);
    expect(
      tester
          .widgetList<NavMorphShape>(find.byType(NavMorphShape))
          .where((NavMorphShape w) => w.visible),
      hasLength(1),
    );
  });
}
