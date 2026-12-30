// Fushi 步进器的两颗胶囊：点一下走一档、按住连发且松手不多加、到头变灰。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late List<double> seen;

  Future<void> pump(WidgetTester tester, {double start = 5, double max = 20}) {
    seen = <double>[];
    double value = start;
    return tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) =>
                  AdaptiveSettingsStepperRow(
                    title: 'Size',
                    value: value,
                    step: 1,
                    min: 0,
                    max: max,
                    format: (double v) => v.toStringAsFixed(0),
                    onChanged: (double v) => setState(() {
                      value = v;
                      seen.add(v);
                    }),
                  ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('点一下走一档', (WidgetTester tester) async {
    await pump(tester);
    await tester.tap(find.byIcon(FushiIcons.add));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(FushiIcons.remove));
    await tester.pumpAndSettle();
    expect(seen, <double>[6, 5]);
  });

  testWidgets('按住半秒后连发、越来越快，松手不多加', (WidgetTester tester) async {
    await pump(tester, max: 1000);
    final TestGesture finger = await tester.startGesture(
      tester.getCenter(find.byIcon(FushiIcons.add)),
    );
    await tester.pump(const Duration(milliseconds: 480));
    expect(seen, isEmpty);
    for (int i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(find.text(t.increase), findsNothing, reason: '长按归连发，不弹提示');
    final int first = seen.length;
    expect(first, greaterThanOrEqualTo(3));
    for (int i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(seen.length - first, greaterThan(first));
    final int held = seen.length;
    await finger.up();
    await tester.pumpAndSettle();
    expect(seen.length, held);
  });

  testWidgets('连发到上限就停，到头的一侧点不动', (WidgetTester tester) async {
    await pump(tester, start: 18);
    final TestGesture finger = await tester.startGesture(
      tester.getCenter(find.byIcon(FushiIcons.add)),
    );
    for (int i = 0; i < 150; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    await finger.up();
    await tester.pumpAndSettle();
    expect(seen, <double>[19, 20]);
    await tester.tap(find.byIcon(FushiIcons.add), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(seen, <double>[19, 20]);
  });
}
