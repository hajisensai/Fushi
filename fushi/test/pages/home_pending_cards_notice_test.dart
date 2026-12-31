// 首页「有卡还没发到 Anki」提醒（反馈 f-HOLYvC4T）：有待发卡才占地方、能关掉、新存下的卡
// 再提醒、已放「待发卡片」小组件的不重复；三种外观都画得出来。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/home_pending_cards_notice.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial;
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

const ValueKey<String> _bannerKey = ValueKey<String>(
  'home-pending-cards-notice',
);
const ValueKey<String> _dismissKey = ValueKey<String>(
  'home-pending-cards-notice-dismiss',
);

enum _Look { m3e, apple, eink }

void main() {
  setUp(HomePendingCardsNotice.debugResetDismissed);

  Future<void> pump(
    WidgetTester tester, {
    required int? count,
    bool widgetPlaced = false,
    _Look look = _Look.m3e,
    VoidCallback? onOpen,
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
          textTheme: Typography.material2021().black,
          glass: FushiGlassMaterial.off,
          glassDesign: look == _Look.apple,
          eink: look == _Look.eink,
        ),
        home: FushiGlassScope(
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: HomePendingCardsNotice(
                count: count,
                widgetPlaced: widgetPlaced,
                onOpen: onOpen ?? () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  double height(WidgetTester tester) =>
      tester.getSize(find.byType(HomePendingCardsNotice)).height;

  for (final _Look look in _Look.values) {
    testWidgets('${look.name}：有待发卡时出现张数与说明，点开进列表', (WidgetTester tester) async {
      int opened = 0;
      await pump(tester, count: 3, look: look, onOpen: () => opened++);
      expect(find.byKey(_bannerKey), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(find.textContaining(t.home_pending_cards_notice), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.textContaining(t.home_pending_cards_notice));
      await tester.pumpAndSettle();
      expect(opened, 1);
    });
  }

  testWidgets('没有待发卡 / 还没读到：零高度', (WidgetTester tester) async {
    await pump(tester, count: 0);
    expect(height(tester), 0);
    await pump(tester, count: null);
    expect(height(tester), 0);
  });

  testWidgets('首页已放「待发卡片」小组件：不再提醒；拿掉后提醒', (WidgetTester tester) async {
    await pump(tester, count: 3, widgetPlaced: true);
    expect(height(tester), 0);
    await pump(tester, count: 3);
    expect(height(tester), greaterThan(0));
  });

  testWidgets('关掉这批后不再出现，又存下新的卡才再提醒；重建时先读不到也不复活', (WidgetTester tester) async {
    await pump(tester, count: 3);
    await tester.tap(find.byKey(_dismissKey));
    await tester.pumpAndSettle();
    expect(height(tester), 0);

    // 切走再回首页：首帧张数还没读到，不能把关闭记录当成「已清空」丢掉。
    await tester.pumpWidget(const SizedBox());
    await pump(tester, count: null);
    await pump(tester, count: 3);
    expect(height(tester), 0);

    await pump(tester, count: 4);
    expect(height(tester), greaterThan(0));
  });

  testWidgets('关掉后全部发完，再存下一张也会提醒', (WidgetTester tester) async {
    await pump(tester, count: 5);
    await tester.tap(find.byKey(_dismissKey));
    await tester.pumpAndSettle();
    await pump(tester, count: 0);
    expect(height(tester), 0);
    await pump(tester, count: 1);
    expect(height(tester), greaterThan(0));
  });
}
