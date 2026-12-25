// 声音选择器：上千个声音按「语言 → 人 → 模型版本」挑，点一下先试听，按「使用」才算选。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_catalog.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_picker.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi_engine/tts/providers/edge_tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:material_ui/material_ui.dart';

TtsVoice _v(String id, String name, String locale, String gender) =>
    TtsVoice(id: id, displayName: name, locale: locale, gender: gender);

/// 微软翻译接口真实返回的几条，加上填到真实规模的其余语言。
final List<TtsVoice> _voices = <TtsVoice>[
  _v('ja-JP-NanamiNeural', '七海', 'ja-JP', 'Female'),
  _v(
    'ja-JP-Nanami:DragonHDLatestNeural',
    'Nanami Dragon HD Latest',
    'ja-JP',
    'Female',
  ),
  _v('ja-JP-KeitaNeural', '圭太', 'ja-JP', 'Male'),
  _v('ja-JP-MasaruMultilingualNeural', '勝 多言語', 'ja-JP', 'Male'),
  _v('cs-CZ-VlastaNeural', 'Vlasta', 'cs-CZ', 'Female'),
  _v('cs-CZ-Grant:MAI-Voice-2.1', 'Grant MAI-Voice-2.1', 'cs-CZ', 'Male'),
  _v('en-US-AriaNeural', 'Aria', 'en-US', 'Female'),
  for (final String n in <String>['Ava', 'Emma', 'Jenny', 'Tessa', 'Nova'])
    _v(
      'en-US-$n:DragonHDLatestNeural',
      '$n Dragon HD Latest',
      'en-US',
      'Female',
    ),
  for (final String n in <String>['Andrew', 'Brian', 'Davis', 'Tyler'])
    _v('en-US-$n:DragonHDLatestNeural', '$n Dragon HD Latest', 'en-US', 'Male'),
  for (int i = 0; i < 1000; i++)
    _v('en-GB-V${i}xNeural', 'V${i}x', 'en-GB', i.isEven ? 'Female' : 'Male'),
];

