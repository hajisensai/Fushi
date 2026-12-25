import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_header_more_button.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

/// 两处公共渲染点（页头「⋯」= `FushiIconButton(opensMenu: true)`、设置行的选项
/// 菜单 = 外包 `FushiMenuPressHold`）真的按住就开，而不是只在源码里有标记。
/// 按住组件自身的手感（滑选、滚动、三种外观）在 glass/fushi_menu_press_hold_test.dart。
///
/// 菜单是路由，push 会取消按着的指针，测试 binding 因此和真 App 一样混入
/// [FushiHeldFingerBinding]。
class _Binding extends AutomatedTestWidgetsFlutterBinding
    with FushiHeldFingerBinding {}

void main() {
  _Binding();

  setUp(() {
    FushiHeldFinger.instance.reset();
    LocaleSettings.setLocale(AppLocale.en);
  });

  Future<void> pumpHost(
    WidgetTester tester,
    Widget child, {
    required bool glass,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        textTheme: Typography.material2021().black,
        glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
        glassDesign: glass,
      ).copyWith(platform: TargetPlatform.iOS),
      builder: (BuildContext context, Widget? child) =>
          FushiGlassScope(child: child!),
      home: Scaffold(
        body: Align(alignment: Alignment.topCenter, child: child),
      ),
    ),
  );

  /// 按住 400ms（手指不抬），菜单就该开了；再等过名称提示的 500ms 与开场动画。
  Future<TestGesture> hold(WidgetTester tester, Finder target) async {
    final TestGesture finger = await tester.startGesture(
      tester.getCenter(target),
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(const Duration(milliseconds: 400));
    return finger;
  }

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  for (final bool glass in <bool>[false, true]) {
    final String skin = glass ? 'Apple' : 'Fushi';

    testWidgets('$skin：页头「⋯」按住即开，不弹名称提示', (WidgetTester tester) async {
      await pumpHost(
        tester,
        FushiHeaderMoreButton(
          buttonKey: const ValueKey<String>('more'),
          entries: <FushiHeaderMoreEntry>[
            FushiHeaderMoreEntry(
              key: const ValueKey<String>('entry'),
              icon: FushiIcons.sort,
              label: 'Sort entries',
              onSelected: () {},
            ),
          ],
        ),
        glass: glass,
      );
      final TestGesture finger = await hold(
        tester,
        find.byKey(const ValueKey<String>('more')),
      );
      await settle(tester);
      expect(find.text('Sort entries'), findsOneWidget, reason: '手指还按着就展开');
      expect(find.text(t.common_more_actions), findsNothing);
      await finger.up();
      await settle(tester);
      expect(find.text('Sort entries'), findsOneWidget, reason: '原地松开菜单留着');
    });

    testWidgets('$skin：设置行的选项菜单按住即开，滑到某项松开即选', (WidgetTester tester) async {
      final List<int> picked = <int>[];
      await pumpHost(
        tester,
        SettingsChoiceMenuRow(
          title: 'Theme',
          labels: const <String>['Alpha', 'Beta', 'Gamma'],
          selectedIndex: 0,
          onChanged: picked.add,
        ),
        glass: glass,
      );
      expect(find.text('Gamma'), findsNothing);
      final TestGesture finger = await hold(tester, find.text('Theme'));
      await settle(tester);
      expect(find.text('Gamma'), findsOneWidget);

      final Offset from = tester.getCenter(find.text('Theme').first);
      final Offset to = tester.getCenter(find.text('Gamma'));
      for (int i = 1; i <= 6; i++) {
        await finger.moveTo(Offset.lerp(from, to, i / 6)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await finger.up();
      await settle(tester);
      expect(picked, <int>[2]);
    });
  }

  testWidgets('禁用的设置行按住不开', (WidgetTester tester) async {
    await pumpHost(
      tester,
      SettingsChoiceMenuRow(
        title: 'Theme',
        labels: const <String>['Alpha', 'Beta'],
        selectedIndex: 0,
        enabled: false,
        onChanged: (_) {},
      ),
      glass: false,
    );
    final TestGesture finger = await hold(tester, find.text('Theme'));
    await settle(tester);
    expect(find.text('Beta'), findsNothing);
    await finger.up();
    await settle(tester);
  });

  testWidgets('不弹菜单的图标按钮长按仍显示名称提示', (WidgetTester tester) async {
    int taps = 0;
    await pumpHost(
      tester,
      FushiIconButton(
        key: const ValueKey<String>('plain'),
        icon: FushiIcons.sort,
        tooltip: 'plain-tip',
        onTap: () => taps++,
      ),
      glass: false,
    );
    final TestGesture finger = await hold(
      tester,
      find.byKey(const ValueKey<String>('plain')),
    );
    await settle(tester);
    expect(find.text('plain-tip'), findsOneWidget);
    expect(taps, 0);
    await finger.up();
    await settle(tester);
  });
}
