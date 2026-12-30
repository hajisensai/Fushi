import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_counter_text.dart';
import 'package:fushi/src/utils/components/fushi_stat_figure.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Widget app(String value, {bool still = false}) => MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: still),
      child: Scaffold(body: Center(child: FushiStatFigure(value))),
    ),
  );

  testWidgets('整串读数仍能按原文找到，单位比数字小', (WidgetTester tester) async {
    await tester.pumpWidget(app('12小时 6分'));
    expect(find.text('12小时 6分'), findsOneWidget);
    final Text text = tester.widget<Text>(find.text('12小时 6分'));
    final List<InlineSpan> spans = (text.textSpan! as TextSpan).children!;
    expect(spans.map((InlineSpan s) => s.toPlainText()).toList(), <String>[
      '12',
      '小时 ',
      '6',
      '分',
    ]);
    expect(spans[0].style, isNull, reason: '数字用整段的样式');
    expect(spans[1].style!.fontSize, lessThan(text.style!.fontSize!));
  });

  testWidgets('数值变了逐位滚动，滚完停在新值', (WidgetTester tester) async {
    await tester.pumpWidget(app('12分'));
    await tester.pumpWidget(app('15分'));
    await tester.pump(const Duration(milliseconds: 60));
    expect(
      tester
          .state<FushiCounterTextState>(find.byType(FushiCounterText))
          .debugRolling,
      isTrue,
    );
    await tester.pumpAndSettle();
    expect(find.text('15分'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('减少动画：直接换字', (WidgetTester tester) async {
    await tester.pumpWidget(app('12分', still: true));
    await tester.pumpWidget(app('15分', still: true));
    await tester.pump();
    expect(
      tester
          .state<FushiCounterTextState>(find.byType(FushiCounterText))
          .debugRolling,
      isFalse,
    );
  });
}
