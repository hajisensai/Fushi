import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_intensity_slider.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:material_ui/material_ui.dart';
import 'package:visibility_detector/visibility_detector.dart';

void main() {
  // 着色器只加载一次、全程共用：在假时钟的用例里才开始加载，那个 Future 永远不会完成。
  setUpAll(ensureIntensityFieldProgram);

  setUp(
    () => VisibilityDetectorController.instance.updateInterval = Duration.zero,
  );

  Future<List<double>> pump(
    WidgetTester tester, {
    double value = 0.2,
    int? divisions,
    bool apple = false,
    bool reduceMotion = false,
    TextDirection direction = TextDirection.ltr,
    List<double>? ends,
  }) async {
    final List<double> seen = <double>[];
    double current = value;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
          textTheme: Typography.material2021().black,
          glass: FushiGlassMaterial.off,
          glassDesign: apple,
        ),
        builder: (BuildContext context, Widget? child) =>
            FushiGlassScope(child: child!),
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: Directionality(
            textDirection: direction,
            child: Center(
              child: SizedBox(
                width: 228,
                child: StatefulBuilder(
                  builder: (BuildContext context, StateSetter setState) =>
                      FushiIntensitySlider(
                        value: current,
                        divisions: divisions,
                        autofocus: true,
                        onChanged: (double v) {
                          seen.add(v);
                          setState(() => current = v);
                        },
                        onChangeEnd: ends?.add,
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));
    return seen;
  }

  FushiSolidIntensitySliderState state(WidgetTester tester) =>
      tester.state(find.byType(FushiSolidIntensitySlider));

  // 轨道：左右各让 1 + 13，滑块行程 200。
  Offset at(WidgetTester tester, double fraction) =>
      tester.getTopLeft(find.byType(FushiSolidIntensitySlider)) +
      Offset(14 + 200 * fraction, 16);

  testWidgets('点到顶：爆一圈粒子，光场一直流动；点回低处后停帧', (WidgetTester tester) async {
    final List<double> ends = <double>[];
    final List<double> seen = await pump(tester, ends: ends);
    expect(state(tester).debugState.ticking, isFalse);

    await tester.tapAt(at(tester, 1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 200));
    expect(seen, <double>[1]);
    expect(ends, <double>[1]);
    expect(state(tester).debugState.bursting, isTrue);

    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(state(tester).debugState.shown, 1);
    expect(state(tester).debugState.high, 1);
    expect(state(tester).debugState.bursting, isFalse);
    expect(state(tester).debugState.ticking, isTrue);

    await tester.tapAt(at(tester, 0.3));
    await tester.pumpAndSettle();
    expect(seen.last, moreOrLessEquals(0.3, epsilon: 1e-6));
    expect(state(tester).debugState.ticking, isFalse);
  });

  testWidgets('连续滑条拖过中点会吸住，松手只提交一次', (WidgetTester tester) async {
    final List<double> ends = <double>[];
    final List<double> seen = await pump(tester, ends: ends);
    final TestGesture gesture = await tester.startGesture(at(tester, 0.2));
    await gesture.moveTo(at(tester, 0.4));
    await gesture.moveTo(at(tester, 0.48));
    expect(seen.last, 0.5);
    await gesture.moveTo(at(tester, 0.53));
    expect(seen.last, 0.5, reason: '已吸住，要拖出更远才脱开');
    await gesture.moveTo(at(tester, 0.6));
    expect(seen.last, moreOrLessEquals(0.6, epsilon: 1e-6));
    expect(ends, isEmpty);
    await gesture.up();
    expect(ends, hasLength(1));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('分档：点按与方向键都落在档位上', (WidgetTester tester) async {
    final List<double> seen = await pump(tester, value: 0, divisions: 3);
    await tester.tapAt(at(tester, 0.4));
    expect(seen.last, moreOrLessEquals(1 / 3, epsilon: 1e-9));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(seen.last, moreOrLessEquals(2 / 3, epsilon: 1e-9));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('从右往左读时方向相反', (WidgetTester tester) async {
    final List<double> seen = await pump(tester, direction: TextDirection.rtl);
    await tester.tapAt(at(tester, 0.1));
    expect(seen.last, moreOrLessEquals(0.9, epsilon: 1e-6));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('减少动画：直接到位，不跑帧、不散粒子', (WidgetTester tester) async {
    await pump(tester, reduceMotion: true);
    await tester.tapAt(at(tester, 1));
    await tester.pump();
    expect(state(tester).debugState.shown, 1);
    expect(state(tester).debugState.bursting, isFalse);
    expect(state(tester).debugState.ticking, isFalse);
  });

  testWidgets('滚出屏幕后停帧，回来继续', (WidgetTester tester) async {
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: SingleChildScrollView(
          controller: scroll,
          child: const Column(
            children: <Widget>[
              FushiSolidIntensitySlider(value: 1, onChanged: _ignore),
              SizedBox(height: 3000),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(state(tester).debugState.ticking, isTrue);
    scroll.jumpTo(1000);
    await tester.pumpAndSettle();
    expect(state(tester).debugState.ticking, isFalse);
    scroll.jumpTo(0);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(state(tester).debugState.ticking, isTrue);
  });

  testWidgets('Apple 外观用自己的普通滑条', (WidgetTester tester) async {
    await pump(tester, apple: true);
    expect(find.byType(FushiSolidIntensitySlider), findsNothing);
    expect(find.byType(FushiSlider), findsOneWidget);
  });

  testWidgets('光场着色器能编译并画出来', (WidgetTester tester) async {
    await pump(tester, value: 0.9);
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
  });
}

void _ignore(double _) {}
