import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final List<bool> answers = <bool>[];
  setUp(answers.clear);

  Widget host({
    Alignment at = Alignment.center,
    String message = '不能恢复',
    bool viaButton = true,
    Key? key,
  }) => TranslationProvider(
    child: MaterialApp(
      key: key,
      builder: (BuildContext context, Widget? child) =>
          FushiGlassScope(child: child!),
      home: Scaffold(
        body: Align(
          alignment: at,
          child: Builder(
            builder: (BuildContext context) {
              Future<void> ask() async => answers.add(
                await showFushiConfirmDialog(
                  context: context,
                  title: '删除这个书签？',
                  message: message,
                  confirmLabel: '删除',
                  destructive: true,
                  nearTrigger: true,
                ),
              );
              return viaButton
                  ? FushiTextButton(onPressed: ask, child: const Text('触发'))
                  : GestureDetector(onTap: ask, child: const Text('触发'));
            },
          ),
        ),
      ),
    ),
  );
  const ValueKey<String> action = ValueKey<String>(
    'fushi-confirm-popover-action',
  );

  testWidgets('开在按钮旁边，不盖住按钮；点动作 = 确认', (WidgetTester tester) async {
    for (final Alignment at in <Alignment>[
      Alignment.topLeft,
      Alignment.center,
      Alignment.bottomRight,
    ]) {
      answers.clear();
      await tester.pumpWidget(host(at: at, key: ValueKey<Alignment>(at)));
      await tester.tap(find.text('触发'));
      await tester.pumpAndSettle();
      expect(find.byType(FushiAlertDialog), findsNothing);
      final Rect button = tester.getRect(find.byType(FushiTextButton));
      final Rect panel = tester
          .getRect(find.byKey(action))
          .expandToInclude(tester.getRect(find.text('删除这个书签？')));
      expect(panel.overlaps(button), isFalse, reason: '$at');
      final Rect label = tester.getRect(
        find.descendant(
          of: find.byKey(action),
          matching: find.byType(RichText),
        ),
      );
      expect(label.center.dx, moreOrLessEquals(panel.center.dx, epsilon: 1));
      await tester.tap(find.byKey(action));
      await tester.pumpAndSettle();
      expect(answers, <bool>[true]);
    }
  });

  testWidgets('点外面、按 Esc 都是取消', (WidgetTester tester) async {
    await tester.pumpWidget(host());
    await tester.tap(find.text('触发'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('触发'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(answers, <bool>[false, false]);
  });

  testWidgets('不是按钮触发的、说明太长的，仍是居中对话框', (WidgetTester tester) async {
    await tester.pumpWidget(host(viaButton: false));
    await tester.tap(find.text('触发'));
    await tester.pumpAndSettle();
    expect(find.byType(FushiAlertDialog), findsOneWidget);

    await tester.pumpWidget(host(message: '长' * 200, key: UniqueKey()));
    await tester.tap(find.text('触发'));
    await tester.pumpAndSettle();
    expect(find.byType(FushiAlertDialog), findsOneWidget);
  });
}
