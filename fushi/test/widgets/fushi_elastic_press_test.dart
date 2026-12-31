// Fushi 按钮的按压反馈（fushi_elastic_press.dart）：整体鼓起回弹、整条胶囊共用、
// 悬停底滑动、滚动时放回，Apple / 墨水屏不动。
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_elastic_press.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    bool apple = false,
    bool eink = false,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        textTheme: Typography.material2021().black,
        glass: FushiGlassMaterial.off,
        glassDesign: apple,
        eink: eink,
      ),
      home: FushiGlassScope(
        child: Scaffold(body: Center(child: child)),
      ),
    ),
  );

  Future<void> frames(WidgetTester tester, int ms) async {
    for (int i = 0; i < ms; i += 16) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  double liftOf(WidgetTester tester, Finder of) =>
      tester.state<FushiElasticPressState>(of).debugLift;

  final Finder elastic = find.byType(FushiElasticPress);
  Widget button({VoidCallback? onPressed}) =>
      FushiFilledButton(onPressed: onPressed, child: const Text('Go'));

  testWidgets('按住鼓起；松手过冲一下再归零；快速轻点也鼓满', (WidgetTester tester) async {
    int taps = 0;
    await pump(tester, button(onPressed: () => taps++));
    final TestGesture finger = await tester.startGesture(
      tester.getCenter(find.text('Go')),
    );
    await tester.pump();
    await finger.up();
    double top = 0, bottom = 1;
    for (int i = 0; i < 70; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final double lift = liftOf(tester, elastic);
      if (lift > top) top = lift;
      if (lift < bottom) bottom = lift;
    }
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(top, greaterThanOrEqualTo(0.975));
    expect(bottom, lessThan(0), reason: '松手没有回弹');
    expect(liftOf(tester, elastic), 0);
  });

  testWidgets('按下亮起一片光，松手淡出；移出 48 以外放回', (WidgetTester tester) async {
    await pump(tester, button(onPressed: () {}));
    final FushiElasticPressState state = tester.state(elastic);
    final TestGesture finger = await tester.startGesture(
      tester.getCenter(find.text('Go')),
    );
    await frames(tester, 300);
    expect(state.debugGlow, greaterThan(0.9));
    await finger.moveBy(const Offset(0, 200));
    await frames(tester, 1500);
    expect(state.debugGlow, lessThan(0.01));
    expect(state.debugLift, closeTo(0, 0.01));
    await finger.up();
    await tester.pumpAndSettle();
  });

  testWidgets('按住不动时停帧；里面的按钮不再叠自己的按下遮罩', (WidgetTester tester) async {
    await pump(tester, button(onPressed: () {}));
    final BuildContext inside = tester.element(find.byType(FilledButton));
    final TestGesture finger = await tester.startGesture(
      tester.getCenter(find.text('Go')),
    );
    await tester.pumpAndSettle();
    expect(liftOf(tester, elastic), 1);
    expect(
      FilledButtonTheme.of(
        inside,
      ).style?.overlayColor?.resolve(<WidgetState>{WidgetState.pressed}),
      Colors.transparent,
    );
    expect(Theme.of(inside).splashFactory, NoSplash.splashFactory);
    await finger.up();
    await tester.pumpAndSettle();
    expect(liftOf(tester, elastic), 0);
  });

  test('放大幅度：每侧至多长 maxGrow，整体至多 8%', () {
    expect(FushiElasticPress.growthOf(48), 0.08);
    expect(FushiElasticPress.growthOf(300), closeTo(0.04, 1e-9));
    expect(FushiElasticPress.growthOf(120, maxGrow: 3), closeTo(0.05, 1e-9));
    expect(FushiElasticPress.growthOf(0), 0);
  });

  testWidgets('禁用、Apple、墨水屏都不鼓', (WidgetTester tester) async {
    for (final (bool apple, bool eink, bool enabled) in <(bool, bool, bool)>[
      (false, false, false),
      (true, false, true),
      (false, true, true),
    ]) {
      await pump(
        tester,
        FushiElasticPress(
          enabled: enabled,
          child: const SizedBox.square(dimension: 60, child: Text('x')),
        ),
        apple: apple,
        eink: eink,
      );
      await tester.pumpAndSettle();
      final TestGesture finger = await tester.startGesture(
        tester.getCenter(find.text('x')),
      );
      await frames(tester, 200);
      expect(liftOf(tester, elastic), 0, reason: '$apple $eink $enabled');
      await finger.up();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('外面包着 FushiPressScale 时不再缩小', (WidgetTester tester) async {
    await pump(tester, FushiPressScale(child: button(onPressed: () {})));
    final TestGesture finger = await tester.startGesture(
      tester.getCenter(find.text('Go')),
    );
    await frames(tester, 300);
    expect(
      tester
          .widget<ScaleTransition>(
            find
                .descendant(
                  of: find.byType(FushiPressScale),
                  matching: find.byType(ScaleTransition),
                )
                .first,
          )
          .scale
          .value,
      1,
    );
    expect(liftOf(tester, elastic), closeTo(1, 0.1));
    await finger.up();
    await tester.pumpAndSettle();
  });

  testWidgets('带着列表滚起来就放回', (WidgetTester tester) async {
    await pump(
      tester,
      ListView(
        children: <Widget>[
          // 滚动量之内按钮一直在屏上。
          const SizedBox(height: 300),
          button(onPressed: () {}),
          const SizedBox(height: 3000),
        ],
      ),
    );
    final TestGesture finger = await tester.startGesture(
      tester.getCenter(find.text('Go')),
    );
    await frames(tester, 200);
    for (int i = 0; i < 6; i++) {
      await finger.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await frames(tester, 1200);
    expect(liftOf(tester, elastic), closeTo(0, 0.01));
    await finger.up();
    await tester.pumpAndSettle();
  });

  testWidgets('工具胶囊整条鼓起，悬停底从一颗滑到下一颗', (WidgetTester tester) async {
    await pump(
      tester,
      FushiFloatingToolbar(
        groups: <List<FushiToolbarItem>>[
          <FushiToolbarItem>[
            FushiToolbarItem(
              icon: FushiIcons.search,
              label: 'A',
              onPressed: () {},
            ),
            FushiToolbarItem(
              icon: FushiIcons.check,
              label: 'B',
              onPressed: () {},
            ),
          ],
        ],
      ),
    );
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    Rect? mark() => tester
        .state<FushiHoverMarkGroupState>(find.byType(FushiHoverMarkGroup))
        .debugMark;
    await mouse.moveTo(tester.getCenter(find.byIcon(FushiIcons.search)));
    await frames(tester, 600);
    final Rect a = mark()!;
    await mouse.moveTo(tester.getCenter(find.byIcon(FushiIcons.check)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final Rect mid = mark()!;
    await frames(tester, 600);
    final Rect b = mark()!;
    expect(b.center.dx, greaterThan(a.center.dx + 30));
    expect(mid.center.dx, inExclusiveRange(a.center.dx, b.center.dx));

    await mouse.down(tester.getCenter(find.byIcon(FushiIcons.check)));
    await frames(tester, 300);
    final List<double> lifts = tester
        .stateList<FushiElasticPressState>(elastic)
        .map((FushiElasticPressState s) => s.debugLift)
        .toList();
    expect(lifts.first, closeTo(1, 0.1), reason: '整条胶囊没有鼓起');
    expect(lifts.skip(1), everyElement(0), reason: '里面的按钮又各鼓各的');
    await mouse.up();
    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(mark(), isNull);
  });
}
