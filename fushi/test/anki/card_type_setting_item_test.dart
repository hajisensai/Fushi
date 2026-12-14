// ignore_for_file: invalid_use_of_protected_member
// 设置 › 制卡 ›「卡片内容」的「卡型」：schema 声明项 `card_creation.anki.card_type`
// （设置页 / 搜索 / fushi_cli config 都从它派生）。选项跟着制卡此刻落进的笔记类型走（Anki 目标
// 看设置里选的笔记类型，Fushi 复习看解析后的复习笔记类型），已存而这个笔记类型做不出来的卡型
// 照样列出、副标题说明不生效；「照笔记类型」= null（出厂行为）。
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/anki/card_type_note_type.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/card_type_label.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart' show ModuleId;
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema.dart';
import 'package:fushi/src/settings/settings_schema_card_creation.dart';
import 'package:fushi/src/srs/srs_mining_choices.dart';
import 'package:fushi/src/srs/srs_providers.dart' show srsMiningChoicesProvider;
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/srs/srs_miner.dart'
    show SrsResolvedMiningDestination;
import 'package:fushi_engine/srs/srs_mining_target.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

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

const List<String> _allTokens = <String>[
  'note-type',
  'word',
  'sentence',
  'word-and-sentence',
  'click',
  'audio',
  'cloze',
];

