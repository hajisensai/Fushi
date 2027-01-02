import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/adaptive/adaptive_navigation.dart';
import 'package:fushi/src/utils/adaptive/nav_shape.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart';

// 2026-10-05 用户反馈（录屏：Windows 左侧侧栏）：选中项的强调色药丸只包住
// 图标 + 文字，鼠标悬停 / 按下时 InkWell 的灰色状态层却是整行宽，选中项上叠出
// 「一短一长」两条胶囊。要求灰色反馈范围与选中高亮完全一致。
//
// 判据：MD3 展开 rail 每一行的药丸（选中 / 未选中都是同一个 AnimatedContainer）
// 与承载悬停 / 按压 / 焦点状态层的 InkWell 同尺寸、同圆角。
void main() {
  const List<AdaptiveNavItem> items = <AdaptiveNavItem>[
    AdaptiveNavItem(icon: Icons.home_outlined, label: '首页'),
    AdaptiveNavItem(icon: Icons.menu_book_outlined, label: '书架'),
    AdaptiveNavItem(icon: Icons.movie_outlined, label: '视频'),
    AdaptiveNavItem(icon: Icons.tune_outlined, label: '设置'),
  ];

  Future<void> pumpRail(
    WidgetTester tester, {
    ShellRailStyle railStyle = ShellRailStyle.standard,
  }) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: <ThemeExtension<dynamic>>[
            FushiShellTheme(railStyle: railStyle),
          ],
        ),
        home: FushiFocusRoot(
          child: Scaffold(
            body: Row(
              children: <Widget>[
                Builder(
                  builder: (BuildContext context) => adaptiveNavRail(
                    context: context,
                    currentIndex: 2,
                    onTap: (_) {},
                    items: items,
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
  }

  Finder inkOf(String label) => find
      .ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate((Widget w) => w is InkWell),
      )
      .first;

  // MD3 底栏 / 收起 rail：整格是点击区，但悬停 / 按压状态层（含涟漪）只画在
  // 指示器上，与选中高亮同尺寸（M3 NavigationBar 的 indicator ink）。底栏的
  // 指示器是标签上方的药丸；收起 rail 纯图标（PR #2476），指示器是图标背后
  // 52 的专属形状方槽（墨滴落点），状态层是它的内切圆。
  Finder inkAround(Finder anchor) => find
      .ancestor(
        of: anchor,
        matching: find.byWidgetPredicate((Widget w) => w is InkWell),
      )
      .first;

  /// 状态层的屏幕框：经完整的祖先变换换算，与 [WidgetTester.getRect] 同一坐标系。
  /// 不能只平移 localToGlobal(Offset.zero)：Material 浮动底栏整体按
  /// [kFushiFloatingCapsuleScale] 缩放（FushiCapsuleScale），局部尺寸 ≠ 屏幕尺寸。
  Rect stateLayerRect(WidgetTester tester, Finder anchor) {
    final Finder ink = inkAround(anchor);
    final InkWell inkWell = tester.widget<InkWell>(ink);
    final RenderBox ref = tester.renderObject<RenderBox>(ink);
    final RectCallback? callback = inkWell.getRectCallback(ref);
    final Rect local = callback == null ? Offset.zero & ref.size : callback();
    return MatrixUtils.transformRect(ref.getTransformTo(null), local);
  }

  Finder rowOf(String label) => find
      .ancestor(of: find.text(label), matching: find.byType(AnimatedContainer))
      .first;

  // 镂空脊 / 色脊：展开 rail 的选中高亮是图标背后的专属形状（[NavMorphShape]，
  // 40 方槽；镂空脊整行不填色、由缺口表达选中），悬停 / 按压状态层画在同一个
  // 形状槽的多边形上，不是整行。M3E 标准侧栏（默认）是 secondaryContainer 整行
  // 胶囊实底，状态层同样覆盖整行胶囊。
  Finder glyphOf(AdaptiveNavItem item) => find
      .ancestor(
        of: find.byIcon(item.selectedIcon ?? item.icon),
        matching: find.byWidgetPredicate(
          (Widget w) => w is SizedBox && w.width == 40 && w.height == 40,
        ),
      )
      .first;

  testWidgets('标准展开侧栏：状态层与整行选中胶囊同尺寸同外形', (WidgetTester tester) async {
    await pumpRail(tester);
    expect(tester.takeException(), isNull);

    for (final AdaptiveNavItem item in items) {
      final Rect row = tester.getRect(rowOf(item.label));
      final Rect layer = stateLayerRect(tester, find.text(item.label));
      expect(layer, row, reason: '${item.label}：状态层与整行胶囊不重合');
      final InkWell inkWell = tester.widget<InkWell>(inkOf(item.label));
      expect(
        inkWell.customBorder,
        isA<StadiumBorder>(),
        reason: '${item.label}：状态层应是整行胶囊',
      );
    }
  });

  for (final ShellRailStyle style in <ShellRailStyle>[
    ShellRailStyle.notch,
    ShellRailStyle.spine,
  ]) {
    testWidgets('${style.name} 展开侧栏：选中形状与悬停 / 按压状态层同尺寸同多边形', (
      WidgetTester tester,
    ) async {
      await pumpRail(tester, railStyle: style);
      expect(tester.takeException(), isNull);

      for (int i = 0; i < items.length; i++) {
        final AdaptiveNavItem item = items[i];
        final Rect glyph = tester.getRect(glyphOf(item));
        final Rect layer = stateLayerRect(tester, find.text(item.label));
        expect(layer, glyph, reason: '${item.label}：状态层与选中形状槽不重合');
        final InkWell inkWell = tester.widget<InkWell>(inkOf(item.label));
        expect(
          inkWell.customBorder,
          MaterialShapeBorder(shape: navShapeOf(items, i)),
          reason: '${item.label}：状态层应与选中多边形同形',
        );
      }
    });
  }

  testWidgets('悬停未选中项：灰色状态层与整行选中胶囊同尺寸', (WidgetTester tester) async {
    await pumpRail(tester);
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(inkOf('书架')));
    await tester.pumpAndSettle();

    expect(
      stateLayerRect(tester, find.text('书架')).size,
      tester.getSize(rowOf(items[2].label)),
      reason: '悬停反馈区域必须与选中高亮一样大',
    );
  });

  /// 底栏：标签所在 Column 的第一个孩子是药丸槽（pillWidth × 32）。
  Rect barPillRect(WidgetTester tester, Finder label) {
    final Finder pill = find
        .ancestor(of: label, matching: find.byType(Column))
        .first;
    final Finder slot = find
        .descendant(of: pill, matching: find.byType(SizedBox))
        .first;
    return tester.getRect(slot);
  }

  /// 收起 rail：图标外层带指示器 GlobalKey 的方槽（墨滴落点 / 专属形状）。
  Rect railSlotRect(WidgetTester tester, Finder icon) => tester.getRect(
    find
        .ancestor(
          of: icon,
          matching: find.byWidgetPredicate(
            (Widget w) => w is SizedBox && w.key is GlobalKey,
          ),
        )
        .first,
  );

  Future<void> expectIndicatorInk(
    WidgetTester tester, {
    required Finder Function(AdaptiveNavItem item) anchorOf,
    required Rect Function(WidgetTester tester, Finder anchor) indicatorOf,
  }) async {
    final Rect selected = indicatorOf(tester, anchorOf(items[2]));
    for (int i = 0; i < items.length; i++) {
      final AdaptiveNavItem item = items[i];
      final Finder anchor = anchorOf(item);
      final Rect layer = stateLayerRect(tester, anchor);
      // 两边都是经缩放变换换算出的屏幕坐标，浮点末位可能不同，按 1e-6 比。
      expect(
        layer.size.width,
        closeTo(selected.width, 1e-6),
        reason: '${item.label}：状态层与选中指示器宽度不一致',
      );
      expect(
        layer.size.height,
        closeTo(selected.height, 1e-6),
        reason: '${item.label}：状态层与选中指示器高度不一致',
      );
      expect(
        layer,
        rectMoreOrLessEquals(indicatorOf(tester, anchor), epsilon: 1e-6),
        reason: '${item.label}：状态层没有落在自己的指示器上',
      );
      final InkWell inkWell = tester.widget<InkWell>(inkAround(anchor));
      expect(
        inkWell.customBorder,
        MaterialShapeBorder(shape: navShapeOf(items, i)),
        reason: '${item.label}：状态层外形与选中多边形不一致',
      );
    }
  }

  testWidgets('MD3 底栏：状态层裁到指示器药丸', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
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
                currentIndex: 2,
                onTap: (_) {},
                items: items,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await expectIndicatorInk(
      tester,
      anchorOf: (AdaptiveNavItem item) => find.text(item.label),
      indicatorOf: barPillRect,
    );
  });

  testWidgets('MD3 收起 rail：状态层裁到指示器形状槽', (WidgetTester tester) async {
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
                    currentIndex: 2,
                    onTap: (_) {},
                    items: items,
                    extended: false,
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
    expect(find.text('视频'), findsNothing, reason: '收起 rail 纯图标');
    await expectIndicatorInk(
      tester,
      anchorOf: (AdaptiveNavItem item) => find.byIcon(item.icon),
      indicatorOf: railSlotRect,
    );
  });
}
