// PR #5496 的自绘实色分段（Fushi 设计）与 Apple 库分段同一条规矩：随系统字号长高，
// 单行放不下折两行，两行也放不下才横向滚动——文字永远不被裁。
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_solid_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:material_ui/material_ui.dart';

Future<void> _pump(
  WidgetTester tester, {
  required bool apple,
  required double scale,
  required double width,
  required List<String> labels,
  Axis direction = Axis.horizontal,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        textTheme: Typography.material2021().black,
        glassDesign: apple,
      ).copyWith(platform: TargetPlatform.android),
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: FushiGlassScope(child: child!),
      ),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: width,
            child: FushiSegmentedButton<int>(
              direction: direction,
              expandedInsets: EdgeInsets.zero,
              segments: <ButtonSegment<int>>[
                for (int i = 0; i < labels.length; i++)
                  ButtonSegment<int>(value: i, label: Text(labels[i])),
              ],
              selected: const <int>{0},
              onSelectionChanged: (_) {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _expectWhole(WidgetTester tester, String label) {
  final Finder text = find.text(label).first;
  final RenderParagraph paragraph = tester.renderObject<RenderParagraph>(text);
  expect(paragraph.didExceedMaxLines, isFalse, reason: label);
  final Rect control = tester.getRect(find.byType(FushiAppleSegmentedControl));
  final Rect drawn = tester.getRect(text);
  expect(drawn.top, greaterThanOrEqualTo(control.top - 0.5), reason: label);
  expect(drawn.bottom, lessThanOrEqualTo(control.bottom + 0.5), reason: label);
}

void main() {
  for (final bool apple in <bool>[false, true]) {
    final String skin = apple ? 'Apple' : 'Fushi';
    for (final double scale in <double>[1, 1.5, 2]) {
      testWidgets('$skin ${scale}x：短标签单行，高度随字号长高', (WidgetTester tester) async {
        await _pump(
          tester,
          apple: apple,
          scale: scale,
          width: 360,
          labels: const <String>['On', 'Off'],
        );
        expect(tester.takeException(), isNull);
        expect(
          find.byType(FushiSolidSegments),
          apple ? findsNothing : findsOneWidget,
        );
        _expectWhole(tester, 'On');
        _expectWhole(tester, 'Off');
      });
    }

    testWidgets('$skin：单行放不下、两行放得下时折两行并长高', (WidgetTester tester) async {
      const List<String> labels = <String>['Always show', 'Never show'];
      await _pump(tester, apple: apple, scale: 1, width: 400, labels: labels);
      final double one = tester
          .getSize(find.byType(FushiAppleSegmentedControl))
          .height;
      await _pump(tester, apple: apple, scale: 1, width: 210, labels: labels);
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byType(FushiAppleSegmentedControl)).height,
        greaterThan(one + 6),
      );
      for (var l in labels) {
        _expectWhole(tester, l);
      }
    });

    testWidgets('$skin：两行也放不下（要拆词）时单行横向滚动，不省略', (WidgetTester tester) async {
      const List<String> labels = <String>['Einstellungen', 'Zurücksetzen'];
      await _pump(tester, apple: apple, scale: 2, width: 280, labels: labels);
      expect(tester.takeException(), isNull);
      expect(find.byType(Scrollable), findsWidgets);
      for (var l in labels) {
        _expectWhole(tester, l);
      }
    });

    testWidgets('$skin 竖排：长标签折两行，每段一起长高', (WidgetTester tester) async {
      const List<String> labels = <String>['Always show', 'Off'];
      await _pump(
        tester,
        apple: apple,
        scale: 1.5,
        width: 170,
        labels: labels,
        direction: Axis.vertical,
      );
      expect(tester.takeException(), isNull);
      for (var l in labels) {
        _expectWhole(tester, l);
      }
    });
  }
}
