import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_busy_swap.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  int taps = 0;
  final FocusNode focus = FocusNode();
  tearDownAll(focus.dispose);
  setUp(() => taps = 0);

  Widget host({required bool busy, bool icon = false}) => MaterialApp(
    home: Scaffold(
      body: Center(
        child: icon
            ? FushiFilledButton.icon(
                busy: busy,
                onPressed: () => taps++,
                icon: const Icon(Icons.sync),
                label: const Text('同步'),
              )
            : FushiFilledButton(
                busy: busy,
                focusNode: focus,
                onPressed: () => taps++,
                child: const Text('保存'),
              ),
      ),
    ),
  );
  final Finder spinner = find.byType(FushiActivitySpinner);
  final Finder button = find.byType(FushiFilledButton);

  testWidgets('进行中：宽高不变、焦点还在、点按与回车都没反应', (WidgetTester tester) async {
    await tester.pumpWidget(host(busy: false));
    final Size size = tester.getSize(button);
    focus.requestFocus();
    await tester.pump();

    await tester.pumpWidget(host(busy: true));
    await tester.pump(const Duration(milliseconds: 160));
    await tester.pump(const Duration(milliseconds: 500));
    expect(spinner, findsOneWidget);
    expect(tester.getSize(button), size);
    expect(focus.hasFocus, isTrue);
    await tester.tap(button, warnIfMissed: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(taps, 0);

    await tester.pumpWidget(host(busy: false));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(spinner, findsNothing);
    await tester.tap(button);
    expect(taps, 1);
  });

  testWidgets('一闪而过的不出转圈；出现后至少停 500ms', (WidgetTester tester) async {
    await tester.pumpWidget(host(busy: false));
    await tester.pumpWidget(host(busy: true));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(host(busy: false));
    await tester.pump(const Duration(milliseconds: 400));
    expect(spinner, findsNothing);

    await tester.pumpWidget(host(busy: true));
    await tester.pump(const Duration(milliseconds: 160));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpWidget(host(busy: false));
    await tester.pump(const Duration(milliseconds: 300));
    expect(spinner, findsOneWidget);
    await tester.tap(button, warnIfMissed: false);
    expect(taps, 0, reason: '转圈没收起就不能点');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 400));
    expect(spinner, findsNothing);
  });

  testWidgets('带图标的只换图标位，文字留着', (WidgetTester tester) async {
    await tester.pumpWidget(host(busy: true, icon: true));
    await tester.pump(const Duration(milliseconds: 600));
    expect(
      find.descendant(of: find.byType(FushiBusySwap), matching: spinner),
      findsOneWidget,
    );
    expect(
      find.ancestor(of: find.text('同步'), matching: find.byType(FushiBusySwap)),
      findsNothing,
    );
  });
}
