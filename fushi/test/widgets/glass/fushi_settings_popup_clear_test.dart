import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_placement.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

// 设置行尾的当前值按钮：菜单开在按钮旁边、不挡住它（用户 2026-12-29，取代 12-22 的
// 「按钮原位变成菜单」）；与按钮同侧边对齐，不越过分组卡（用户 2026-12-23）。
void main() {
  Widget host({required bool glass, required ValueChanged<int> onChanged}) =>
      MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
          textTheme: Typography.material2021().black,
          glass: FushiGlassMaterial.off,
          glassDesign: glass,
        ),
        themeAnimationDuration: Duration.zero,
        builder: (BuildContext context, Widget? child) =>
            FushiGlassScope(child: child!),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topRight,
            child: Padding(
              padding: const EdgeInsets.only(top: 200, right: 40),
              child: GlassSettingsPopUpButton(
                labels: const <String>['Off', 'Every page', 'Every 5 pages'],
                selectedIndex: 0,
                onChanged: onChanged,
              ),
            ),
          ),
        ),
      );

  for (final bool glass in <bool>[false, true]) {
    testWidgets('value menu opens beside the button (glass: $glass)', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      int? picked;
      await tester.pumpWidget(
        host(glass: glass, onChanged: (int i) => picked = i),
      );
      final Finder button = find.byType(GlassSettingsPopUpButton);
      final Rect rect = tester.getRect(button);

      await tester.tap(button);
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      final Rect first = tester.getRect(find.byType(GlassMenuItem).first);
      final Rect last = tester.getRect(find.byType(GlassMenuItem).last);
      expect(
        first.top,
        greaterThanOrEqualTo(rect.bottom + kFushiMenuGap),
        reason: '菜单不挡按钮',
      );
      expect(first.right, lessThanOrEqualTo(rect.right), reason: '不越过按钮右边');
      expect(first.right, greaterThan(rect.right - 40), reason: '贴着按钮右边');

      await tester.tapAt(last.center);
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(picked, 2);
      expect(find.byType(GlassMenuItem), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
