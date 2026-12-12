import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiPopupMenuItem;
import 'package:fushi/src/utils/components/fushi_text_selection.dart'
    show textContextMenuAnchorsInOverlay;
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';

// 右键菜单 / 文本选区菜单锚点（反馈 LfgX1EKRTa / 1gDCLJDr8C）：调用方只交窗口坐标，
// 菜单路由在它**自己所在的** Overlay 里换算——整体界面缩放（FushiAppUiScale）、页面
// 内再嵌一层缩放（视频侧栏）时菜单都要贴着指针，而不是按某个别的 Overlay 的坐标系
// 偏出去。
void main() {
  ThemeData theme() => buildFushiThemeData(
    scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
    textTheme: Typography.material2021().black,
    glass: FushiGlassMaterial.off,
    glassDesign: false,
  );

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// 根 Navigator 在整体缩放 [rootScale] 之内，页面里再套一层 [innerScale]。
  Future<BuildContext> pumpScaled(
    WidgetTester tester, {
    required double rootScale,
    double innerScale = 1,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.reset);
    late BuildContext inner;
    await tester.pumpWidget(
      FushiAppUiScale(
        scale: rootScale,
        child: MaterialApp(
          theme: theme(),
          builder: (BuildContext context, Widget? child) =>
              FushiGlassScope(child: child!),
          home: Scaffold(
            body: FushiAppUiScale(
              scale: innerScale,
              child: Builder(
                builder: (BuildContext context) {
                  inner = context;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return inner;
  }

  for (final (double root, double inner) in <(double, double)>[
    (1, 1),
    (1.5, 1),
    (0.75, 1),
    (1.25, 0.8),
  ]) {
    testWidgets('右键菜单贴着指针（整体缩放 $root，页内缩放 $inner）', (
      WidgetTester tester,
    ) async {
      final BuildContext context = await pumpScaled(
        tester,
        rootScale: root,
        innerScale: inner,
      );
      const Offset pointer = Offset(300, 240);
      final Future<int?> picked = showFushiContextMenu<int>(
        context: context,
        globalPosition: pointer,
        items: <PopupMenuEntry<int>>[
          FushiPopupMenuItem<int>(
            key: const ValueKey<String>('first'),
            value: 1,
            icon: Icons.search,
            label: 'Search',
          ),
          FushiPopupMenuItem<int>(value: 2, icon: Icons.copy, label: 'Copy'),
        ],
      );
      await settle(tester);

      final Rect item = tester.getRect(
        find.byKey(const ValueKey<String>('first')),
      );
      // 菜单从指针右下方展开：第一项的左上角紧挨指针（菜单内边距量级），绝不是按
      // 缩放倍数偏出去的位置。
      expect(item.left - pointer.dx, inInclusiveRange(-1, 32 * root));
      expect(item.top - pointer.dy, inInclusiveRange(-1, 32 * root));

      // 首末行的悬停墨迹画在菜单自己的 Material 上，必须按圆角裁切。
      final Finder panel = find.ancestor(
        of: find.byKey(const ValueKey<String>('first')),
        matching: find.byWidgetPredicate(
          (Widget widget) =>
              widget is Material && widget.type == MaterialType.card,
        ),
      );
      final Material surface = tester.widget<Material>(panel.first);
      expect(surface.shape, isNotNull);
      expect(surface.clipBehavior, isNot(Clip.none));
      await tester.tap(find.byKey(const ValueKey<String>('first')));
      await settle(tester);
      expect(await picked, 1);
    });
  }

  testWidgets('文本选区菜单锚点换算到菜单所在 Overlay（整体缩放 1.5）', (WidgetTester tester) async {
    final BuildContext context = await pumpScaled(tester, rootScale: 1.5);
    const Offset pointer = Offset(300, 240);
    final TextSelectionToolbarAnchors local = textContextMenuAnchorsInOverlay(
      context,
      const TextSelectionToolbarAnchors(
        primaryAnchor: pointer,
        secondaryAnchor: Offset(330, 260),
      ),
    );
    final RenderBox overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    // 换算后的本地坐标映射回窗口就是原指针；缩放下它与原值不同（未换算就会偏）。
    expect(
      overlay.localToGlobal(local.primaryAnchor),
      offsetMoreOrLessEquals(pointer),
    );
    expect(
      overlay.localToGlobal(local.secondaryAnchor!),
      offsetMoreOrLessEquals(const Offset(330, 260)),
    );
    expect(local.primaryAnchor, isNot(offsetMoreOrLessEquals(pointer)));
  });
}
