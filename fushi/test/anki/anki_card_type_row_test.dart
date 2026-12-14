// ignore_for_file: invalid_use_of_protected_member
// 设置 › 制卡 ›「卡片内容」的「卡型」行：选项跟着制卡此刻落进的笔记类型走（Anki 目标看设置里
// 选的笔记类型，Fushi 复习看解析后的复习笔记类型），已存而这个笔记类型做不出来的卡型照样列出并
// 提示不生效；「照笔记类型」= null（出厂行为）。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_card_type_row.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/srs/srs_mining_choices.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/srs/srs_miner.dart'
    show SrsResolvedMiningDestination;
import 'package:material_ui/material_ui.dart';

import '../helpers/fake_anki_repository.dart';

const AnkiNoteType _lapis = AnkiNoteType(
  id: 1,
  name: 'Lapis',
  fields: <String>[
    'Expression',
    'Sentence',
    'IsSentenceCard',
    'IsWordAndSentenceCard',
    'IsClickCard',
    'IsAudioCard',
  ],
);
const AnkiNoteType _senren = AnkiNoteType(
  id: 2,
  name: 'Senren',
  fields: <String>['word', 'sentence', 'sentenceCard', 'audioCard'],
);

SrsMiningChoices _reviewChoices() => const SrsMiningChoices(
  decks: <(String, String)>[],
  noteTypes: [],
  resolved: SrsResolvedMiningDestination(
    deckId: 'd',
    deckName: 'Default',
    noteType: null,
    deckFellBack: false,
    noteTypeFellBack: false,
  ),
  lapisNoteTypeId: 'lapis',
  schemeFieldsByType: <String, List<SrsSchemeField>>{
    'lapis': <SrsSchemeField>[
      (name: 'Expression', template: '{expression}'),
      (name: 'IsSentenceCard', template: ''),
      (name: 'IsAudioCard', template: ''),
    ],
  },
);

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  group('cardTypeNoteTypeFor', () {
    test('Anki 目标：设置里选的笔记类型与它的字段', () {
      const AnkiSettings settings = AnkiSettings(
        selectedNoteTypeId: 2,
        availableNoteTypes: <AnkiNoteType>[_lapis, _senren],
      );
      final CardTypeNoteType target = cardTypeNoteTypeFor(
        toLocalReview: false,
        srsChoices: _reviewChoices(),
        settings: settings,
      );
      expect(target.name, 'Senren');
      expect(target.fields, _senren.fields);
    });

    test('Anki 目标、笔记类型还没拉到：按字段映射的键认（与 forRequest 同一口径）', () {
      const AnkiSettings settings = AnkiSettings(
        selectedNoteTypeName: 'Lapis',
        fieldMappings: <String, String>{'Expression': '', 'IsAudioCard': ''},
      );
      final CardTypeNoteType target = cardTypeNoteTypeFor(
        toLocalReview: false,
        srsChoices: null,
        settings: settings,
      );
      expect(target.name, 'Lapis');
      expect(target.fields, <String>['Expression', 'IsAudioCard']);
    });

    test('复习目标：解析后的复习笔记类型（null = 内置 Lapis）；选项没读到时字段未知', () {
      final CardTypeNoteType review = cardTypeNoteTypeFor(
        toLocalReview: true,
        srsChoices: _reviewChoices(),
        settings: const AnkiSettings(selectedNoteTypeId: 2),
      );
      expect(review.name, 'Lapis');
      expect(review.fields, <String>[
        'Expression',
        'IsSentenceCard',
        'IsAudioCard',
      ]);
      final CardTypeNoteType loading = cardTypeNoteTypeFor(
        toLocalReview: true,
        srsChoices: null,
        settings: const AnkiSettings(),
      );
      expect(loading.fields, isNull);
    });
  });

  group('AnkiCardTypeRow', () {
    Future<AdaptiveSettingsPickerRow<CardType?>> pump(
      WidgetTester tester, {
      required CardType? selected,
      required CardTypeNoteType noteType,
      ValueChanged<CardType?>? onChanged,
    }) async {
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: AnkiCardTypeRow(
                  selected: selected,
                  noteType: noteType,
                  onChanged: onChanged ?? (CardType? _) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return tester.widget<AdaptiveSettingsPickerRow<CardType?>>(
        find.byKey(const ValueKey<String>('anki-card-type')),
      );
    }

    List<CardType?> values(AdaptiveSettingsPickerRow<CardType?> row) =>
        <CardType?>[
          for (final AdaptiveSettingsPickerOption<CardType?> o in row.options)
            o.value,
        ];

    testWidgets('选项 =「照笔记类型」+ 这个笔记类型支持的卡型', (WidgetTester tester) async {
      CardType? picked;
      bool called = false;
      final AdaptiveSettingsPickerRow<CardType?> senren = await pump(
        tester,
        selected: null,
        noteType: (name: 'Senren', fields: _senren.fields),
        onChanged: (CardType? v) {
          called = true;
          picked = v;
        },
      );
      expect(values(senren), <CardType?>[
        null,
        CardType.word,
        CardType.sentence,
        CardType.audio,
      ]);
      expect(senren.options.first.label, t.anki_card_type_note_type_default);
      expect(senren.options.last.label, t.card_type_audio);
      expect(senren.selected, isNull);
      expect(
        find.byKey(const ValueKey<String>('anki-card-type-unsupported')),
        findsNothing,
      );
      senren.onChanged(CardType.audio);
      expect(called, isTrue);
      expect(picked, CardType.audio);

      final AdaptiveSettingsPickerRow<CardType?> lapis = await pump(
        tester,
        selected: CardType.wordAndSentence,
        noteType: (name: 'Lapis', fields: _lapis.fields),
      );
      // Lapis 没有 IsClozeCard 开关：除挖空卡外都能选。
      expect(values(lapis), <CardType?>[
        null,
        for (final CardType t in CardType.values)
          if (t != CardType.cloze) t,
      ]);
      expect(lapis.selected, CardType.wordAndSentence);

      // 没有开关字段的笔记类型：只有「照笔记类型」。
      final AdaptiveSettingsPickerRow<CardType?> plain = await pump(
        tester,
        selected: null,
        noteType: (name: 'Basic', fields: const <String>['Front', 'Back']),
      );
      expect(values(plain), <CardType?>[null]);
    });

    testWidgets('已存的卡型这个笔记类型做不出来：照样列出并提示不生效', (WidgetTester tester) async {
      final AdaptiveSettingsPickerRow<CardType?> row = await pump(
        tester,
        selected: CardType.click,
        noteType: (name: 'Senren', fields: _senren.fields),
      );
      expect(values(row).last, CardType.click);
      expect(row.selected, CardType.click);
      expect(
        find.byKey(const ValueKey<String>('anki-card-type-unsupported')),
        findsOneWidget,
      );
      expect(
        find.text(t.anki_card_type_unsupported(noteType: 'Senren')),
        findsOneWidget,
      );
    });

    testWidgets('笔记类型的字段还不知道（复习选项没读到）：只列「照笔记类型」与已存的，不提示', (
      WidgetTester tester,
    ) async {
      final AdaptiveSettingsPickerRow<CardType?> row = await pump(
        tester,
        selected: CardType.audio,
        noteType: (name: null, fields: null),
      );
      expect(values(row), <CardType?>[null, CardType.audio]);
      expect(
        find.byKey(const ValueKey<String>('anki-card-type-unsupported')),
        findsNothing,
      );
    });
  });

  test('AnkiViewModel.updateCardType：设卡型，null 清回「照笔记类型」', () async {
    final FakeAnkiRepository repo = FakeAnkiRepository();
    final AnkiViewModel vm = AnkiViewModel(repo);
    await Future<void>.delayed(Duration.zero);

    await vm.updateCardType(CardType.audio);
    expect(vm.state.settings.cardType, CardType.audio);
    expect((await repo.loadSettings()).cardType, CardType.audio);

    await vm.updateCardType(null);
    expect(vm.state.settings.cardType, isNull);
    expect((await repo.loadSettings()).cardType, isNull);
  });
}
