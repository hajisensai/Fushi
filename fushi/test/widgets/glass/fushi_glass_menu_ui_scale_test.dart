// 界面大小不是 100% 时，库菜单要按缩放后的画布收在窗口里：触发点是窗口坐标、
// MediaQuery 是画布坐标，混着比会让菜单伸出右边 / 下边（书架右键菜单）。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/media_item_dialog_page.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const Size window = Size(1600, 900);

  for (final double scale in <double>[0.7, 1, 1.4]) {
    for (final Offset at in const <Offset>[
      Offset(1450, 400),
      Offset(1590, 890),
      Offset(700, 800),
      Offset(10, 10),
    ]) {
      testWidgets('context menu stays inside at $scale, $at', (
        WidgetTester tester,
      ) async {
        tester.view.physicalSize = window;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        late BuildContext page;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildFushiThemeData(
              scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
              textTheme: Typography.material2021().black,
              glass: FushiGlassMaterial.off,
              glassDesign: true,
            ),
            themeAnimationDuration: Duration.zero,
            builder: (BuildContext context, Widget? child) => FushiAppUiScale(
              scale: scale,
              child: FushiGlassScope(child: child!),
            ),
            home: Builder(
              builder: (BuildContext context) {
                page = context;
                return const Scaffold(body: SizedBox.expand());
              },
            ),
          ),
        );
        showMediaItemActions<void>(
          context: page,
          anchor: at,
          builder: (_) => MediaItemDialogFrame(
            title: 'Book',
            launchLabel: 'Read',
            onLaunch: () {},
            listActions: <DialogListAction>[
              for (int i = 0; i < 5; i++)
                DialogListAction(
                  label: 'Action $i',
                  icon: Icons.label_outline,
                  group: DialogActionGroup.organize,
                  onPressed: () {},
                ),
            ],
            dangerActions: <DialogDangerAction>[
              DialogDangerAction(label: 'Delete', onPressed: () {}),
            ],
          ),
        );
        for (int i = 0; i < 15; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final Finder rows = find.byType(GlassMenuItem);
        expect(rows, findsWidgets);
        // 顶部的书名头也算菜单的一部分。
        Rect menu = tester.getRect(find.text('Book'));
        for (int i = 0; i < rows.evaluate().length; i++) {
          menu = menu.expandToInclude(tester.getRect(rows.at(i)));
        }
        expect(menu.left, greaterThanOrEqualTo(0));
        expect(menu.top, greaterThanOrEqualTo(0));
        expect(menu.right, lessThanOrEqualTo(window.width));
        expect(menu.bottom, lessThanOrEqualTo(window.height));
        // 左边或右边仍贴着指针，不是整块挪走。
        final double gap = <double>[
          (menu.left - at.dx).abs(),
          (menu.right - at.dx).abs(),
        ].reduce((double a, double b) => a < b ? a : b);
        expect(gap, lessThan(16 * scale));
      });
    }
  }
}
