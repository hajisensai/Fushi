// 数字滚轮（fushi_counter_text.dart）：方向判断、滚动过程、减少动画时直接换字。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_counter_text.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> pump(WidgetTester tester, String text, {bool still = false}) =>
      tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: still),
            child: Scaffold(body: Center(child: FushiCounterText(text))),
          ),
        ),
      );

  FushiCounterTextState state(WidgetTester tester) =>
      tester.state(find.byType(FushiCounterText));

  test('方向按数值大小；看不出数值为 0', () {
    expect(FushiCounterText.directionOf('9', '10'), 1);
    expect(FushiCounterText.directionOf('1.5 s', '1.2 s'), -1);
    expect(FushiCounterText.directionOf('1,000', '999'), -1);
    expect(FushiCounterText.directionOf('auto', '3'), 0);
  });

  testWidgets('变了就滚，停稳后宽度等于静止文字', (WidgetTester tester) async {
    await pump(tester, '9%');
    final double before = tester.getSize(find.byType(FushiCounterText)).width;
    expect(state(tester).debugRolling, isFalse);
    await pump(tester, '10%');
    expect(find.text('10%'), findsOneWidget);
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(state(tester).debugRolling, isTrue);
    await tester.pumpAndSettle();
    expect(state(tester).debugRolling, isFalse);
    expect(
      tester.getSize(find.byType(FushiCounterText)).width,
      greaterThan(before),
    );
  });

  testWidgets('滚到一半连着变、变短、换字符都能停稳', (WidgetTester tester) async {
    await pump(tester, '99');
    for (final String next in <String>['100', '98', '1.5', '-2', '自动', '7']) {
      await pump(tester, next);
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpAndSettle();
    expect(state(tester).debugRolling, isFalse);
    expect(find.text('7'), findsOneWidget);
  });

  testWidgets('减少动画：直接换字', (WidgetTester tester) async {
    await pump(tester, '1', still: true);
    await pump(tester, '2', still: true);
    expect(state(tester).debugRolling, isFalse);
    expect(find.text('2'), findsOneWidget);
  });
}
