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
}