void main() {
  setUp(() => LocaleSettings.setLocaleRaw('en'));

  group('catalog', () {
    test('microsoft ids split into person and model', () {
      ({String person, String model})? parse(String id, String locale) =>
          parseMicrosoftVoiceId(id, locale);
      expect(parse('en-US-AvaNeural', 'en-US'), (person: 'Ava', model: ''));
      expect(parse('en-US-Ava:DragonHDOmniV2Neural', 'en-US'), (
        person: 'Ava',
        model: 'Dragon HD Omni V2',
      ));
      expect(parse('en-US-AshTurboMultilingualNeural', 'en-US'), (
        person: 'Ash',
        model: 'Turbo Multilingual',
      ));
      expect(parse('zh-CN-Bo:MAI-Voice-2.1-Flash', 'zh-CN'), (
        person: 'Bo',
        model: 'MAI-Voice-2.1-Flash',
      ));
      // id 前缀不是 Locale 的（多人对话声音）。
      expect(parse('en-Multitalker:DragonHDLatestNeural', 'en-US'), (
        person: 'Multitalker',
        model: 'Dragon HD',
      ));
      expect(parse('en-US-Chirp3-HD-Achernar', 'en-US'), isNull);
      // 别家带冒号的 id 不是「人:模型」。
      expect(parse('model:alex', ''), isNull);
      expect(parse('model:alex', 'en-US'), isNull);
    });

    test('ids with a colon from other services stay separate people', () {
      final TtsVoiceCatalog catalog = TtsVoiceCatalog(<TtsVoice>[
        _v('model:alex', 'model:alex', '', 'Male'),
        _v('model:anna', 'model:anna', '', 'Male'),
      ], uiTag: 'en');
      expect(catalog.people.map((TtsVoicePerson p) => p.name), <String>[
        'model:alex',
        'model:anna',
      ]);
    });

    test('voices without a language are a language group of their own', () {
      final TtsVoiceCatalog catalog = TtsVoiceCatalog(<TtsVoice>[
        _v('x1', 'Mystery', '', 'Female'),
        ..._voices,
      ], uiTag: 'en');
      expect(catalog.languages, <String>['cs', 'en', 'ja', '']);
    });

    test('one person per row, local name first, HD default unless billed', () {
      final TtsVoiceCatalog catalog = TtsVoiceCatalog(_voices, uiTag: 'zh-CN');
      final TtsVoicePerson nanami = catalog.personOf('ja-JP-NanamiNeural')!;
      expect((nanami.name, nanami.alias), ('七海', 'Nanami'));
      expect(nanami.variants, hasLength(2));
      expect(nanami.key, 'ja-JP-Nanami:DragonHDLatestNeural');
      expect(catalog.personOf('ja-JP-MasaruMultilingualNeural')!.name, '勝');
      final TtsVoicePerson accented = TtsVoiceCatalog(<TtsVoice>[
        _v('cs-CZ-AntoninNeural', 'Antonín', 'cs-CZ', 'Male'),
      ], uiTag: 'en').people.single;
      expect((accented.name, accented.alias), ('Antonín', ''));
      expect(
        TtsVoiceCatalog(
          _voices,
          uiTag: 'zh-CN',
          preferHighDefinition: false,
        ).personOf('ja-JP-NanamiNeural')!.key,
        'ja-JP-NanamiNeural',
      );
    });

    test('search knows languages by UI, native and English names', () {
      final TtsVoiceCatalog catalog = TtsVoiceCatalog(_voices, uiTag: 'zh-CN');
      for (final String query in <String>['捷克', 'čeština', 'czech', 'cs-CZ']) {
        expect(
          catalog.search(query).map((TtsVoicePerson p) => p.name),
          <String>['Vlasta', 'Grant'],
          reason: query,
        );
      }
      expect(catalog.search('捷克 grant').single.name, 'Grant');
    });

    test('recommendations: language default first, then HD by gender', () {
      final TtsVoiceCatalog catalog = TtsVoiceCatalog(_voices, uiTag: 'en');
      List<String> names(String language) => recommendedTtsVoices(
        <TtsVoicePerson>[
          for (final TtsVoicePerson p in catalog.people)
            if (p.language == language) p,
        ],
        defaultVoiceId: EdgeTtsDescriptor.defaultVoiceForLanguage(language),
      ).map((TtsVoicePerson p) => p.name).toList();
      expect(names('en'), <String>[
        'Aria',
        'Ava',
        'Andrew',
        'Emma',
        'Brian',
        'Jenny',
      ]);
      expect(names('ja'), isEmpty);
    });
  });

  for (final bool glass in <bool>[false, true]) {
    group(glass ? 'Apple' : 'M3E', () {
      late ValueNotifier<Object?> active;
      late List<String> played;
      late Future<String?> result;

      Finder key(String value) => find.byKey(ValueKey<String>(value));

      Future<void> open(
        WidgetTester tester,
        Size size, {
        List<TtsVoice>? voices,
        String current = 'ja-JP-NanamiNeural',
      }) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        active = ValueNotifier<Object?>(null);
        addTearDown(active.dispose);
        played = <String>[];
        late BuildContext host;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              extensions: <ThemeExtension<dynamic>>[
                FushiGlassTheme(FushiGlassMaterial.off, glassDesign: glass),
              ],
            ),
            home: Scaffold(
              body: Builder(
                builder: (BuildContext context) {
                  host = context;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        );
        result = showTtsVoicePicker(
          context: host,
          title: 'Voice',
          catalog: TtsVoiceCatalog(voices ?? _voices, uiTag: 'en'),
          current: current,
          commonLanguages: const <String>['ja', 'en'],
          defaultVoiceFor: EdgeTtsDescriptor.defaultVoiceForLanguage,
          preview: (
            active: active,
            play: (String id) {
              played.add(id);
              active.value = id;
            },
            stop: () => active.value = null,
          ),
        );
        await tester.pumpAndSettle();
      }

      testWidgets('opens on the current language; tap auditions, use picks', (
        WidgetTester tester,
      ) async {
        await open(tester, const Size(1280, 800));
        expect(key('tts-picker-person-ja-JP-KeitaNeural'), findsOne);
        expect(find.text('Aria'), findsNothing);

        await tester.tap(key('tts-picker-person-ja-JP-KeitaNeural'));
        await tester.pumpAndSettle();
        expect(played, <String>['ja-JP-KeitaNeural']);
        expect(key('tts-picker-use'), findsOne, reason: 'stays open');
        // 再点一次停。
        await tester.tap(key('tts-picker-person-ja-JP-KeitaNeural'));
        await tester.pump();
        expect(active.value, isNull);

        await tester.tap(key('tts-picker-use'));
        await tester.pumpAndSettle();
        expect(await result, 'ja-JP-KeitaNeural');
      });

      testWidgets('switches the model version of the chosen person', (
        WidgetTester tester,
      ) async {
        await open(tester, const Size(1280, 800));
        await tester.tap(
          key('tts-picker-variant-ja-JP-Nanami:DragonHDLatestNeural'),
        );
        await tester.pumpAndSettle();
        expect(played, <String>['ja-JP-Nanami:DragonHDLatestNeural']);
        await tester.tap(key('tts-picker-use'));
        await tester.pumpAndSettle();
        expect(await result, 'ja-JP-Nanami:DragonHDLatestNeural');
      });

      testWidgets('language pane, search and lazy rows', (
        WidgetTester tester,
      ) async {
        await open(tester, const Size(1280, 800));
        await tester.tap(key('tts-picker-language-en'));
        await tester.pumpAndSettle();
        expect(find.text(t.audiobook_tts_voice_picker_recommended), findsOne);
        // 一千多人只建看得见的行。
        expect(
          find.byType(FushiListItem, skipOffstage: false).evaluate().length,
          lessThan(60),
        );
        await tester.tap(key('tts-picker-region-US'));
        await tester.pumpAndSettle();
        expect(find.textContaining('United Kingdom ·'), findsNothing);

        await tester.enterText(find.byType(EditableText), 'czech');
        await tester.pumpAndSettle();
        expect(key('tts-picker-person-cs-CZ-VlastaNeural'), findsOne);
        expect(key('tts-picker-language-cs'), findsOne);
        expect(key('tts-picker-language-ja'), findsNothing);
        await tester.enterText(find.byType(EditableText), 'zzzz');
        await tester.pumpAndSettle();
        expect(key('tts-picker-empty'), findsOne);
      });

      testWidgets('voices without a language can be browsed and searched', (
        WidgetTester tester,
      ) async {
        final List<TtsVoice> mixed = <TtsVoice>[
          _v('own-1', 'Mystery', '', 'Female'),
          _v('own-2', 'Enigma', '', 'Male'),
          ..._voices.take(8),
        ];
        final Finder noLanguage = find.text(
          t.audiobook_tts_voice_picker_no_language,
        );
        // 当前声音没有语言标签：停在「未标明语言」，并标出当前声音。
        await open(
          tester,
          const Size(1280, 800),
          voices: mixed,
          current: 'own-1',
        );
        expect(find.text(t.audiobook_tts_voice_picker_current), findsOne);
        expect(key('tts-picker-person-own-1'), findsOne);
        expect(key('tts-picker-person-own-2'), findsOne);
        expect(key('tts-picker-person-ja-JP-KeitaNeural'), findsNothing);
        expect(noLanguage, findsOne);

        // 从别的语言也能点回来。
        await tester.tap(key('tts-picker-language-ja'));
        await tester.pumpAndSettle();
        expect(key('tts-picker-person-own-2'), findsNothing);
        await tester.tap(key('tts-picker-language-'));
        await tester.pumpAndSettle();
        expect(key('tts-picker-person-own-2'), findsOne);

        // 搜索结果的小标题也有名字：语言栏一处、列表里一处。
        await tester.enterText(find.byType(EditableText), 'mystery');
        await tester.pumpAndSettle();
        expect(key('tts-picker-person-own-1'), findsOne);
        expect(noLanguage, findsNWidgets(2));
      });

      testWidgets('narrow: language is a page of its own', (
        WidgetTester tester,
      ) async {
        await open(tester, const Size(390, 780));
        expect(key('tts-picker-languages'), findsNothing);
        await tester.tap(key('tts-picker-language-button'));
        await tester.pumpAndSettle();
        await tester.tap(key('tts-picker-language-cs'));
        await tester.pumpAndSettle();
        expect(key('tts-picker-person-cs-CZ-VlastaNeural'), findsOne);
        expect(tester.takeException(), isNull);
      });
    });
  }
}
