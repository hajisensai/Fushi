import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/kavita/kavita_discard_unsyncable_dialog.dart';
import 'package:material_ui/material_ui.dart';

/// 章数对不上的 Kavita 书只能由用户确认放弃进度后删除：只有点「删除」才算确认。
void main() {
  Future<bool> Function() open(WidgetTester tester) {
    late BuildContext context;
    return () async {
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            home: Builder(
              builder: (BuildContext c) {
                context = c;
                return const Scaffold();
              },
            ),
          ),
        ),
      );
      final Future<bool> answer = confirmDiscardUnsyncableKavitaBooks(
        context,
        count: 3,
      );
      await tester.pumpAndSettle();
      expect(
        find.text(t.kavita_book_unsyncable_body(count: 3)),
        findsOneWidget,
      );
      return answer;
    };
  }

  for (final (String name, bool expected) in <(String, bool)>[
    ('delete', true),
    ('cancel', false),
    ('barrier', false),
  ]) {
    testWidgets('$name -> $expected', (WidgetTester tester) async {
      bool? got;
      final Future<bool> Function() run = open(tester);
      final Future<void> done = run().then((bool v) => got = v);
      await tester.pumpAndSettle();
      switch (name) {
        case 'delete':
          await tester.tap(
            find.byKey(const ValueKey<String>('kavita-discard-unsyncable-ok')),
          );
        case 'cancel':
          await tester.tap(find.text(t.kavita_book_cancel));
        case 'barrier':
          await tester.tapAt(const Offset(4, 4));
      }
      await tester.pumpAndSettle();
      await done;
      expect(got, expected);
    });
  }
}
