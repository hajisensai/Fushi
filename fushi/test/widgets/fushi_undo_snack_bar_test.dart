import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_undo_snack_bar.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  int undone = 0;
  SnackBarClosedReason? reason;
  setUp(() {
    undone = 0;
    reason = null;
  });

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    tester
        .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger))
        .showSnackBar(
          FushiUndoSnackBar(
            message: '已删除「夜航」',
            undoLabel: '撤销',
            onUndo: () => undone++,
          ),
        )
        .closed
        .then((SnackBarClosedReason r) => reason = r);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> run(WidgetTester tester, int seconds) async {
    for (int i = 0; i < seconds * 4; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
  }

  testWidgets('整条都能点，只撤一次', (WidgetTester tester) async {
    await show(tester);
    await tester.tap(find.text('已删除「夜航」'));
    await tester.tap(find.text('已删除「夜航」'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(undone, 1);
    expect(reason, SnackBarClosedReason.action);
  });

  testWidgets('走完 5 秒自己收起，不撤销', (WidgetTester tester) async {
    await show(tester);
    await run(tester, 3);
    expect(find.text('撤销'), findsOneWidget);
    await run(tester, 4);
    expect(find.text('撤销'), findsNothing);
    expect(undone, 0);
    expect(reason, SnackBarClosedReason.timeout);
  });

  testWidgets('按住时暂停，移开松手后接着走', (WidgetTester tester) async {
    await show(tester);
    final TestGesture finger = await tester.startGesture(
      tester.getCenter(find.text('撤销')),
      kind: PointerDeviceKind.mouse,
    );
    await run(tester, 10);
    expect(find.text('撤销'), findsOneWidget);
    await finger.moveTo(const Offset(5, 5));
    await finger.up();
    await run(tester, 6);
    expect(find.text('撤销'), findsNothing);
    expect(undone, 0);
  });
}
