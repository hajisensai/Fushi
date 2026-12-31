import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiPopupMenuItem, FushiTextField;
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

      // 首末行的悬停高亮必须被菜单面板的圆角裁住。
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey<String>('first')),
          matching: find.byWidgetPredicate(
            (Widget w) => w is ClipPath || w is ClipRRect,
          ),
        ),
        findsWidgets,
      );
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

  // 反馈 i9wAZdYMUT：SDK 把菜单挂在输入框的跟随层里、偏移量写窗口坐标，界面缩放 ≠ 1 时
  // 整块菜单错开「输入框位置 × (1 − 缩放)」，盖住正在编辑的字。这里走真实的长按路径。
  for (final (double root, double inner) in <(double, double)>[
    (1, 1),
    (0.9, 1),
    (1.3, 1),
    (0.9, 1 / 0.9),
  ]) {
    testWidgets('长按输入框：菜单在选中的字上方、不出屏（整体缩放 $root，页内缩放 $inner）', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 800);
      addTearDown(tester.view.reset);
      final TextEditingController controller = TextEditingController(
        text: 'rename',
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        FushiAppUiScale(
          scale: root,
          child: MaterialApp(
            theme: theme().copyWith(platform: TargetPlatform.android),
            builder: (BuildContext context, Widget? child) =>
                FushiGlassScope(child: child!),
            home: Scaffold(
              body: FushiAppUiScale(
                scale: inner,
                child: Align(
                  alignment: const Alignment(0, 0.3),
                  child: SizedBox(
                    width: 240,
                    child: FushiTextField(controller: controller),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      final Rect text = tester.getRect(find.byType(EditableText));
      await tester.longPressAt(text.centerLeft + const Offset(20, 0));
      await settle(tester);
      expect(controller.selection.isCollapsed, isFalse);
      final List<Rect> buttons = tester
          .widgetList(find.byType(TextSelectionToolbarTextButton))
          .map((Widget w) => tester.getRect(find.byWidget(w)))
          .toList();
      expect(buttons, isNotEmpty);
      for (final Rect b in buttons) {
        expect(b.bottom, lessThanOrEqualTo(text.top));
        expect(text.top - b.bottom, lessThan(40));
        expect(b.left, greaterThanOrEqualTo(0));
        expect(b.right, lessThanOrEqualTo(400));
      }
      // 画在哪里就点得到哪里。
      await tester.tap(find.byType(TextSelectionToolbarTextButton).first);
      await settle(tester);
      expect(find.byType(TextSelectionToolbarTextButton), findsNothing);
    });
  }
}
