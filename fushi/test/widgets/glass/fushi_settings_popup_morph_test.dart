import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_trigger_host.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

// 设置行尾的当前值按钮：点开后按钮自己变形成菜单、占住原位（iOS 26 pull-down），
// 不是在按钮下面另开一张、把「关闭」显示两遍；菜单与按钮同侧边对齐，不越过
// 分组卡（用户 2026-12-23）。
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
    testWidgets('value button turns into the menu (glass: $glass)', (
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

      final RenderFushiMenuTriggerHost trigger = tester
          .renderObject<RenderFushiMenuTriggerHost>(
            find.descendant(
              of: button,
              matching: find.byType(FushiMenuTriggerHost),
            ),
          );
      expect(trigger.morph, isNotNull, reason: '按钮由菜单接管');
      expect(
        trigger.morph!.frameFor(trigger.size),
        isNull,
        reason: '菜单开着时原按钮不画',
      );

      final Rect first = tester.getRect(find.byType(GlassMenuItem).first);
      final Rect last = tester.getRect(find.byType(GlassMenuItem).last);
      expect(first.top, lessThan(rect.bottom), reason: '菜单压在按钮位置上');
      expect(first.right, lessThanOrEqualTo(rect.right), reason: '不越过按钮右边');
      expect(first.right, greaterThan(rect.right - 40), reason: '贴着按钮右边');

      await tester.tapAt(last.center);
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(picked, 2);
      expect(
        trigger.morph == null || trigger.morph!.frameFor(trigger.size) != null,
        isTrue,
        reason: '收回后按钮重新露出',
      );
      expect(find.byType(GlassMenuItem), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
