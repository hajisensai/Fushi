import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_ui/fushi_ui.dart';

double _run(FushiSpring spring, double seconds, int steps) {
  final SpringValue v = SpringValue(0, spring)..animateTo(100);
  for (int i = 0; i < steps; i++) {
    v.advance(seconds / steps);
  }
  return v.value;
}

void main() {
  const List<FushiSpring> all = <FushiSpring>[
    FushiSprings.follow,
    FushiSprings.lead,
    FushiSprings.trail,
    FushiSprings.morph,
    FushiSprings.release,
    FushiSprings.page,
    FushiSprings.quiet,
    FushiSpring(0.3, 1.6),
  ];

  test('结果只取决于过去多久，与帧率无关', () {
    for (final FushiSpring s in all) {
      expect(_run(s, 0.1, 6), closeTo(_run(s, 0.1, 1), 1e-6), reason: '$s');
      expect(_run(s, 0.1, 24), closeTo(_run(s, 0.1, 1), 1e-6), reason: '$s');
    }
  });

  test('一步跨过几秒也不会发散，停在目标上', () {
    for (final FushiSpring s in all) {
      final SpringValue v = SpringValue(0, s)..animateTo(100);
      v.advance(8);
      expect(v.value, 100, reason: '$s');
      expect(v.isResting, isTrue, reason: '$s');
    }
  });

  test('半路换目标保留速度', () {
    final SpringValue v = SpringValue(0, FushiSprings.morph)..animateTo(100);
    v.advance(0.05);
    final double speed = v.velocity;
    expect(speed, greaterThan(0));
    v.animateTo(-50);
    expect(v.velocity, speed);
    final double before = v.value;
    v.advance(0.004);
    expect(v.value, greaterThan(before), reason: '先顺着惯性再走一点');
  });

  test('安静模式的弹簧不越过目标', () {
    final SpringValue v = SpringValue(0, FushiSprings.quiet)..animateTo(100);
    for (int i = 0; i < 200; i++) {
      v.advance(0.004);
      expect(v.value, lessThanOrEqualTo(100));
    }
  });

  testWidgets('全部停下后关掉 ticker，一帧都不再排', (WidgetTester tester) async {
    final SpringDriver driver = SpringDriver(tester);
    addTearDown(driver.dispose);
    final SpringValue v = driver.create(0, FushiSprings.morph);
    int frames = 0;
    driver.addListener(() => frames++);
    v.animateTo(10);
    expect(driver.isAnimating, isTrue);
    await tester.pumpAndSettle();
    expect(v.value, 10);
    expect(driver.isAnimating, isFalse);
    final int settled = frames;
    await tester.pump(const Duration(seconds: 1));
    expect(frames, settled);
  });

  testWidgets('停下的那一帧里又被拨动，就接着动', (WidgetTester tester) async {
    final SpringDriver driver = SpringDriver(tester);
    addTearDown(driver.dispose);
    final SpringValue first = driver.create(0, FushiSprings.lead);
    final SpringValue second = driver.create(0, FushiSprings.lead);
    driver.addListener(() {
      if (first.isResting && second.target == 0) second.animateTo(10);
    });
    first.animateTo(10);
    await tester.pumpAndSettle();
    expect(second.value, 10);
  });

  test('宽度分档的四个分界值', () {
    FushiWidthClass at(double w) => FushiWidthClass.of(w);
    expect(at(0), FushiWidthClass.compact);
    expect(at(599.9), FushiWidthClass.compact);
    expect(at(600), FushiWidthClass.medium);
    expect(at(839.9), FushiWidthClass.medium);
    expect(at(840), FushiWidthClass.expanded);
    expect(at(1200), FushiWidthClass.large);
    expect(at(1600), FushiWidthClass.extraLarge);
  });

  test('三套配色的正文与选中态对比度都够', () {
    double ratio(Color a, Color b) {
      final double x = a.computeLuminance();
      final double y = b.computeLuminance();
      return x > y ? (x + 0.05) / (y + 0.05) : (y + 0.05) / (x + 0.05);
    }

    for (final FushiPalette p in <FushiPalette>[
      FushiPalette.shallows,
      FushiPalette.deep,
      FushiPalette.trench,
    ]) {
      expect(ratio(p.ink, p.page), greaterThan(7));
      expect(ratio(p.ink, p.body), greaterThan(7));
      expect(ratio(p.inkMuted, p.page), greaterThan(4.5));
      expect(ratio(p.inkMuted, p.body), greaterThan(4.5));
      expect(ratio(p.onSelected, p.selected), greaterThan(7));
      expect(ratio(p.onAccent, p.accent), greaterThan(4.5));
    }
  });
}
