// tests-for-changes: fushi/lib/src/media/audiobook/tts/studio/tts_cast_lines_page.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_lines_page.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:material_ui/material_ui.dart';

TtsCastLine _by(String speaker) =>
    TtsCastLine(speaker: speaker, source: TtsCastSource.llm);

TtsPlanSentence _line(int at) => TtsPlanSentence(
  section: 1,
  href: 'c1.xhtml',
  text: '「せりふ$at」',
  spokenText: '「せりふ$at」',
  matchStart: at,
  matchEnd: at + 5,
  studyStart: null,
  studyEnd: null,
);

void main() {
  testWidgets('本章主角：先显示自动判断的；可指定多位并落盘；全部取消恢复自动', (WidgetTester tester) async {
    LocaleSettings.setLocaleRaw('en');
    TtsCast make() => TtsCast(
      annotatedSections: <int>{1},
      lines: <String, TtsCastLine>{
        ttsLineKey(1, 0): _by('Taro'),
        ttsLineKey(1, 10): _by('Taro'),
        ttsLineKey(1, 20): _by('Hanako'),
      },
    );
    final TtsCast stored = make();
    int writes = 0;
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: TtsCastLinesPage(
            plan: TtsBookPlan(<TtsPlanSentence>[
              _line(0),
              _line(10),
              _line(20),
            ]),
            chapters: const <({int section, String label})>[
              (section: 1, label: 'Chapter 1'),
            ],
            initialSection: 1,
            cast: make(),
            onUpdate: (void Function(TtsCast cast) edit) async {
              writes++;
              edit(stored);
              return TtsCast.fromJson(stored.toJson());
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final Finder row = find.byKey(
      const ValueKey<String>('tts-studio-cast-lines-leads'),
    );
    Finder inRow(String text) =>
        find.descendant(of: row, matching: find.text(text));
    Future<void> toggle(List<String> names) async {
      await tester.tap(row);
      await tester.pumpAndSettle();
      for (final String n in names) {
        await tester.tap(find.widgetWithText(FushiChoiceRow, n));
        await tester.pump();
      }
      await tester.tap(find.text(t.dialog_ok));
      await tester.pumpAndSettle();
    }

    final String auto = t.audiobook_studio_cast_leads_auto(names: 'Taro');
    expect(inRow(auto), findsOneWidget);

    await toggle(const <String>[]);
    expect(writes, 0, reason: '没改就点确定，仍是自动');
    expect(inRow(auto), findsOneWidget);

    await toggle(const <String>['Hanako']);
    expect(stored.leads[1], <String>['Taro', 'Hanako']);
    expect(inRow('Taro · Hanako'), findsOneWidget);

    await toggle(const <String>['Taro', 'Hanako']);
    expect(stored.leads, isEmpty);
    expect(inRow(auto), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