List<String> _tokens(Iterable<SettingsSegmentOption<String>> options) =>
    <String>[for (final SettingsSegmentOption<String> o in options) o.value];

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

  group('cardTypeSettingChoices / cardTypeUnsupportedNoteType', () {
    test('选项 =「照笔记类型」+ 这个笔记类型支持的卡型', () {
      expect(
        cardTypeSettingChoices((name: 'Senren', fields: _senren.fields), null),
        <CardType?>[null, CardType.word, CardType.sentence, CardType.audio],
      );
      expect(
        cardTypeSettingChoices((
          name: 'Lapis',
          fields: _lapis.fields,
        ), CardType.wordAndSentence),
        // Lapis 没有 IsClozeCard 开关：除挖空卡外都能选。
        <CardType?>[
          null,
          for (final CardType t in CardType.values)
            if (t != CardType.cloze) t,
        ],
      );
      // 没有开关字段的笔记类型：只有「照笔记类型」。
      expect(
        cardTypeSettingChoices((
          name: 'Basic',
          fields: const <String>['Front', 'Back'],
        ), null),
        <CardType?>[null],
      );
    });

    test('已存的卡型这个笔记类型做不出来：照样列出，并给出要提示的笔记类型名', () {
      const CardTypeNoteType senren = (
        name: 'Senren',
        fields: <String>['word', 'sentence', 'sentenceCard', 'audioCard'],
      );
      expect(
        cardTypeSettingChoices(senren, CardType.click).last,
        CardType.click,
      );
      expect(cardTypeUnsupportedNoteType(senren, CardType.click), 'Senren');
      expect(cardTypeUnsupportedNoteType(senren, CardType.audio), isNull);
      expect(cardTypeUnsupportedNoteType(senren, null), isNull);
    });

    test('笔记类型的字段还不知道（复习选项没读到）：不按笔记类型收窄，也不提示', () {
      const CardTypeNoteType unknown = (name: null, fields: null);
      expect(cardTypeSettingChoices(unknown, CardType.audio), <CardType?>[
        null,
        ...CardType.values,
      ]);
      expect(cardTypeUnsupportedNoteType(unknown, CardType.audio), isNull);
    });
  });

  group('schema 项 card_creation.anki.card_type', () {
    late MemoryHost host;
    setUp(() async => host = await openMemoryHost());

    /// 装一个能求值 schema 闭包的 [SettingsContext]：[settings] 是 Anki 设置的初值，
    /// [target] 是制卡目标，复习选项固定为 [_reviewChoices]。
    Future<(SettingsContext, FakeAnkiRepository)> pumpContext(
      WidgetTester tester, {
      required AnkiSettings settings,
      required SrsMiningTarget target,
    }) async {
      final FakeAnkiRepository repo = FakeAnkiRepository();
      await repo.saveSettings(settings);
      final AppModel app = AppModel(testPlatformServices());
      wireMemoryHost(app, host);
      await tester.runAsync(() async {
        await app.setModuleEnabled(ModuleId.srs, true);
        await app.prefsRepo.setSrsMiningTarget(target);
      });
      late SettingsContext ctx;
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appProvider.overrideWith((Ref ref) => app),
            ankiViewModelProvider.overrideWith(
              (Ref ref) => AnkiViewModel(repo),
            ),
            srsMiningChoicesProvider.overrideWith(
              (Ref ref) async => _reviewChoices(),
            ),
          ],
          child: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? _) {
              ref.watch(ankiViewModelProvider);
              ref.watch(srsMiningChoicesProvider);
              ctx = SettingsContext(
                context: context,
                ref: ref,
                readerSource: ReaderFushiSource.instance,
                refresh: () {},
              );
              return const SizedBox();
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      return (ctx, repo);
    }

    test('token：「照笔记类型」是 note-type（不是任何卡型的 wire），其余 = CardType.wire', () {
      final SettingsSegmentedItem<String> item = cardCreationCardTypeItem();
      expect(item.id, 'card_creation.anki.card_type');
      expect(item.title, t.anki_card_type);
      expect(item.dropdown, isTrue);
      expect(_tokens(item.options), _allTokens);
      expect(item.defaultValue, kCardTypeFollowNoteTypeToken);
      expect(kCardTypeFollowNoteTypeToken, 'note-type');
      expect(CardType.tryParse(kCardTypeFollowNoteTypeToken), isNull);
      expect(item.options.first.label, t.anki_card_type_note_type_default);
      expect(item.options.last.label, t.card_type_audio);
    });

    testWidgets('这一行就在 schema 树的「卡片内容」分组里（设置页 / 搜索 / CLI 的唯一来源）', (
      WidgetTester tester,
    ) async {
      final (SettingsContext ctx, FakeAnkiRepository _) = await pumpContext(
        tester,
        settings: const AnkiSettings(),
        target: SrsMiningTarget.anki,
      );
      final List<SettingsItem> content = <SettingsItem>[
        for (final SettingsDestination page in buildSettingsSchema(ctx))
          for (final SettingsSection section in page.sections)
            if (section.id == 'card_creation.content') ...section.items,
      ];
      expect(
        content.whereType<SettingsSegmentedItem<String>>().map(
          (SettingsSegmentedItem<String> i) => i.id,
        ),
        <String>['card_creation.anki.card_type'],
      );
    });

    testWidgets('Anki 目标：选项跟设置里选的笔记类型；读写落在 AnkiSettings.cardType', (
      WidgetTester tester,
    ) async {
      final (SettingsContext ctx, FakeAnkiRepository repo) = await pumpContext(
        tester,
        settings: const AnkiSettings(
          selectedNoteTypeId: 2,
          availableNoteTypes: <AnkiNoteType>[_lapis, _senren],
        ),
        target: SrsMiningTarget.anki,
      );
      final SettingsSegmentedItem<String> item = cardCreationCardTypeItem();
      expect(item.selected(ctx), kCardTypeFollowNoteTypeToken);
      expect(_tokens(item.optionsFor(ctx)), <String>[
        'note-type',
        'word',
        'sentence',
        'audio',
      ]);
      expect(item.resolveSubtitle(ctx), t.anki_card_type_hint);

      await tester.runAsync(() async => item.onChanged(ctx, 'audio'));
      await tester.pump();
      expect(item.selected(ctx), 'audio');
      expect((await repo.loadSettings()).cardType, CardType.audio);
      expect(item.resolveSubtitle(ctx), t.anki_card_type_hint);

      await tester.runAsync(
        () async => item.onChanged(ctx, kCardTypeFollowNoteTypeToken),
      );
      await tester.pump();
      expect(item.selected(ctx), kCardTypeFollowNoteTypeToken);
      expect((await repo.loadSettings()).cardType, isNull);
    });

    testWidgets('已存的卡型这个笔记类型做不出来：照样列出，副标题说明不生效', (WidgetTester tester) async {
      final (SettingsContext ctx, FakeAnkiRepository _) = await pumpContext(
        tester,
        settings: const AnkiSettings(
          selectedNoteTypeId: 2,
          availableNoteTypes: <AnkiNoteType>[_lapis, _senren],
          cardType: CardType.click,
        ),
        target: SrsMiningTarget.anki,
      );
      final SettingsSegmentedItem<String> item = cardCreationCardTypeItem();
      expect(item.selected(ctx), 'click');
      expect(_tokens(item.optionsFor(ctx)).last, 'click');
      expect(
        item.resolveSubtitle(ctx),
        t.anki_card_type_unsupported(noteType: 'Senren'),
      );
    });

    testWidgets('Fushi 复习目标：选项跟解析后的复习笔记类型，不看 Anki 设置里选的类型', (
      WidgetTester tester,
    ) async {
      final (SettingsContext ctx, FakeAnkiRepository _) = await pumpContext(
        tester,
        settings: const AnkiSettings(
          selectedNoteTypeId: 2,
          availableNoteTypes: <AnkiNoteType>[_lapis, _senren],
        ),
        target: SrsMiningTarget.srs,
      );
      final SettingsSegmentedItem<String> item = cardCreationCardTypeItem();
      expect(_tokens(item.optionsFor(ctx)), <String>[
        'note-type',
        'word',
        'sentence',
        'audio',
      ]);
      expect(item.resolveSubtitle(ctx), t.anki_card_type_hint);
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
