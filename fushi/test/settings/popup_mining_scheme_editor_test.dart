import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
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

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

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
}
