import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/utils/adaptive/adaptive_navigation.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/nav_bar_style.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:material_ui/material_ui.dart';

/// 主导航入口的待办数字角标（拍板台 xkMf63Vd5C 选 b：首页「视频」入口提醒还有排队卡片）：
/// M3E 与 Apple 两套、三种底栏样式与侧栏都画；收进「更多」时合计到「更多」上。
void main() {
  List<AdaptiveNavItem> items(int count, {int badgeAt = 1, int badge = 3}) =>
      <AdaptiveNavItem>[
        for (int i = 0; i < count; i++)
          AdaptiveNavItem(
            icon: Icons.circle_outlined,
            label: 'Tab$i',
            badgeCount: i == badgeAt ? badge : 0,
            badgeLabel: i == badgeAt ? '$badge 张排队卡片' : null,
          ),
      ];

  Future<void> pump(
    WidgetTester tester, {
    required bool glass,
    required Widget Function(BuildContext context) nav,
    bool rail = false,
  }) async {
    tester.view.physicalSize =
        (rail ? const Size(1200, 800) : const Size(390, 844)) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
            textTheme: Typography.material2021().black,
            glass: FushiGlassMaterial.off,
            glassDesign: glass,
          ),
          home: FushiGlassScope(
            child: FushiFocusRoot(
              child: Builder(
                builder: (BuildContext context) => Scaffold(
                  body: rail
                      ? Row(
                          children: <Widget>[
                            Builder(builder: nav),
                            const Expanded(child: SizedBox.expand()),
                          ],
                        )
                      : const SizedBox.expand(),
                  bottomNavigationBar: rail ? null : Builder(builder: nav),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }

  for (final bool glass in <bool>[false, true]) {
    final String design = glass ? 'Apple' : 'M3E';
    for (final AdaptiveNavBarStyle style in AdaptiveNavBarStyle.values) {
      testWidgets('$design 底栏 $style：入口上画数字', (WidgetTester tester) async {
        await pump(
          tester,
          glass: glass,
          nav: (BuildContext context) => adaptiveBottomBar(
            context: context,
            currentIndex: 0,
            onTap: (_) {},
            items: items(4),
            barStyle: style,
            showLabels: false,
          ),
        );
        expect(find.text('3'), findsWidgets);
      });
    }

    testWidgets('$design 侧栏：入口上画数字；没有排队就没有角标', (WidgetTester tester) async {
      Widget nav(BuildContext context, int badge) => adaptiveNavRail(
        context: context,
        currentIndex: 0,
        onTap: (_) {},
        items: items(4, badge: badge),
      );
      await pump(
        tester,
        glass: glass,
        rail: true,
        nav: (BuildContext context) => nav(context, 120),
      );
      expect(find.text('99+'), findsWidgets);
      await pump(
        tester,
        glass: glass,
        rail: true,
        nav: (BuildContext context) => nav(context, 0),
      );
      expect(find.text('99+'), findsNothing);
      expect(find.text('0'), findsNothing);
    });

    testWidgets('$design 平铺底栏放不下：数字合计到「更多」上', (WidgetTester tester) async {
      await pump(
        tester,
        glass: glass,
        nav: (BuildContext context) => adaptiveBottomBar(
          context: context,
          currentIndex: 0,
          onTap: (_) {},
          items: items(11, badgeAt: 9),
          barStyle: AdaptiveNavBarStyle.flat,
          showLabels: false,
        ),
      );
      expect(find.text('3'), findsWidgets);
    });
  }

  test('首页只有「视频」入口带排队卡片数', () {
    for (final HomeTab tab in HomeTab.values) {
      expect(
        homeNavItemFor(tab, queuedMines: 2).badgeCount,
        tab == HomeTab.video ? 2 : 0,
        reason: '$tab',
      );
    }
    final AdaptiveNavItem video = homeNavItemFor(HomeTab.video, queuedMines: 2);
    expect(video.semanticsName, contains(t.video_mine_queue_nav_badge(n: 2)));
    expect(homeNavItemFor(HomeTab.video).semanticsName, video.label);
  });
}
