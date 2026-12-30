import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_handlebar_picker.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi/src/settings/popup_header_buttons_list.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:material_ui/material_ui.dart';

/// 拍板台 b1JDe8McbS：查词弹窗额外制卡按钮的方案编辑器。
///
/// 钉：① 落点按制卡时同一口径列字段（换笔记类型 = 目标类型的字段，提示是继承模板）；
/// ② 字段三态——空着 = 继承（不写进方案）、填了 = 改模板、「留空」= 记空串；
/// ③ 笔记类型随方案保存。
const AnkiNoteType _vocab = AnkiNoteType(
  id: 1,
  name: 'Vocab',
  fields: <String>['Expression', 'Reading', 'Sentence'],
);
const AnkiNoteType _kana = AnkiNoteType(
  id: 2,
  name: 'Kana',
  fields: <String>['Front', 'Sentence', 'Extra'],
);
const AnkiSettings _settings = AnkiSettings(
  selectedNoteTypeId: 1,
  availableNoteTypes: <AnkiNoteType>[_vocab, _kana],
  availableDecks: <AnkiDeck>[AnkiDeck(id: 10, name: 'Mining')],
  fieldMappings: <String, String>{
    'Expression': '{expression}',
    'Reading': '{reading}',
    'Sentence': '{sentence}',
  },
);

/// 卡型用例：设置选 Lapis（四个开关全有），按钮可点名 Senren（只有例句 / 听力开关）或 Vocab（没开关）。
const AnkiNoteType _lapis = AnkiNoteType(
  id: 3,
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
  id: 4,
  name: 'Senren',
  fields: <String>['word', 'sentence', 'sentenceCard', 'audioCard'],
);
const AnkiSettings _cardTypeSettings = AnkiSettings(
  selectedNoteTypeId: 3,
  availableNoteTypes: <AnkiNoteType>[_lapis, _senren, _vocab],
);

