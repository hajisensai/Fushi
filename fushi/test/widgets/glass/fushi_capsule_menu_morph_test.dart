import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_trigger_host.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

// BUG-6469：阅读器顶栏「⋯」是一枚独立的圆胶囊，菜单打开时只有图标交给了形变，
// 圆底留在菜单底下，从菜单的圆角外露出一条灰边。胶囊里只有这一枚按钮时，整枚
// 胶囊都要由菜单接管；还有别的按钮时，胶囊留在原位。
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
        // 最外层的宿主就是整枚胶囊。
        final RenderFushiMenuTriggerHost capsule = tester
            .renderObjectList<RenderFushiMenuTriggerHost>(
              find.ancestor(
                of: more,
                matching: find.byType(FushiMenuTriggerHost),
              ),
            )
            .last;

        await tester.tap(more);
        for (int i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.byType(GlassMenuItem), findsWidgets);
        if (extraItems == 0) {
          expect(capsule.morph, isNotNull, reason: '整枚胶囊由菜单接管');
          expect(
            capsule.morph!.frameFor(capsule.size),
            isNull,
            reason: '菜单开着时胶囊不画',
          );
        } else {
          expect(capsule.morph, isNull, reason: '胶囊里还有别的按钮，留在原位');
        }

        await tester.tapAt(const Offset(40, 700));
        for (int i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.byType(GlassMenuItem), findsNothing);
        expect(
          capsule.morph == null ||
              capsule.morph!.frameFor(capsule.size) != null,
          isTrue,
          reason: '收回后胶囊重新露出',
        );
        expect(tester.takeException(), isNull);
      });
    }
  }
}
