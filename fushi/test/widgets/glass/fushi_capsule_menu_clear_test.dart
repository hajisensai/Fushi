import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_placement.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

// BUG-6469：阅读器顶栏「⋯」是一枚独立的圆胶囊，菜单盖在它上面时圆底从菜单的圆角外
// 露出一条灰边。菜单不再压着按钮（用户 2026-12-29）：整枚胶囊都要让开，不只是里面
// 那个图标。
void main() {
  Widget host({required bool apple, required int extraItems}) => MaterialApp(
    theme: buildFushiThemeData(
      scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
      textTheme: Typography.material2021().black,
      glass: apple ? FushiGlassMaterial.minimal : FushiGlassMaterial.off,
      glassDesign: apple,
    ),
    themeAnimationDuration: Duration.zero,
    builder: (BuildContext context, Widget? child) =>
        FushiGlassScope(child: child!),
    home: Scaffold(
      body: Align(
        alignment: Alignment.topRight,
        child: Padding(
          padding: const EdgeInsets.only(top: 60, right: 8),
          child: FushiFloatingToolbar(
            groups: <List<FushiToolbarItem>>[
              <FushiToolbarItem>[
                for (int i = 0; i < extraItems; i++)
                  FushiToolbarItem(
                    icon: FushiIcons.search,
                    label: 'extra $i',
                    onPressed: () {},
                  ),
              ],
            ],
            overflow: <FushiToolbarItem>[
              FushiToolbarItem(
                icon: FushiIcons.star,
                label: 'in menu',
                onPressed: () {},
              ),
            ],
          ),
        ),
      ),
    ),
  );

  for (final bool apple in <bool>[true, false]) {
    for (final int extraItems in <int>[0, 2]) {
      final String skin = apple ? 'Apple' : 'Fushi';
      testWidgets('$skin：「⋯」胶囊里另有 $extraItems 枚按钮时打开菜单', (
        WidgetTester tester,
      ) async {
        tester.view.physicalSize = const Size(402, 874);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(host(apple: apple, extraItems: extraItems));
        final Finder more = find.byKey(kFushiToolbarOverflowKey);
        final Rect capsule = tester.getRect(find.byType(FushiFloatingPill));

        await tester.tap(more);
        for (int i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.byType(GlassMenuItem), findsWidgets);
        expect(
          tester.getRect(find.byType(GlassMenuItem).first).top,
          greaterThanOrEqualTo(capsule.bottom + kFushiMenuGap),
          reason: '菜单在整枚胶囊之外',
        );

        await tester.tapAt(const Offset(40, 700));
        for (int i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.byType(GlassMenuItem), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