/// 挂一个「open」按钮打开编辑器；返回的函数在编辑器关上后取结果。
Future<PopupMiningScheme? Function()> _openEditor(
  WidgetTester tester,
  PopupMiningSchemeTarget target,
  PopupMiningScheme? existing,
) async {
  PopupMiningScheme? result;
  bool closed = false;
  await tester.pumpWidget(
    TranslationProvider(
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () async {
                result = await showPopupMiningSchemeEditor(
                  context: context,
                  target: target,
                  existing: existing,
                );
                closed = true;
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  return () {
    expect(closed, isTrue);
    return result;
  };
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  testWidgets('new labels follow the type until explicitly edited', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _openEditor(
      tester,
      PopupMiningSchemeTarget.fromAnki(_cardTypeSettings),
      null,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final Finder label = find.descendant(
      of: find.byKey(const ValueKey<String>('popup-mining-scheme-label')),
      matching: find.byType(EditableText),
    );
    Future<void> pick(String type) async {
      await tester.tap(
        find.descendant(
          of: find.byKey(
            const ValueKey<String>('popup-mining-scheme-card-type'),
          ),
          matching: find.byType(DropdownMenu<String>),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(type).last);
      await tester.pumpAndSettle();
    }

    await pick(t.card_type_word);
    expect(
      tester.widget<EditableText>(label).controller.text,
      t.card_type_word,
    );
    await pick(t.card_type_sentence);
    expect(
      tester.widget<EditableText>(label).controller.text,
      t.card_type_sentence,
    );
    await tester.enterText(label, 'Mine');
    await pick(t.card_type_audio);
    expect(tester.widget<EditableText>(label).controller.text, 'Mine');
  });

  group('PopupMiningSchemeTarget.fromAnki', () {
    test('跟随设置时列当前类型的字段与映射', () {
      final PopupMiningSchemeTarget target = PopupMiningSchemeTarget.fromAnki(
        _settings,
      );
      expect(target.decks, <String>['Mining']);
      expect(target.noteTypes.keys, <String>['Vocab', 'Kana']);
      expect(target.fieldsFor(null), <PopupMiningSchemeField>[
        (name: 'Expression', template: '{expression}'),
        (name: 'Reading', template: '{reading}'),
        (name: 'Sentence', template: '{sentence}'),
      ]);
    });

    test('换笔记类型时列目标类型的字段，同名字段继承映射', () {
      final PopupMiningSchemeTarget target = PopupMiningSchemeTarget.fromAnki(
        _settings,
      );
      final List<PopupMiningSchemeField> kana = target.fieldsFor('Kana');
      expect(kana.map((PopupMiningSchemeField f) => f.name), <String>[
        'Front',
        'Sentence',
        'Extra',
      ]);
      expect(kana[1].template, '{sentence}');
      expect(target.fieldsFor('Gone'), target.fieldsFor(null));
    });
  });

  test('插入占位符：光标处插入、选区替换、没放过光标接在末尾', () {
    const String text = '前<br>后';
    TextEditingValue at(TextSelection selection) => insertHandlebarInto(
      TextEditingValue(text: text, selection: selection),
      '{sentence}',
    );
    final TextEditingValue middle = at(
      const TextSelection.collapsed(offset: 1),
    );
    expect(middle.text, '前{sentence}<br>后');
    expect(middle.selection, const TextSelection.collapsed(offset: 11));
    // 反向拖出来的选区（base 在后）同样是替换。
    expect(
      at(const TextSelection(baseOffset: 5, extentOffset: 1)).text,
      '前{sentence}后',
    );
    expect(
      at(const TextSelection.collapsed(offset: -1)).text,
      '$text{sentence}',
    );
  });

  testWidgets('字段旁的选择按钮：选项与字段映射页同一份，插到光标处且保留手打内容；留空时不可用', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const AnkiHandlebarSource source = AnkiHandlebarSource(
      dictionaryNames: <String>['大辞泉'],
      frequencyDictionaryNames: <String>['JPDB'],
    );
    PopupMiningScheme? result;
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () async {
                  result = await showPopupMiningSchemeEditor(
                    context: context,
                    target: PopupMiningSchemeTarget.fromAnki(
                      _settings,
                      handlebars: source,
                    ),
                    existing: const PopupMiningScheme(
                      id: 'kana',
                      label: '假名',
                      noteTypeName: 'Kana',
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    Finder key(String name) =>
        find.byKey(ValueKey<String>('popup-mining-scheme-field-$name'));
    Future<void> insert(String field, String option) async {
      await tester.tap(key('insert-$field'));
      await tester.pumpAndSettle();
      final AnkiHandlebarPickerDialog dialog = tester
          .widget<AnkiHandlebarPickerDialog>(
            find.byType(AnkiHandlebarPickerDialog),
          );
      expect(
        dialog.options,
        AnkiHandlebarOptions.optionsForField(
          dictionaryNames: source.dictionaryNames,
          frequencyDictionaryNames: source.frequencyDictionaryNames,
          currentValue: '',
        ),
      );
      final Finder row = find.descendant(
        of: find.byType(AnkiHandlebarPickerDialog),
        matching: find.text(ankiHandlebarLabel(option)),
      );
      await tester.scrollUntilVisible(
        row,
        200,
        scrollable: find
            .descendant(
              of: find.byType(AnkiHandlebarPickerDialog),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(row);
      await tester.pumpAndSettle();
    }

    await tester.enterText(key('Front'), '[]');
    tester
        .state<EditableTextState>(
          find.descendant(
            of: key('Front'),
            matching: find.byType(EditableText),
          ),
        )
        .widget
        .controller
        .selection = const TextSelection.collapsed(
      offset: 1,
    );
    await tester.pump();
    await insert('Front', '{expression}');
    // 接着再插一个：焦点回到输入框时不得全选，否则前一个会被换掉。
    await insert('Front', '{single-glossary-大辞泉}');
    // 从没点过的空字段：直接得到这一个。
    await insert('Sentence', '{sentence}');

    await tester.tap(key('blank-Extra'));
    await tester.pumpAndSettle();
    await tester.tap(key('insert-Extra'));
    await tester.pumpAndSettle();
    expect(find.byType(AnkiHandlebarPickerDialog), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey<String>('popup-mining-scheme-save')),
    );
    await tester.pumpAndSettle();
    expect(result!.fieldTemplates, <String, String>{
      'Front': '[{expression}{single-glossary-大辞泉}]',
      'Sentence': '{sentence}',
      'Extra': '',
    });
  });

  testWidgets('字段三态：继承不写、改模板、留空记空串；笔记类型随方案保存', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    PopupMiningScheme? result;
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () async {
                  result = await showPopupMiningSchemeEditor(
                    context: context,
                    target: PopupMiningSchemeTarget.fromAnki(_settings),
                    existing: const PopupMiningScheme(
                      id: 'kana',
                      label: '假名',
                      noteTypeName: 'Kana',
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 方案点名 Kana：列的是 Kana 的字段，不是当前 Vocab 的。
    for (final String name in <String>['Front', 'Sentence', 'Extra']) {
      expect(
        find.byKey(ValueKey<String>('popup-mining-scheme-field-$name')),
        findsOneWidget,
      );
    }
    expect(
      find.byKey(const ValueKey<String>('popup-mining-scheme-field-Reading')),
      findsNothing,
    );

    await tester.enterText(
      find.byKey(const ValueKey<String>('popup-mining-scheme-field-Front')),
      '{reading}',
    );
    await tester.tap(
      find.byKey(
        const ValueKey<String>('popup-mining-scheme-field-blank-Extra'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('popup-mining-scheme-save')),
    );
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.noteTypeName, 'Kana');
    expect(result!.fieldTemplates, <String, String>{
      'Front': '{reading}',
      'Extra': '',
    });
    expect(result!.overrides.noteTypeName, 'Kana');
  });

  group('卡型', () {
    test('卡型按这颗按钮真正写入的笔记类型认：点名的类型 / 找不到时回落设置的类型', () {
      final PopupMiningSchemeTarget target = PopupMiningSchemeTarget.fromAnki(
        _cardTypeSettings,
      );
      expect(target.inheritedNoteTypeName, 'Lapis');
      expect(target.noteTypeNameFor(null), 'Lapis');
      expect(target.noteTypeNameFor('Senren'), 'Senren');
      expect(target.noteTypeNameFor('Gone'), 'Lapis');
      expect(target.cardTypeFieldNamesFor('Senren'), _senren.fields);
      expect(target.cardTypeFieldNamesFor(null), _lapis.fields);
    });

    testWidgets('选项跟着按钮的笔记类型走；做不出来的已存卡型照样列出并提示；卡型随方案保存', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final PopupMiningScheme? Function() result = await _openEditor(
        tester,
        PopupMiningSchemeTarget.fromAnki(_cardTypeSettings),
        PopupMiningScheme(
          id: 'senren',
          label: t.card_type_click,
          noteTypeName: 'Senren',
          cardType: CardType.click,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final Finder cardTypeMenu = find.descendant(
        of: find.byKey(const ValueKey<String>('popup-mining-scheme-card-type')),
        matching: find.byType(DropdownMenu<String>),
      );
      expect(cardTypeMenu, findsOneWidget);
      final DropdownMenu<String> menu = tester.widget<DropdownMenu<String>>(
        cardTypeMenu,
      );
      // Senren：跟随设置 + 单词 / 例句 / 听力 + 方案记着的点击卡（Senren 做不出来）。
      expect(
        <String>[
          for (final DropdownMenuEntry<String> e in menu.dropdownMenuEntries)
            e.label,
        ],
        <String>[
          t.popup_mining_scheme_inherit,
          t.card_type_word,
          t.card_type_sentence,
          t.card_type_audio,
          t.card_type_click,
        ],
      );
      expect(
        find.byKey(
          const ValueKey<String>('popup-mining-scheme-card-type-unsupported'),
        ),
        findsOneWidget,
      );
      expect(
        find.text(t.anki_card_type_unsupported(noteType: 'Senren')),
        findsOneWidget,
      );

      await tester.tap(cardTypeMenu);
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.card_type_audio).last);
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const ValueKey<String>('popup-mining-scheme-card-type-unsupported'),
        ),
        findsNothing,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('popup-mining-scheme-save')),
      );
      await tester.pumpAndSettle();
      final PopupMiningScheme? saved = result();
      expect(saved, isNotNull);
      expect(saved!.cardType, CardType.audio);
      expect(saved.label, t.card_type_click);
      expect(saved.overrides.cardType, CardType.audio);
      expect(saved.noteTypeName, 'Senren');
    });

    testWidgets('跟随设置：选「跟随设置」保存后方案不带卡型', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final PopupMiningScheme? Function() result = await _openEditor(
        tester,
        PopupMiningSchemeTarget.fromAnki(_cardTypeSettings),
        const PopupMiningScheme(
          id: 'audio',
          label: 'Audio',
          cardType: CardType.audio,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final Finder cardTypeMenu = find.descendant(
        of: find.byKey(const ValueKey<String>('popup-mining-scheme-card-type')),
        matching: find.byType(DropdownMenu<String>),
      );
      // 跟随设置（Lapis）：除挖空卡（Lapis 没有 IsClozeCard 开关）外都能选，不提示。
      expect(
        tester
            .widget<DropdownMenu<String>>(cardTypeMenu)
            .dropdownMenuEntries
            .length,
        CardType.values.length,
      );
      expect(
        find.byKey(
          const ValueKey<String>('popup-mining-scheme-card-type-unsupported'),
        ),
        findsNothing,
      );
      await tester.tap(cardTypeMenu);
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.popup_mining_scheme_inherit).last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('popup-mining-scheme-save')),
      );
      await tester.pumpAndSettle();
      final PopupMiningScheme? saved = result();
      expect(saved, isNotNull);
      expect(saved!.cardType, isNull);
      expect(saved.toJson().containsKey('cardType'), isFalse);
    });
    testWidgets('卡型开关字段归卡型下拉，不另列字段行；方案已给开关记了模板的照样列出并保留', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      Finder row(String name) =>
          find.byKey(ValueKey<String>('popup-mining-scheme-field-row-$name'));

      final PopupMiningScheme? Function() result = await _openEditor(
        tester,
        PopupMiningSchemeTarget.fromAnki(_cardTypeSettings),
        const PopupMiningScheme(
          id: 'old',
          label: 'Old',
          fieldTemplates: <String, String>{'IsClickCard': 'x'},
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(row('Expression'), findsOneWidget);
      expect(row('Sentence'), findsOneWidget);
      expect(row('IsClickCard'), findsOneWidget);
      for (final String hidden in <String>[
        'IsSentenceCard',
        'IsWordAndSentenceCard',
        'IsAudioCard',
      ]) {
        expect(row(hidden), findsNothing, reason: hidden);
      }

      await tester.tap(
        find.byKey(const ValueKey<String>('popup-mining-scheme-save')),
      );
      await tester.pumpAndSettle();
      expect(result()!.fieldTemplates, <String, String>{'IsClickCard': 'x'});
    });

    testWidgets('Senren 式 camelCase 开关同样不列字段行', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      Finder row(String name) =>
          find.byKey(ValueKey<String>('popup-mining-scheme-field-row-$name'));

      await _openEditor(
        tester,
        PopupMiningSchemeTarget.fromAnki(_cardTypeSettings),
        const PopupMiningScheme(
          id: 'senren',
          label: 'Senren',
          noteTypeName: 'Senren',
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(row('word'), findsOneWidget);
      expect(row('sentence'), findsOneWidget);
      expect(row('sentenceCard'), findsNothing);
      expect(row('audioCard'), findsNothing);
    });
  });

  group('按钮名跟着卡型代填', () {
    Finder labelField() => find.descendant(
      of: find.byKey(const ValueKey<String>('popup-mining-scheme-label')),
      matching: find.byType(EditableText),
    );
    String labelText(WidgetTester tester) =>
        tester.widget<EditableText>(labelField()).controller.text;
    Future<void> pickCardType(WidgetTester tester, String label) async {
      await tester.tap(
        find.descendant(
          of: find.byKey(
            const ValueKey<String>('popup-mining-scheme-card-type'),
          ),
          matching: find.byType(DropdownMenu<String>),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    void tallView(WidgetTester tester) {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('新按钮：名字空着时选卡型代填卡型名，换卡型跟着换，自己改过名就不再动', (
      WidgetTester tester,
    ) async {
      tallView(tester);
      final PopupMiningScheme? Function() result = await _openEditor(
        tester,
        PopupMiningSchemeTarget.fromAnki(_cardTypeSettings),
        null,
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(labelText(tester), isEmpty);

      await pickCardType(tester, t.card_type_audio);
      expect(labelText(tester), t.card_type_audio);
      await pickCardType(tester, t.card_type_click);
      expect(labelText(tester), t.card_type_click, reason: '代填的名字跟着卡型换');
      await pickCardType(tester, t.popup_mining_scheme_inherit);
      expect(labelText(tester), isEmpty, reason: '回到跟随设置：代填的名字撤掉');

      await pickCardType(tester, t.card_type_audio);
      await tester.enterText(labelField(), 'My audio');
      await tester.pumpAndSettle();
      await pickCardType(tester, t.card_type_sentence);
      expect(labelText(tester), 'My audio', reason: '自己起的名字不被卡型覆盖');

      await tester.tap(
        find.byKey(const ValueKey<String>('popup-mining-scheme-save')),
      );
      await tester.pumpAndSettle();
      final PopupMiningScheme? saved = result();
      expect(saved!.label, 'My audio');
      expect(saved.cardType, CardType.sentence);
    });

    testWidgets('已有按钮：名字恰好是卡型名也不跟着换（pr5389a：不从名称推断意图）', (
      WidgetTester tester,
    ) async {
      tallView(tester);
      await _openEditor(
        tester,
        PopupMiningSchemeTarget.fromAnki(_cardTypeSettings),
        PopupMiningScheme(
          id: 'a',
          label: t.card_type_audio,
          cardType: CardType.audio,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await pickCardType(tester, t.card_type_click);
      expect(labelText(tester), t.card_type_audio);
    });

    testWidgets('已有按钮的自起名字（与卡型名不同）换卡型时不动', (WidgetTester tester) async {
      tallView(tester);
      await _openEditor(
        tester,
        PopupMiningSchemeTarget.fromAnki(_cardTypeSettings),
        const PopupMiningScheme(
          id: 'b',
          label: 'Listening',
          cardType: CardType.audio,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await pickCardType(tester, t.card_type_click);
      expect(labelText(tester), 'Listening');
    });
  });
}
