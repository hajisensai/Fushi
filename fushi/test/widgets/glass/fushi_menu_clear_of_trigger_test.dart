import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_placement.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

// 用户 2026-12-29：音量滑条盖住播放键、「⋯」菜单盖住按钮，「全局都不应该挡住的」。
// 弹层在任何位置、动画的任何一帧都不许与触发它的按钮重叠。
void main() {
  group('fushiMenuPlacement', () {
    Rect panelOf(GlassAnchorPlacement p, Size size, Rect bounds) {
      final double height = size.height.clamp(0, p.maxHeight);
      final double x =
          p.edge.left + (p.alignment.x + 1) / 2 * (p.edge.width - size.width);
      return Rect.fromLTWH(
        x.clamp(bounds.left, bounds.right - size.width),
        p.alignment.y > 0 ? p.edge.top - height : p.edge.top,
        size.width,
        height,
      );
    }

    test('任意按钮位置 / 面板大小 / 窗口都不重叠、不出界', () {
      for (final Size window in const <Size>[
        Size(1840, 990),
        Size(390, 844),
        Size(844, 390),
      ]) {
        final Rect bounds = (Offset.zero & window).deflate(8);
        for (final Size size in const <Size>[
          Size(236, 640),
          Size(236, 300),
          Size(240, 48),
          Size(280, 900),
        ]) {
          for (double x = 8; x <= window.width - 56; x += 37) {
            for (double y = 8; y <= window.height - 56; y += 37) {
              final Rect trigger = Rect.fromLTWH(x, y, 48, 48);
              final Rect panel = panelOf(
                fushiMenuPlacement(
                  trigger: trigger,
                  size: size,
                  bounds: bounds,
                ),
                size,
                bounds,
              );
              final String at = '$window $size $trigger $panel';
              expect(panel.overlaps(trigger), isFalse, reason: at);
              expect(panel.left, greaterThanOrEqualTo(bounds.left), reason: at);
              expect(panel.right, lessThanOrEqualTo(bounds.right), reason: at);
              expect(panel.top, greaterThanOrEqualTo(bounds.top), reason: at);
              expect(
                panel.bottom,
                lessThanOrEqualTo(bounds.bottom + 0.01),
                reason: at,
              );
            }
          }
        }
      }
    });

    test('工具条里的按钮：整条让开', () {
      final GlassAnchorPlacement p = fushiMenuPlacement(
        trigger: const Rect.fromLTWH(700, 820, 48, 48),
        size: const Size(240, 56),
        bounds: const Rect.fromLTWH(8, 8, 1184, 884),
        region: const Rect.fromLTWH(300, 806, 600, 76),
      );
      expect(p.edge.top, 806 - kFushiMenuGap);
      expect(p.alignment.y, 1);
    });
  });

  Widget app({
    required bool apple,
    required Alignment at,
    required Widget child,
  }) => MaterialApp(
    theme: buildFushiThemeData(
      scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
      textTheme: Typography.material2021().black,
      glass: apple ? FushiGlassMaterial.minimal : FushiGlassMaterial.off,
      glassDesign: apple,
    ),
    themeAnimationDuration: Duration.zero,
    builder: (BuildContext context, Widget? c) => FushiGlassScope(child: c!),
    home: Scaffold(
      body: Align(alignment: at, child: child),
    ),
  );

  const Key button = ValueKey<String>('button');
  Widget face(VoidCallback onTap) => GestureDetector(
    key: button,
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: const SizedBox.square(dimension: 48),
  );

  /// 库画的那块面板（菜单 / 弹层共用的伸缩容器）此刻的矩形。
  Iterable<Rect> panels(WidgetTester tester) => <Rect>[
    for (final Element e
        in find
            .byWidgetPredicate(
              (Widget w) => w.runtimeType.toString() == 'LiquidStretch',
            )
            .evaluate())
      if (e.findAncestorWidgetOfExactType<OverlayPortal>() != null)
        tester.getRect(find.byWidget(e.widget)),
  ];

  for (final bool apple in <bool>[false, true]) {
    for (final Alignment at in const <Alignment>[
      Alignment.topRight,
      Alignment.center,
      Alignment.bottomLeft,
      Alignment.bottomRight,
    ]) {
      final Map<String, Widget Function()> openers =
          <String, Widget Function()>{
            'showFushiMenu': () => Builder(
              builder: (BuildContext context) => face(
                () => showFushiMenu<int>(
                  context: context,
                  positionBuilder: fushiMenuAnchorPosition(context),
                  items: <PopupMenuEntry<int>>[
                    for (int i = 0; i < 6; i++)
                      PopupMenuItem<int>(value: i, child: Text('item $i')),
                  ],
                ),
              ),
            ),
            'FushiMenuAnchor 菜单': () => FushiMenuAnchor(
              menuChildren: <Widget>[
                for (int i = 0; i < 6; i++)
                  MenuItemButton(onPressed: () {}, child: Text('item $i')),
              ],
              builder: (_, MenuController menu, _) => face(menu.open),
            ),
            'FushiMenuAnchor 自由内容': () => FushiMenuAnchor(
              menuChildren: const <Widget>[
                SizedBox(width: 240, height: 56, child: Text('item 0')),
              ],
              builder: (_, MenuController menu, _) => face(menu.open),
            ),
          };
      openers.forEach((String name, Widget Function() build) {
        testWidgets('$name（apple: $apple, $at）开合每一帧都不挡按钮', (
          WidgetTester tester,
        ) async {
          tester.view.physicalSize = const Size(1000, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(app(apple: apple, at: at, child: build()));
          final Rect trigger = tester.getRect(find.byKey(button));
          int seen = 0;
          void check() {
            for (final Rect panel in panels(tester)) {
              seen++;
              expect(
                panel.deflate(0.01).overlaps(trigger),
                isFalse,
                reason: '$panel 压住 $trigger',
              );
            }
          }

          await tester.tap(find.byKey(button));
          for (int i = 0; i < 60; i++) {
            await tester.pump(const Duration(milliseconds: 16));
            check();
          }
          expect(seen, greaterThan(20), reason: '真的量到了面板');
          expect(find.text('item 0'), findsWidgets);

          await tester.tapAt(const Offset(500, 60));
          for (int i = 0; i < 60; i++) {
            await tester.pump(const Duration(milliseconds: 16));
            check();
          }
          expect(find.text('item 0'), findsNothing);
          expect(tester.takeException(), isNull);
        });
      });
    }
  }

  for (final bool apple in <bool>[false, true]) {
    testWidgets('下拉（apple: $apple）：父级高度宽松时按钮不撑满，菜单在它外面', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        app(
          apple: apple,
          at: Alignment.center,
          child: FushiDropdownButton<int>(
            value: 1,
            onChanged: (_) {},
            items: const <DropdownMenuItem<int>>[
              DropdownMenuItem<int>(value: 1, child: Text('first')),
              DropdownMenuItem<int>(value: 2, child: Text('second')),
            ],
          ),
        ),
      );
      final Rect field = tester.getRect(find.byType(FushiDropdownButton<int>));
      expect(field.height, lessThan(80));
      await tester.tap(find.text('first'));
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('second'), findsOneWidget);
      expect(panels(tester), isNotEmpty);
      for (final Rect panel in panels(tester)) {
        expect(panel.deflate(0.01).overlaps(field), isFalse);
      }
    });
  }
}
