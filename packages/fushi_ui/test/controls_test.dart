import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_ui/fushi_ui.dart';

const IconData _icon = IconData(0x41);

/// [WidgetsApp] 带来 Tab、回车这些应用级快捷键，以及提示泡要用的 Overlay。
Widget _host(
  Widget child, {
  bool still = false,
  TextDirection direction = TextDirection.ltr,
}) => WidgetsApp(
  color: const Color(0xFFFFFFFF),
  debugShowCheckedModeBanner: false,
  pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) =>
      PageRouteBuilder<T>(
        settings: settings,
        pageBuilder: (BuildContext context, _, _) => builder(context),
      ),
  home: Builder(
    builder: (BuildContext context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: still),
      child: Directionality(
        textDirection: direction,
        child: Center(child: child),
      ),
    ),
  ),
);

void main() {
  testWidgets('按钮：点按、回车都触发，停用时都不触发', (WidgetTester tester) async {
    int taps = 0;
    Widget button(VoidCallback? on) =>
        _host(FushiSoftButton(onPressed: on, label: '开始', autofocus: true));
    await tester.pumpWidget(button(() => taps++));
    await tester.tap(find.text('开始'));
    expect(taps, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(taps, 2);
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(FushiSoftButton)).height, 48);

    await tester.pumpWidget(button(null));
    await tester.tap(find.text('开始'));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(taps, 2);
  });

  testWidgets('按下后松手，动画停下就不再排帧', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(FushiSoftButton(onPressed: () {}, label: '开始')),
    );
    final TestGesture g = await tester.startGesture(
      tester.getCenter(find.text('开始')),
    );
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.binding.hasScheduledFrame, isTrue);
    await g.up();
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('开关：点、拖、回车', (WidgetTester tester) async {
    bool on = false;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (BuildContext context, StateSetter set) => FushiSoftSwitch(
            value: on,
            onChanged: (bool v) => set(() => on = v),
            semanticLabel: '夜间',
          ),
        ),
      ),
    );
    final Finder it = find.byType(FushiSoftSwitch);
    await tester.tap(it);
    await tester.pumpAndSettle();
    expect(on, isTrue);
    await tester.drag(it, const Offset(-40, 0));
    await tester.pumpAndSettle();
    expect(on, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(on, isTrue);
    expect(
      tester.getSemantics(it),
      isSemantics(label: '夜间', isToggled: true, hasTapAction: true),
    );
  });

  testWidgets('分段：点、按住滑到底、方向键', (WidgetTester tester) async {
    int at = 0;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (BuildContext context, StateSetter set) =>
              FushiSoftSegmented<int>(
                segments: const <FushiSoftSegment<int>>[
                  FushiSoftSegment<int>(value: 0, label: '甲'),
                  FushiSoftSegment<int>(value: 1, label: '乙乙乙'),
                  FushiSoftSegment<int>(value: 2, label: '丙'),
                ],
                selected: at,
                onChanged: (int v) => set(() => at = v),
              ),
        ),
      ),
    );
    Color ink(String label) =>
        tester.widget<Text>(find.text(label)).style!.color!;
    expect(ink('甲'), FushiPalette.shallows.onSelected);
    expect(ink('丙'), FushiPalette.shallows.ink);
    await tester.tap(find.text('乙乙乙'));
    await tester.pumpAndSettle();
    expect(at, 1);
    expect(ink('甲'), FushiPalette.shallows.ink);
    expect(ink('乙乙乙'), FushiPalette.shallows.onSelected);
    final TestGesture g = await tester.startGesture(
      tester.getCenter(find.text('乙乙乙')),
    );
    await g.moveBy(const Offset(-30, 0));
    await g.moveTo(tester.getCenter(find.text('甲')));
    await tester.pump();
    expect(at, 1, reason: '手没松就没定');
    await g.up();
    await tester.pumpAndSettle();
    expect(at, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(at, 2);
  });

  testWidgets('滑杆：拖动、分格、拉过头停在端点、方向键', (WidgetTester tester) async {
    double v = 0.5;
    int ends = 0;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (BuildContext context, StateSetter set) => SizedBox(
            width: 228,
            child: FushiSoftSlider(
              value: v,
              divisions: 4,
              onChanged: (double n) => set(() => v = n),
              onChangeEnd: (_) => ends++,
              semanticLabel: '语速',
              format: (double n) => '$n',
            ),
          ),
        ),
      ),
    );
    final Finder it = find.byType(FushiSoftSlider);
    final TestGesture g = await tester.startGesture(tester.getCenter(it));
    await g.moveBy(const Offset(30, 0));
    await g.moveBy(const Offset(30, 0));
    await tester.pump(const Duration(milliseconds: 200));
    expect(v, 0.75);
    await g.moveBy(const Offset(300, 0));
    await tester.pump(const Duration(milliseconds: 200));
    expect(v, 1);
    await g.up();
    await tester.pumpAndSettle();
    expect(ends, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(v, 0.75);
    expect(
      tester.getSemantics(it),
      isSemantics(label: '语速', value: '0.75', isSlider: true),
    );
  });

  testWidgets('拨钮：点两端走一格，拨得远数得快，松手就停', (WidgetTester tester) async {
    int v = 20;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (BuildContext context, StateSetter set) => FushiSoftDial(
            value: v,
            min: 0,
            max: 500,
            step: 5,
            onChanged: (int n) => set(() => v = n),
            semanticLabel: '每日新卡',
          ),
        ),
      ),
    );
    final Rect box = tester.getRect(find.byType(FushiSoftDial));
    await tester.tapAt(box.centerRight - const Offset(20, 0));
    await tester.pumpAndSettle();
    expect(v, 25);

    Future<int> hold(double reach) async {
      final int before = v;
      final TestGesture g = await tester.startGesture(box.center);
      await g.moveBy(const Offset(20, 0));
      await g.moveBy(Offset(reach, 0));
      for (int i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await tester.pumpAndSettle();
      return v - before;
    }

    final int near = await hold(20);
    final int far = await hold(90);
    expect(near, greaterThan(0));
    expect(far, greaterThan(near * 2));
    final int stopped = v;
    await tester.pump(const Duration(seconds: 1));
    expect(v, stopped);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('滑杆：结束时报的是新值，点一下松手才算', (WidgetTester tester) async {
    double v = 0.5;
    final List<double> ends = <double>[];
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (BuildContext context, StateSetter set) => SizedBox(
            width: 228,
            child: FushiSoftSlider(
              value: v,
              divisions: 4,
              onChanged: (double n) => set(() => v = n),
              onChangeEnd: ends.add,
              semanticLabel: '语速',
            ),
          ),
        ),
      ),
    );
    final Rect box = tester.getRect(find.byType(FushiSoftSlider));
    final TestGesture g = await tester.startGesture(
      box.centerLeft + const Offset(2, 0),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(v, 0.5, reason: '手没松就没定');
    await g.up();
    expect(v, 0);
    expect(ends, <double>[0]);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(ends, <double>[0, 0.25]);
  });

  testWidgets('在滑杆上竖着滚页面，不会改值', (WidgetTester tester) async {
    int changes = 0;
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 228,
          height: 200,
          child: ListView(
            children: <Widget>[
              FushiSoftSlider(
                value: 0.5,
                onChanged: (_) => changes++,
                semanticLabel: '语速',
              ),
              const SizedBox(height: 600),
            ],
          ),
        ),
      ),
    );
    // 先停一会儿再滚：按下已经算数，但还没松手。
    final TestGesture g = await tester.startGesture(
      tester.getTopLeft(find.byType(FushiSoftSlider)) + const Offset(30, 40),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await g.moveBy(const Offset(0, -30));
    await g.moveBy(const Offset(0, -30));
    await g.up();
    await tester.pumpAndSettle();
    expect(changes, 0);
  });

  testWidgets('宿主不接受时，选中团自己回去', (WidgetTester tester) async {
    int asked = 0;
    await tester.pumpWidget(
      _host(
        FushiSoftSegmented<int>(
          segments: const <FushiSoftSegment<int>>[
            FushiSoftSegment<int>(value: 0, label: '甲'),
            FushiSoftSegment<int>(value: 1, label: '乙'),
          ],
          selected: 0,
          onChanged: (_) => asked++,
        ),
      ),
    );
    await tester.timedDrag(
      find.text('甲'),
      const Offset(60, 0),
      const Duration(milliseconds: 200),
    );
    await tester.pumpAndSettle();
    expect(asked, 1);
    expect(
      tester.widget<Text>(find.text('甲')).style!.color,
      FushiPalette.shallows.onSelected,
    );
  });

  testWidgets('拨钮拨到一半被停用，不会一直空转', (WidgetTester tester) async {
    Widget dial(ValueChanged<int>? on) => _host(
      FushiSoftDial(
        value: 5,
        min: 0,
        max: 9,
        onChanged: on,
        semanticLabel: '每日新卡',
      ),
    );
    await tester.pumpWidget(dial((_) {}));
    final TestGesture g = await tester.startGesture(
      tester.getCenter(find.byType(FushiSoftDial)),
    );
    await g.moveBy(const Offset(30, 0));
    await g.moveBy(const Offset(30, 0));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pumpWidget(dial(null));
    await g.up();
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('右到左语言：拨钮不翻，按钮组和分段的方向键跟着翻', (WidgetTester tester) async {
    int v = 5;
    int at = 0;
    await tester.pumpWidget(
      _host(
        direction: TextDirection.rtl,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter set) => Column(
            children: <Widget>[
              FushiSoftDial(
                value: v,
                min: 0,
                max: 9,
                onChanged: (int n) => set(() => v = n),
                semanticLabel: '每日新卡',
              ),
              FushiSoftSegmented<int>(
                segments: const <FushiSoftSegment<int>>[
                  FushiSoftSegment<int>(value: 0, label: '甲'),
                  FushiSoftSegment<int>(value: 1, label: '乙'),
                ],
                selected: at,
                onChanged: (int n) => set(() => at = n),
              ),
            ],
          ),
        ),
      ),
    );
    final Rect box = tester.getRect(find.byType(FushiSoftDial));
    await tester.tapAt(box.centerRight - const Offset(20, 0));
    await tester.pumpAndSettle();
    expect(v, 6);
    expect(
      tester.getCenter(find.text('乙')).dx,
      lessThan(tester.getCenter(find.text('甲')).dx),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(at, 1);
  });

  group('导航', () {
    late int at;
    late EdgeInsets insets;
    int pageTaps = 0;
    int count = 3;
    Widget nav({
      bool still = false,
      TextDirection direction = TextDirection.ltr,
    }) {
      return _host(
        StatefulBuilder(
          builder: (BuildContext context, StateSetter set) =>
              FushiSoftNavScaffold(
                items: const <FushiNavItem>[
                  FushiNavItem(icon: _icon, label: '首页', lobes: 8),
                  FushiNavItem(icon: _icon, label: '书架', lobes: 4),
                  FushiNavItem(icon: _icon, label: '设置', lobes: 6),
                ].sublist(0, count),
                selected: at,
                onSelected: (int i) => set(() => at = i),
                builder: (BuildContext context, EdgeInsets i) {
                  insets = i;
                  return GestureDetector(
                    key: const ValueKey<String>('page'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => pageTaps++,
                    child: const SizedBox.expand(),
                  );
                },
              ),
        ),
        still: still,
        direction: direction,
      );
    }

    void size(WidgetTester tester, double width) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 600);
      addTearDown(tester.view.reset);
    }

    Offset icon(WidgetTester tester, int i) =>
        tester.getCenter(find.byType(Icon).at(i));

    setUp(() {
      at = 0;
      pageTaps = 0;
      count = 3;
    });

    testWidgets('窄了在底部，宽了在侧边，再宽才有文字', (WidgetTester tester) async {
      size(tester, 599);
      await tester.pumpWidget(nav());
      expect(insets.bottom, greaterThan(0));
      expect(insets.left, 0);
      expect(icon(tester, 0).dy, icon(tester, 2).dy);

      size(tester, 600);
      await tester.pumpWidget(nav());
      await tester.pumpAndSettle();
      expect(insets.bottom, 0);
      final double rail = insets.left;
      expect(rail, greaterThan(0));
      expect(icon(tester, 0).dx, icon(tester, 2).dx);

      size(tester, 1200);
      await tester.pumpWidget(nav());
      await tester.pumpAndSettle();
      expect(insets.left, greaterThan(rail));
      expect(icon(tester, 0).dx, lessThan(rail), reason: '图标留在原地');
    });

    testWidgets('换形态时沿墙角爬，不抄近路', (WidgetTester tester) async {
      size(tester, 599);
      await tester.pumpWidget(nav());
      final Offset start = icon(tester, 2);
      size(tester, 620);
      await tester.pumpWidget(nav());
      await tester.pumpAndSettle();
      final Offset end = icon(tester, 2);

      size(tester, 599);
      await tester.pumpWidget(nav());
      await tester.pumpAndSettle();
      size(tester, 620);
      await tester.pumpWidget(nav());
      bool corner = false;
      for (int i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 8));
        final Offset p = icon(tester, 2);
        final bool onFloor = (p.dy - start.dy).abs() < 1;
        final bool onWall = (p.dx - end.dx).abs() < 1;
        expect(onFloor || onWall, isTrue, reason: '$p 离开了墙边');
        corner |= onFloor && p.dx < start.dx - 40;
      }
      expect(corner, isTrue);
    });

    testWidgets('减弱动态效果下不回弹、很快到位', (WidgetTester tester) async {
      size(tester, 599);
      await tester.pumpWidget(nav(still: true));
      size(tester, 700);
      await tester.pumpWidget(nav(still: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('按住滑过去，松手才切；空白处不挡页面', (WidgetTester tester) async {
      size(tester, 500);
      await tester.pumpWidget(nav());
      final TestGesture g = await tester.startGesture(icon(tester, 0));
      await g.moveBy(const Offset(30, 0));
      await g.moveTo(icon(tester, 2));
      await tester.pump();
      expect(at, 0);
      await g.up();
      await tester.pumpAndSettle();
      expect(at, 2);

      await tester.tap(find.byKey(const ValueKey<String>('page')));
      expect(pageTaps, 1);
    });

    testWidgets('关掉正选中、正有焦点的最后一个模块，不崩', (WidgetTester tester) async {
      size(tester, 500);
      at = 2;
      await tester.pumpWidget(nav());
      for (int i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      }
      await tester.pumpAndSettle();
      at = 0;
      count = 2;
      await tester.pumpWidget(nav());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(Icon), findsNWidgets(2));
    });

    testWidgets('右到左语言：侧栏在右边，底栏从右往左排', (WidgetTester tester) async {
      size(tester, 500);
      await tester.pumpWidget(nav(direction: TextDirection.rtl));
      expect(icon(tester, 0).dx, greaterThan(icon(tester, 2).dx));
      size(tester, 1240);
      await tester.pumpWidget(nav(direction: TextDirection.rtl));
      await tester.pumpAndSettle();
      expect(insets.left, 0);
      expect(insets.right, greaterThan(0));
      final double x = icon(tester, 0).dx;
      expect(x, greaterThan(1240 - insets.right));
      expect(tester.getCenter(find.text('首页')).dx, lessThan(x));
    });
  });
}
