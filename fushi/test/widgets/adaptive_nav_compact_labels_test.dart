import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/adaptive/adaptive_navigation.dart';
import 'package:fushi/src/utils/adaptive/nav_overflow/nav_mode_strip_bar.dart';

// 底栏格子的尺寸与标签。主导航底栏是相机模式条（纯图标、放不下就横拨，
// 2026-12-22 拍板为唯一形态）；等宽平铺（`fixedCells`）只用于固定几个页签的
// 副屏伴屏：格宽 < 64 时药丸按格宽收窄、标签缩小一号并配 tooltip 补全名。
void main() {
  List<AdaptiveNavItem> itemsOf(int n) => <AdaptiveNavItem>[
    for (int i = 0; i < n; i++)
      AdaptiveNavItem(icon: Icons.circle_outlined, label: 'Tab$i'),
  ];

  Future<void> pumpBar(
    WidgetTester tester, {
    required double width,
    required int count,
    int currentIndex = 0,
  }) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: FushiFocusRoot(
          child: Scaffold(
            body: const SizedBox.expand(),
            bottomNavigationBar: Builder(
              builder: (BuildContext context) => adaptiveBottomBar(
                context: context,
                currentIndex: currentIndex,
                onTap: (_) {},
                items: itemsOf(count),
                fixedCells: true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  // 展开栏与收起的小胶囊常驻同一 Stack；隐藏分支由 IgnorePointer 禁止命中，
  // 仍在树里的当前项标题 / Tooltip 不属于屏幕上的导航目的地。
  Finder activeLabel(String label) => find.text(label).hitTestable();

  /// 标签真的画出来了：Text 可命中、没有被 Visibility / Opacity 0 藏起来，且
  /// 占了正的宽高。
  bool labelVisible(WidgetTester tester, String label) {
    final Finder text = activeLabel(label);
    if (text.evaluate().length != 1) return false;
    final Iterable<Visibility> hiders = tester.widgetList<Visibility>(
      find.ancestor(of: text, matching: find.byType(Visibility)),
    );
    if (hiders.any((Visibility v) => !v.visible)) return false;
    final Iterable<Opacity> faders = tester.widgetList<Opacity>(
      find.ancestor(of: text, matching: find.byType(Opacity)),
    );
    if (faders.any((Opacity o) => o.opacity == 0)) return false;
    final Size size = tester.getSize(text);
    return size.width > 0 && size.height > 0;
  }

  double labelFontSize(WidgetTester tester, String label) {
    final RenderParagraph p = tester.renderObject<RenderParagraph>(
      activeLabel(label),
    );
    return p.text.style!.fontSize!;
  }

  group('AdaptiveNavTileMetrics', () {
    test('格宽 >= 64 保持完整形态', () {
      final AdaptiveNavTileMetrics m = AdaptiveNavTileMetrics.forCellWidth(80);
      expect(m.compact, isFalse);
      expect(m.pillWidth, AdaptiveNavTileMetrics.fullPillWidth);
    });

    test('侧栏（宽度未知）保持完整形态', () {
      final AdaptiveNavTileMetrics m = AdaptiveNavTileMetrics.forCellWidth(
        null,
      );
      expect(m.compact, isFalse);
      expect(m.pillWidth, AdaptiveNavTileMetrics.fullPillWidth);
    });

    test('格宽 45 → 紧凑形态，药丸随格宽收窄', () {
      final AdaptiveNavTileMetrics m = AdaptiveNavTileMetrics.forCellWidth(45);
      expect(m.compact, isTrue);
      expect(m.pillWidth, lessThan(45));
      expect(
        m.pillWidth,
        greaterThanOrEqualTo(AdaptiveNavTileMetrics.pillHeight),
      );
    });

    test('极窄格药丸不低于图标药丸高度', () {
      final AdaptiveNavTileMetrics m = AdaptiveNavTileMetrics.forCellWidth(20);
      expect(m.pillWidth, AdaptiveNavTileMetrics.pillHeight);
    });
  });

  // 放不下的入口不收进「更多」、也不画标签：条带横拨过去，点哪个切哪个。
  testWidgets('360dp 宽 8 个入口：相机模式条纯图标、没有「更多」，拨过去点得到末项', (
    WidgetTester tester,
  ) async {
    int tapped = -1;
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: FushiFocusRoot(
          child: Scaffold(
            body: const SizedBox.expand(),
            bottomNavigationBar: StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) =>
                  adaptiveBottomBar(
                    context: context,
                    currentIndex: tapped < 0 ? 0 : tapped,
                    onTap: (int i) => setState(() => tapped = i),
                    items: itemsOf(8),
                  ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    for (int i = 0; i < 8; i++) {
      expect(activeLabel('Tab$i'), findsNothing, reason: 'Tab$i 只画图标');
    }
    expect(find.text('More'), findsNothing);

    Finder cell(int i) => find
        .byWidgetPredicate((Widget w) => w is Tooltip && w.message == 'Tab$i')
        .hitTestable();
    expect(cell(7), findsNothing, reason: '360 宽一屏放不下 8 格，末项在胶囊外');
    // 逐帧拨（一步跨过整条会被当成拨出边界、吃掉三分之二位移）。
    await tester.timedDrag(
      find.byType(NavModeStripBar),
      const Offset(-600, 0),
      const Duration(milliseconds: 400),
    );
    await tester.pumpAndSettle();
    expect(tapped, 7, reason: '拨到头 = 切到末项');
    await tester.tap(cell(6));
    await tester.pumpAndSettle();
    expect(tapped, 6);
    expect(tester.takeException(), isNull);
  });

  testWidgets('平铺、宽屏 3 个入口：全部显示标签、无 tooltip', (WidgetTester tester) async {
    await pumpBar(tester, width: 411, count: 3);
    expect(tester.takeException(), isNull);
    for (int i = 0; i < 3; i++) {
      expect(labelVisible(tester, 'Tab$i'), isTrue);
      expect(labelFontSize(tester, 'Tab$i'), 12);
      expect(find.byTooltip('Tab$i').hitTestable(), findsNothing);
    }
  });

  // 平铺底栏的纯图标形态（副屏伴屏用的就是它）。名称不画成文字，但仍是 tooltip 与
  // 无障碍名称；每格至少 48dp 触控目标，选中胶囊照常。
  testWidgets('平铺、纯图标：不画标签文字，tooltip + 语义保留原文案，格宽 >= 48', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    // material_ui 的 Tooltip 与 flutter_test 的 find.byTooltip 认的 SDK 类型不同，
    // 按类型 + message 直接找。
    Finder tooltipNamed(String message) => find.byWidgetPredicate(
      (Widget w) => w is Tooltip && w.message == message,
    );
    int tapped = -1;
    tester.view.physicalSize = const Size(411, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: FushiFocusRoot(
          child: Scaffold(
            body: const SizedBox.expand(),
            bottomNavigationBar: Builder(
              builder: (BuildContext context) => adaptiveBottomBar(
                context: context,
                currentIndex: 1,
                onTap: (int i) => tapped = i,
                showLabels: false,
                fixedCells: true,
                items: itemsOf(6),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    for (int i = 0; i < 6; i++) {
      expect(activeLabel('Tab$i'), findsNothing, reason: 'Tab$i 不画文字');
      final Finder tip = tooltipNamed('Tab$i');
      expect(tip, findsWidgets, reason: 'Tab$i 有 tooltip');
      expect(
        find.bySemanticsLabel('Tab$i'),
        findsWidgets,
        reason: 'Tab$i 语义名称',
      );
      final Finder icon = find.descendant(
        of: tip,
        matching: find.byIcon(Icons.circle_outlined),
      );
      expect(icon, findsWidgets);
    }
    // 每个入口的可点区（包住整格的 InkWell）至少 48×48。
    for (int i = 0; i < 6; i++) {
      final Finder ink = find
          .ancestor(
            of: tooltipNamed('Tab$i').first,
            matching: find.byWidgetPredicate((Widget w) => w is InkWell),
          )
          .first;
      final Size cell = tester.getSize(ink);
      expect(cell.width, greaterThanOrEqualTo(48), reason: 'Tab$i 宽');
      expect(cell.height, greaterThanOrEqualTo(48), reason: 'Tab$i 高');
    }
    await tester.tap(tooltipNamed('Tab3').first);
    await tester.pump();
    expect(tapped, 3);
    semantics.dispose();
  });
}
