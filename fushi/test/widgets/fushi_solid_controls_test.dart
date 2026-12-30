import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoCheckbox;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_solid_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

// Fushi 设计的开关 / 滑条 / 分段：实色件，点按、拖动、键盘都能用，全程不出现库的
// 玻璃控件。
void main() {
  Widget host(Widget child, {TextDirection direction = TextDirection.ltr}) =>
      MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
          textTheme: Typography.material2021().black,
          glass: FushiGlassMaterial.off,
          glassDesign: false,
        ),
        home: Directionality(
          textDirection: direction,
          child: FushiGlassScope(
            child: Scaffold(
              body: Center(child: SizedBox(width: 320, child: child)),
            ),
          ),
        ),
      );

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
  }

  testWidgets('switch: tap, drag and keyboard', (WidgetTester tester) async {
    bool value = false;
    final FocusNode node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(
      host(
        Center(
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter set) => FushiSwitch(
              value: value,
              focusNode: node,
              onChanged: (bool v) => set(() => value = v),
            ),
          ),
        ),
      ),
    );
    final Finder control = find.byType(FushiSolidSwitch);
    expect(find.byType(GlassSwitch), findsNothing);
    expect(tester.getSize(control), kFushiSolidSwitchSize);
    await tester.tap(control);
    await settle(tester);
    expect(value, isTrue);
    await tester.drag(control, const Offset(-60, 0));
    await settle(tester);
    expect(value, isFalse);
    node.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(value, isTrue);
  });

  testWidgets('checkbox: 点按、键盘可用，键盘焦点有一圈焦点环', (WidgetTester tester) async {
    bool? value = false;
    final FocusNode node = FocusNode();
    addTearDown(node.dispose);
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(
      () => FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic,
    );
    await tester.pumpWidget(
      host(
        Center(
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter set) => FushiCheckbox(
              value: value,
              focusNode: node,
              onChanged: (bool? v) => set(() => value = v),
            ),
          ),
        ),
      ),
    );
    final Finder ring = find.descendant(
      of: find.byType(FushiCheckbox),
      matching: find.byWidgetPredicate((Widget w) {
        final Decoration? d = w is DecoratedBox ? w.decoration : null;
        return d is BoxDecoration && d.shape == BoxShape.circle;
      }),
    );
    await tester.tap(find.byType(FushiSolidCheckMark), warnIfMissed: false);
    await settle(tester);
    expect(value, isTrue);
    node.unfocus();
    await tester.pump();
    expect(ring, findsNothing);
    node.requestFocus();
    await tester.pump();
    await tester.pump();
    expect(ring, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await settle(tester);
    expect(value, isFalse);
    expect(
      tester.getSemantics(find.byType(CupertinoCheckbox)),
      isSemantics(hasCheckedState: true, isChecked: false),
    );
  });

  testWidgets('switch: owner rejecting a drag puts the thumb back', (
    WidgetTester tester,
  ) async {
    int calls = 0;
    await tester.pumpWidget(
      host(
        Center(
          child: FushiSwitch(value: false, onChanged: (bool _) => calls++),
        ),
      ),
    );
    await tester.drag(find.byType(FushiSolidSwitch), const Offset(60, 0));
    await settle(tester);
    expect(calls, 1);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('switch: 按住胀出轨道，滑过去拉长、冲过头再回来', (WidgetTester tester) async {
    bool value = false;
    await tester.pumpWidget(
      host(
        Center(
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter set) => FushiSwitch(
              value: value,
              onChanged: (bool v) => set(() => value = v),
            ),
          ),
        ),
      ),
    );
    final Finder control = find.byType(FushiSolidSwitch);
    Rect thumb() => tester.state<FushiSolidSwitchState>(control).debugThumb;
    expect(thumb(), const Rect.fromLTWH(2, 2, 38, 24));
    final TestGesture finger = await tester.startGesture(
      tester.getCenter(control),
    );
    await settle(tester);
    expect(thumb().height, closeTo(24 * 1.34, 0.1));
    expect(tester.hasRunningAnimations, isFalse, reason: '按住不动还在跑帧');
    await finger.up();
    double furthest = 0;
    for (int i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      furthest = math.max(furthest, thumb().center.dx);
    }
    expect(value, isTrue);
    expect(furthest, greaterThan(43.1));
    await settle(tester);
    expect(thumb(), const Rect.fromLTWH(24, 2, 38, 24));
  });

  testWidgets('slider: tap, drag and arrow keys', (WidgetTester tester) async {
    double value = 0.5;
    final List<double> ended = <double>[];
    final FocusNode node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (BuildContext context, StateSetter set) => FushiSlider(
            value: value,
            focusNode: node,
            onChanged: (double v) => set(() => value = v),
            onChangeEnd: ended.add,
          ),
        ),
      ),
    );
    expect(find.byType(GlassSlider), findsNothing);
    final Rect rect = tester.getRect(find.byType(FushiSolidSlider));
    await tester.tapAt(rect.centerLeft + const Offset(20, 0));
    await settle(tester);
    expect(value, lessThan(0.1));
    await tester.drag(find.byType(FushiSolidSlider), const Offset(400, 0));
    await settle(tester);
    expect(value, 1);
    expect(ended.last, 1);
    node.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(tester);
    expect(value, closeTo(0.9, 1e-6));
  });

  for (final TextDirection direction in TextDirection.values) {
    testWidgets('segments: tap and drag the thumb (${direction.name})', (
      WidgetTester tester,
    ) async {
      int value = 0;
      await tester.pumpWidget(
        host(
          StatefulBuilder(
            builder: (BuildContext context, StateSetter set) =>
                FushiSegmentedButton<int>(
                  segments: const <ButtonSegment<int>>[
                    ButtonSegment<int>(value: 0, label: Text('One')),
                    ButtonSegment<int>(value: 1, label: Text('Two')),
                    ButtonSegment<int>(value: 2, label: Text('Three')),
                  ],
                  selected: <int>{value},
                  onSelectionChanged: (Set<int> v) =>
                      set(() => value = v.single),
                ),
          ),
          direction: direction,
        ),
      );
      expect(find.byType(GlassSegmentedControl), findsNothing);
      expect(find.byType(FushiSolidSegments), findsOneWidget);
      await tester.tap(find.text('Two'));
      await settle(tester);
      expect(value, 1);
      final double sign = direction == TextDirection.ltr ? 1 : -1;
      await tester.dragFrom(
        tester.getCenter(find.text('Two')),
        Offset(200 * sign, 0),
      );
      await settle(tester);
      expect(value, 2);
      expect(tester.hasRunningAnimations, isFalse);
    });
  }

  group('segments: 手感', () {
    Future<void> pump(WidgetTester tester, {ValueChanged<int>? onChanged}) {
      int value = 0;
      return tester.pumpWidget(
        host(
          StatefulBuilder(
            builder: (BuildContext context, StateSetter set) =>
                FushiSegmentedButton<int>(
                  segments: const <ButtonSegment<int>>[
                    ButtonSegment<int>(value: 0, label: Text('One')),
                    ButtonSegment<int>(value: 1, label: Text('Two')),
                    ButtonSegment<int>(value: 2, label: Text('Three')),
                  ],
                  selected: <int>{value},
                  onSelectionChanged: (Set<int> v) => set(() {
                    value = v.single;
                    onChanged?.call(value);
                  }),
                ),
          ),
        ),
      );
    }

    Rect thumb(WidgetTester tester) => tester
        .state<FushiSolidSegmentsState>(find.byType(FushiSolidSegments))
        .debugThumb;

    testWidgets('点按换项：滑块拉长变薄滑过去，不冒出轨道，最后收回', (WidgetTester tester) async {
      await pump(tester);
      final Rect rest = thumb(tester);
      final double track = tester
          .getSize(find.byType(FushiSolidSegments))
          .height;
      await tester.tap(find.text('Three'));
      await tester.pump();
      double tallest = 0, thinnest = double.infinity, widest = 0;
      for (int i = 0; i < 90; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final Rect r = thumb(tester);
        tallest = math.max(tallest, r.height);
        thinnest = math.min(thinnest, r.height);
        widest = math.max(widest, r.width);
      }
      expect(tallest, lessThanOrEqualTo(track));
      expect(thinnest, lessThan(rest.height - 0.5));
      expect(widest, greaterThan(rest.width * 1.1));
      await settle(tester);
      expect(thumb(tester).height, closeTo(rest.height, 0.1));
      expect(thumb(tester).width, closeTo(rest.width, 0.1));
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('按住选中块：胀大一点，松手收回', (WidgetTester tester) async {
      await pump(tester);
      final Rect rest = thumb(tester);
      final TestGesture finger = await tester.startGesture(
        tester.getCenter(find.text('One')),
      );
      await settle(tester);
      expect(thumb(tester).width, greaterThan(rest.width + 4));
      await finger.up();
      await settle(tester);
      expect(thumb(tester).width, closeTo(rest.width, 0.1));
    });

    testWidgets('拖过末端还能拽出去一点，松手弹回末段', (WidgetTester tester) async {
      int? picked;
      await pump(tester, onChanged: (int v) => picked = v);
      final double last = tester.getCenter(find.text('Three')).dx;
      final double left = tester.getTopLeft(find.byType(FushiSolidSegments)).dx;
      final TestGesture finger = await tester.startGesture(
        tester.getCenter(find.text('One')),
      );
      await finger.moveBy(const Offset(400, 0));
      for (int i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(left + thumb(tester).center.dx, closeTo(last + 12, 0.6));
      await finger.up();
      await settle(tester);
      expect(picked, 2);
      expect(left + thumb(tester).center.dx, closeTo(last, 0.6));
    });

    testWidgets('按住未选中的段时文字先淡下去', (WidgetTester tester) async {
      await pump(tester);
      double opacity() => tester
          .widgetList<Opacity>(
            find.ancestor(of: find.text('Two'), matching: find.byType(Opacity)),
          )
          .map((Opacity o) => o.opacity)
          .reduce((double a, double b) => a * b);
      final TestGesture finger = await tester.startGesture(
        tester.getCenter(find.text('Two')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(opacity(), lessThan(0.3));
      await finger.up();
      await settle(tester);
      expect(opacity(), 1);
    });
  });

  testWidgets('slider: 按住放大、快拖拉长，松手弹回', (WidgetTester tester) async {
    double value = 0.1;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (BuildContext context, StateSetter set) => FushiSlider(
            value: value,
            onChanged: (double v) => set(() => value = v),
          ),
        ),
      ),
    );
    ({double lift, double stretch}) thumb() => tester
        .state<FushiSolidSliderState>(find.byType(FushiSolidSlider))
        .debugThumb;
    final Rect box = tester.getRect(find.byType(FushiSolidSlider));
    final TestGesture finger = await tester.startGesture(
      Offset(box.left + 40, box.center.dy),
    );
    double longest = 1;
    for (int i = 0; i < 12; i++) {
      await finger.moveBy(const Offset(18, 0));
      await tester.pump(const Duration(milliseconds: 16));
      if (thumb().stretch > longest) longest = thumb().stretch;
    }
    expect(longest, greaterThan(1.03));
    await settle(tester);
    expect(thumb().lift, closeTo(1, 0.02));
    await finger.moveBy(const Offset(600, 0));
    await settle(tester);
    expect(
      tester
          .state<FushiSolidSliderState>(find.byType(FushiSolidSlider))
          .debugPull,
      inExclusiveRange(5, 10),
    );
    expect(thumb().stretch, closeTo(1, 0.02));
    await finger.up();
    await settle(tester);
    expect(thumb(), (lift: 0.0, stretch: 1.0));
    expect(tester.hasRunningAnimations, isFalse);
  });
}
