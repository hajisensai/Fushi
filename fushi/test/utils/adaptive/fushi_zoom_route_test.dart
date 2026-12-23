// 「卡片放大进详情」：起止矩形、返回时重新找卡、拖动缩回、退化。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_transitions_themes.dart';
import 'package:fushi/src/utils/adaptive/fushi_zoom_route.dart';
import 'package:fushi/src/pages/implementations/series_shelf_card.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:material_ui/material_ui.dart';

final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
const Key _pageKey = ValueKey<String>('page');
const Size _screen = Size(800, 600);

/// 首页：[order] 每项一张 100×150 的封面卡，点按打开详情，长按弹菜单再开详情。
class _Shelf extends StatelessWidget {
  const _Shelf(this.order);

  final ValueNotifier<List<String>> order;

  static Route<void> detail(BuildContext context) => adaptivePageRoute<void>(
    context: context,
    zoomFromCard: true,
    builder: (_) => Scaffold(
      key: _pageKey,
      body: ListView(
        children: <Widget>[
          for (int i = 0; i < 30; i++)
            SizedBox(height: 100, child: Text('row $i')),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ValueListenableBuilder<List<String>>(
          valueListenable: order,
          builder: (BuildContext context, List<String> ids, _) => Row(
            children: <Widget>[
              for (final String id in ids)
                SizedBox(
                  key: ValueKey<String>('cell-$id'),
                  width: 100,
                  height: 150,
                  child: shelfCoverCard(
                    key: ValueKey<String>(id),
                    onTap: () =>
                        Navigator.of(context).push<void>(detail(context)),
                    onLongPress: () => showDialog<void>(
                      context: context,
                      builder: (BuildContext menu) => Center(
                        child: TextButton(
                          onPressed: () {
                            Navigator.of(menu).pop();
                            Navigator.of(context).push<void>(detail(context));
                          },
                          child: const Text('menu detail'),
                        ),
                      ),
                    ),
                    onSecondaryTap: () {},
                    child: ColoredBox(color: Colors.red, child: Text(id)),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 200),
        TextButton(
          onPressed: () => Navigator.of(context).push<void>(detail(context)),
          child: const Text('row link'),
        ),
      ],
    ),
  );
}

Future<ValueNotifier<List<String>>> _pumpShelf(
  WidgetTester tester, {
  PageTransitionsTheme transitions = fushiMaterialPageTransitionsTheme,
  TargetPlatform platform = TargetPlatform.android,
  bool reduceMotion = false,
}) async {
  final ValueNotifier<List<String>> order = ValueNotifier<List<String>>(
    <String>['a', 'b', 'c'],
  );
  addTearDown(order.dispose);
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: _navKey,
      theme: ThemeData(platform: platform, pageTransitionsTheme: transitions),
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: ShortcutBindingScope(
          registry: FushiShortcutRegistry()..loadDefaults(platform),
          child: child!,
        ),
      ),
      home: _Shelf(order),
    ),
  );
  return order;
}

/// 书架封面网格里的一张合集卡，点按打开 [detail]。
Future<void> _pumpCollection(
  WidgetTester tester, {
  required Widget detail,
  Key? coverKey,
}) => tester.pumpWidget(
  MaterialApp(
    navigatorKey: _navKey,
    theme: ThemeData(pageTransitionsTheme: fushiMaterialPageTransitionsTheme),
    home: ShortcutBindingScope(
      registry: FushiShortcutRegistry()..loadDefaults(TargetPlatform.android),
      child: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 180,
            child: Builder(
              builder: (BuildContext context) => SeriesShelfCard(
                key: coverKey,
                name: '合集名',
                itemCount: 2,
                slotAspectRatio: 0.55,
                covers: const <Widget>[
                  ColoredBox(color: Colors.red),
                  ColoredBox(color: Colors.blue),
                ],
                onTap: () => Navigator.of(context).push<void>(
                  adaptivePageRoute<void>(
                    context: context,
                    zoomFromCard: true,
                    builder: (_) => detail,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

/// 整页此刻画在屏幕上的矩形宽与左上角（页面按宽等比缩放）。
Rect _pageRect(WidgetTester tester) => tester.getRect(find.byKey(_pageKey));

FushiZoomFrame? _frame(WidgetTester tester) =>
    tester.widget<FushiZoomTransition>(find.byType(FushiZoomTransition)).frame;

Rect _cell(WidgetTester tester, String id) => tester.getRect(
  find.byKey(ValueKey<String>('cell-$id'), skipOffstage: false),
);

void _expectNear(Rect actual, Rect expected, double within) {
  expect(actual.left, closeTo(expected.left, within));
  expect(actual.top, closeTo(expected.top, within));
  expect(actual.width, closeTo(expected.width, within));
  expect(actual.height, closeTo(expected.height, within));
}

/// 一直推进到路由动画的最后一帧之前。
Future<FushiZoomFrame> _lastFrame(WidgetTester tester) async {
  FushiZoomFrame? last;
  for (int i = 0; i < 400; i++) {
    if (find.byType(FushiZoomTransition).evaluate().isEmpty) break;
    last = _frame(tester) ?? last;
    await tester.pump(const Duration(milliseconds: 4));
  }
  return last!;
}

Future<TestGesture> _dragHeld(
  WidgetTester tester,
  Offset from,
  Offset by,
) async {
  final TestGesture gesture = await tester.startGesture(from);
  for (int i = 0; i < 10; i++) {
    await gesture.moveBy(by / 10);
    await tester.pump(const Duration(milliseconds: 40));
  }
  await tester.pump(const Duration(milliseconds: 300));
  return gesture;
}

void main() {
  for (final MapEntry<String, PageTransitionsTheme> theme
      in <String, PageTransitionsTheme>{
        'material': fushiMaterialPageTransitionsTheme,
        'apple': fushiApplePageTransitionsTheme,
      }.entries) {
    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    ]) {
      testWidgets('${theme.key} ${platform.name}：从卡片矩形放大到整页，返回缩回卡片', (
        WidgetTester tester,
      ) async {
        await _pumpShelf(tester, transitions: theme.value, platform: platform);
        final Rect card = _cell(tester, 'b');
        await tester.tap(find.text('b'));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 1));
        _expectNear(_frame(tester)!.tileRect!, card, 12);

        await tester.pumpAndSettle();
        expect(_frame(tester), isNull);
        expect(_pageRect(tester), Offset.zero & _screen);

        _navKey.currentState!.pop();
        await tester.pump();
        _expectNear((await _lastFrame(tester)).tileRect!, card, 12);
        await tester.pumpAndSettle();
        expect(find.byKey(_pageKey), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('飞行期间原卡藏起来、落定后恢复', (WidgetTester tester) async {
    await _pumpShelf(tester);
    final Finder source = find.ancestor(
      of: find.text('b', skipOffstage: false),
      matching: find.byType(FushiZoomSource, skipOffstage: false),
    );
    expect(source, paints..rect());
    await tester.tap(find.text('b'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(source, paintsNothing);
    await tester.pumpAndSettle();
    _navKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(source, paints..rect());
  });

  testWidgets('返回时列表已重排：缩回同一项的新位置', (WidgetTester tester) async {
    final ValueNotifier<List<String>> order = await _pumpShelf(tester);
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    order.value = <String>['c', 'b', 'a'];
    await tester.pump();
    _navKey.currentState!.pop();
    await tester.pump();
    final FushiZoomFrame last = await _lastFrame(tester);
    _expectNear(last.tileRect!, _cell(tester, 'a'), 12);
    expect(last.tileRect!.left, greaterThan(150));
  });

  testWidgets('返回时那张卡已经没了：原地缩小淡出，不缩进别人的卡', (WidgetTester tester) async {
    final ValueNotifier<List<String>> order = await _pumpShelf(tester);
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    order.value = <String>['b', 'c'];
    await tester.pump();
    _navKey.currentState!.pop();
    await tester.pump();
    final FushiZoomFrame last = await _lastFrame(tester);
    expect(last.rect.center.dx, closeTo(400, 1));
    expect(last.page, lessThan(0.1));
    await tester.pumpAndSettle();
    expect(find.byKey(_pageKey), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('向下拖缩回卡片', (WidgetTester tester) async {
    await _pumpShelf(tester);
    final Rect card = _cell(tester, 'b');
    await tester.tap(find.text('b'));
    await tester.pumpAndSettle();
    final TestGesture gesture = await _dragHeld(
      tester,
      const Offset(400, 200),
      const Offset(0, 200),
    );
    expect(_frame(tester)!.rect.width, lessThan(700));
    expect(_navKey.currentState!.userGestureInProgress, isTrue);
    await gesture.up();
    await tester.pump();
    _expectNear((await _lastFrame(tester)).tileRect!, card, 12);
    await tester.pumpAndSettle();
    expect(find.byKey(_pageKey), findsNothing);
    expect(_navKey.currentState!.userGestureInProgress, isFalse);
  });

  testWidgets('横向拖缩回卡片', (WidgetTester tester) async {
    await _pumpShelf(tester);
    await tester.tap(find.text('b'));
    await tester.pumpAndSettle();
    final TestGesture gesture = await _dragHeld(
      tester,
      const Offset(300, 200),
      const Offset(250, 0),
    );
    expect(_frame(tester)!.rect.width, lessThan(700));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(_pageKey), findsNothing);
    expect(_navKey.currentState!.userGestureInProgress, isFalse);
  });

  testWidgets('没拖够弹回整页', (WidgetTester tester) async {
    await _pumpShelf(tester);
    await tester.tap(find.text('b'));
    await tester.pumpAndSettle();
    final TestGesture gesture = await _dragHeld(
      tester,
      const Offset(400, 200),
      const Offset(0, 100),
    );
    expect(_frame(tester), isNotNull);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_frame(tester), isNull);
    expect(_pageRect(tester), Offset.zero & _screen);
    expect(_navKey.currentState!.userGestureInProgress, isFalse);
  });

  testWidgets('列表不在顶端时向下拖是滚动', (WidgetTester tester) async {
    await _pumpShelf(tester);
    await tester.tap(find.text('b'));
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(400, 500), const Offset(0, -400));
    await tester.pumpAndSettle();
    final TestGesture gesture = await _dragHeld(
      tester,
      const Offset(400, 200),
      const Offset(0, 250),
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(_pageKey), findsOneWidget);
    expect(_frame(tester), isNull);
  });

  testWidgets('拖着的时候程序化 pop：从当前位置缩回，计数配平', (WidgetTester tester) async {
    await _pumpShelf(tester);
    final Rect card = _cell(tester, 'b');
    await tester.tap(find.text('b'));
    await tester.pumpAndSettle();
    final TestGesture gesture = await _dragHeld(
      tester,
      const Offset(400, 200),
      const Offset(0, 100),
    );
    final Rect held = _frame(tester)!.rect;
    _navKey.currentState!.pop();
    await tester.pump();
    _expectNear(_frame(tester)!.rect, held, 12);
    expect(_navKey.currentState!.userGestureInProgress, isFalse);
    _expectNear((await _lastFrame(tester)).tileRect!, card, 12);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(_pageKey), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长按菜单里点详情：仍从那张卡放大', (WidgetTester tester) async {
    await _pumpShelf(tester);
    await tester.longPress(find.text('c'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('menu detail'));
    await tester.pumpAndSettle();
    expect(find.byType(FushiZoomTransition), findsOneWidget);
  });

  testWidgets('点过卡片但没推页，之后从别处进详情不会从旧卡放大', (WidgetTester tester) async {
    await _pumpShelf(tester);
    await tester.longPress(find.text('a'));
    await tester.pumpAndSettle();
    // 点遮罩关掉菜单，回到页面再点别的入口。
    await tester.tapAt(const Offset(700, 580));
    await tester.pumpAndSettle();
    await tester.tap(find.text('row link'));
    await tester.pumpAndSettle();
    expect(find.byKey(_pageKey), findsOneWidget);
    expect(find.byType(FushiZoomTransition), findsNothing);
  });

  testWidgets('封面网格的合集卡：从封面长出、缩回封面，书名留在原位', (WidgetTester tester) async {
    await _pumpCollection(tester, detail: const SizedBox.expand(key: _pageKey));
    final Rect cover = tester.getRect(find.byType(ShelfCoverFrame));
    await tester.tap(find.byType(SeriesShelfCard));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    _expectNear(_frame(tester)!.tileRect!, cover, 8);
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('合集名'), findsOneWidget);
    expect(find.text('合集名'), paints..paragraph());
    await tester.pumpAndSettle();
    _navKey.currentState!.pop();
    await tester.pump();
    _expectNear((await _lastFrame(tester)).tileRect!, cover, 12);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('放大进来的页不再错峰淡入，内容一开始就在', (WidgetTester tester) async {
    await _pumpCollection(
      tester,
      detail: const FushiEntranceScope(
        child: FushiStaggeredEntrance(index: 6, child: Text('row')),
      ),
    );
    await tester.tap(find.byType(SeriesShelfCard));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final Opacity fade = tester.widget<Opacity>(
      find
          .descendant(
            of: find.byType(FushiStaggeredEntrance),
            matching: find.byType(Opacity),
          )
          .first,
    );
    expect(fade.opacity, 1);
    await tester.pumpAndSettle();
  });

  testWidgets('数据没到先等着、到了再起跑；一直不到也会在上限后起跑', (WidgetTester tester) async {
    for (final bool arrives in <bool>[true, false]) {
      final ValueNotifier<bool> ready = ValueNotifier<bool>(false);
      addTearDown(ready.dispose);
      await _pumpCollection(
        tester,
        detail: ValueListenableBuilder<bool>(
          valueListenable: ready,
          builder: (_, bool value, _) => FushiZoomArrivalHold(
            ready: value,
            child: const SizedBox.expand(key: _pageKey),
          ),
        ),
      );
      final Rect cover = tester.getRect(find.byType(ShelfCoverFrame));
      await tester.tap(find.byType(SeriesShelfCard));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      _expectNear(_frame(tester)!.tileRect!, cover, 1);
      expect(_frame(tester)!.page, 0);
      if (arrives) {
        ready.value = true;
      } else {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 120));
      expect(_frame(tester)!.page, greaterThan(0));
      await tester.pumpAndSettle();
      expect(_frame(tester), isNull);
      _navKey.currentState!.pop();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('飞行途中原来那张封面被换掉：收尾与返回都不碰已销毁的对象', (WidgetTester tester) async {
    await _pumpCollection(tester, detail: const SizedBox.expand(key: _pageKey));
    await tester.tap(find.byType(SeriesShelfCard));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // 同一张卡、封面子树整个重建（材质作用域换了 key）。
    await _pumpCollection(
      tester,
      detail: const SizedBox.expand(key: _pageKey),
      coverKey: const ValueKey<String>('swapped'),
    );
    await tester.pumpAndSettle();
    _navKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('封面整本飞到页里自己的位置：全程等比、整页不裁成卡片形状，返回原路飞回', (
    WidgetTester tester,
  ) async {
    const Key landing = ValueKey<String>('landing');
    await _pumpCollection(
      tester,
      detail: const Scaffold(
        key: _pageKey,
        body: Align(
          alignment: Alignment.bottomRight,
          child: SizedBox(
            width: 220,
            height: 320,
            child: FushiZoomLanding(
              child: FushiZoomSource(
                child: ShelfCoverFrame(
                  key: landing,
                  child: ColoredBox(color: Colors.red),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final Rect cover = tester.getRect(find.byType(ShelfCoverFrame));
    final double aspect = cover.width / cover.height;
    await tester.tap(find.byType(SeriesShelfCard));
    await tester.pump();
    await tester.pump();
    FushiZoomFrame? last;
    double previous = 0;
    for (int i = 0; i < 200 && _frame(tester) != null; i++) {
      last = _frame(tester);
      expect(
        last!.tileRect!.width / last.tileRect!.height,
        closeTo(aspect, 0.01),
      );
      // 页面底始终铺满、不裁成卡片形状；旧页没盖住之前内容不出现。
      expect(last.rect, Offset.zero & _screen);
      expect(last.contentRect.width, greaterThan(800 * 0.9));
      if (last.content > 0.4) expect(last.page, 1);
      expect(last.tileRect!.left, greaterThanOrEqualTo(previous - 12));
      previous = last.tileRect!.left;
      await tester.pump(const Duration(milliseconds: 8));
    }
    final Rect home = tester.getRect(find.byKey(landing));
    expect(last!.tileRect!.left, closeTo(home.left, 6));
    expect(last.tileRect!.top, closeTo(home.top, 6));
    // 落定后页里那一本照常画着。
    expect(find.byKey(landing), paints..rect());

    _navKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(_frame(tester)!.tile, 1);
    expect(_frame(tester)!.tileRect!.left, closeTo(home.left, 30));
    _expectNear((await _lastFrame(tester)).tileRect!, cover, 12);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('减弱动态效果：不放大', (WidgetTester tester) async {
    await _pumpShelf(tester, reduceMotion: true);
    await tester.tap(find.text('b'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(FushiZoomTransition), findsNothing);
    await tester.pumpAndSettle();
    expect(_pageRect(tester), Offset.zero & _screen);
  });
}
