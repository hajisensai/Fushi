import 'dart:convert';
import 'dart:io';

import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:test/test.dart';

/// 卡型（`card_type.dart`）作为制卡选项：开关字段按角色认（Lapis / Fushi 卡片 / Kiku 的
/// `Is…Card`、Senren 的 `sentenceCard` / `audioCard`），设置卡型与制卡按钮卡型经唯一的
/// [MiningRequestOverrides.effectiveMapping] 叠到映射上，Anki 后端经 [AnkiSettings.forRequest]。
void main() {
  /// Kiku 模板（fixture）里 `data-field` 引用的普通字段名（不含 `furigana:` 等过滤器前缀）。
  List<String> kikuFields() {
    final Set<String> names = <String>{};
    final RegExp re = RegExp(r'data-field="([A-Za-z]+)"');
    for (final FileSystemEntity f in Directory(
      'test/fixtures/kiku',
    ).listSync()) {
      if (f is! File || !f.path.endsWith('.html')) continue;
      for (final RegExpMatch m in re.allMatches(f.readAsStringSync())) {
        names.add(m.group(1)!);
      }
    }
    return names.toList()..sort();
  }

  const List<String> senrenFields = <String>[
    'word',
    'reading',
    'sentence',
    'selectionText',
    'definition',
    'wordAudio',
    'sentenceAudio',
    'picture',
    'glossary',
    'pitchPositions',
    'pitchCategories',
    'frequencies',
    'freqSort',
    'miscInfo',
    'sentenceCard',
    'audioCard',
    'notes',
    'hint',
  ];
  const List<String> basicFields = <String>['Front', 'Back'];

  const Map<FushiFieldRole, String> lapisSwitches = <FushiFieldRole, String>{
    FushiFieldRole.isSentenceCard: 'IsSentenceCard',
    FushiFieldRole.isWordAndSentenceCard: 'IsWordAndSentenceCard',
    FushiFieldRole.isClickCard: 'IsClickCard',
    FushiFieldRole.isAudioCard: 'IsAudioCard',
  };

  /// Lapis 系模板（Lapis、Kiku）支持的卡型：挖空卡只有 Fushi 卡片有开关。
  final List<CardType> lapisTypes = <CardType>[
    for (final CardType t in CardType.values)
      if (t != CardType.cloze) t,
  ];

  group('CardType wire', () {
    test('wire names are frozen and parse back (also Dart names)', () {
      expect(
        <String>[for (final CardType t in CardType.values) t.wire],
        <String>[
          'word',
          'sentence',
          'word-and-sentence',
          'click',
          'audio',
          'cloze',
        ],
      );
      for (final CardType t in CardType.values) {
        expect(CardType.tryParse(t.wire), t);
        expect(CardType.tryParse(t.name), t);
      }
      expect(CardType.tryParse(null), isNull);
      expect(CardType.tryParse('Audio'), isNull);
      expect(CardType.tryParse(''), isNull);
    });
  });

  group('CardTypeSwitches.of', () {
    test('Lapis fields: the four Lapis switches, no cloze', () {
      final CardTypeSwitches s = CardTypeSwitches.of(LapisNoteType.fields);
      expect(s.fieldOf, lapisSwitches);
      expect(s.supported, lapisTypes);
      expect(s.supports(CardType.cloze), isFalse);
      expect(s.valuesFor(CardType.cloze), isNull);
    });

    test('Fushi card fields: the four Lapis switches + IsClozeCard', () {
      final CardTypeSwitches s = CardTypeSwitches.of(FushiCardNoteType.fields);
      expect(s.fieldOf, <FushiFieldRole, String>{
        ...lapisSwitches,
        FushiFieldRole.isClozeCard: 'IsClozeCard',
      });
      expect(s.supported, CardType.values);
      expect(s.supports(CardType.cloze), isTrue);
    });

    test('Kiku (fixture template fields) uses the Lapis switch names', () {
      final List<String> fields = kikuFields();
      expect(fields, contains('IsAudioCard'), reason: 'fixture read');
      final CardTypeSwitches s = CardTypeSwitches.of(fields);
      expect(s.fieldOf, lapisSwitches);
      expect(s.supported, lapisTypes);
    });

    test('Senren: sentence + audio only (no click, no word+sentence)', () {
      final CardTypeSwitches s = CardTypeSwitches.of(senrenFields);
      expect(s.fieldOf, <FushiFieldRole, String>{
        FushiFieldRole.isSentenceCard: 'sentenceCard',
        FushiFieldRole.isAudioCard: 'audioCard',
      });
      expect(s.supported, <CardType>[
        CardType.word,
        CardType.sentence,
        CardType.audio,
      ]);
      expect(s.supports(CardType.click), isFalse);
      expect(s.supports(CardType.wordAndSentence), isFalse);
      expect(s.supports(CardType.cloze), isFalse);
    });

    test('Basic type: no switches, supports nothing (not even word)', () {
      final CardTypeSwitches s = CardTypeSwitches.of(basicFields);
      expect(s.isEmpty, isTrue);
      expect(s.supported, isEmpty);
      for (final CardType t in CardType.values) {
        expect(s.supports(t), isFalse, reason: t.name);
        expect(s.valuesFor(t), isNull, reason: t.name);
      }
    });

    test('non-switch fields named like a role are not switches', () {
      // `Term` 是单词角色：卡型开关消费方认它的角色，但不是开关。
      expect(CardTypeSwitches.of(<String>['Term', 'Sentence']).isEmpty, isTrue);
    });
  });

  group('valuesFor / typeOf', () {
    final CardTypeSwitches lapis = CardTypeSwitches.of(LapisNoteType.fields);
    final CardTypeSwitches senren = CardTypeSwitches.of(senrenFields);
    final CardTypeSwitches fushi = CardTypeSwitches.of(
      FushiCardNoteType.fields,
    );

    test('turns the chosen switch on and all others off', () {
      expect(lapis.valuesFor(CardType.audio), <String, String>{
        'IsSentenceCard': '',
        'IsWordAndSentenceCard': '',
        'IsClickCard': '',
        'IsAudioCard': 'x',
      });
      expect(lapis.valuesFor(CardType.word), <String, String>{
        'IsSentenceCard': '',
        'IsWordAndSentenceCard': '',
        'IsClickCard': '',
        'IsAudioCard': '',
      });
      expect(senren.valuesFor(CardType.audio), <String, String>{
        'sentenceCard': '',
        'audioCard': 'x',
      });
      expect(senren.valuesFor(CardType.click), isNull);
      expect(fushi.valuesFor(CardType.cloze), <String, String>{
        'IsWordAndSentenceCard': '',
        'IsClickCard': '',
        'IsSentenceCard': '',
        'IsAudioCard': '',
        'IsClozeCard': 'x',
      });
      // 设成别的卡型时挖空开关也关掉。
      expect(fushi.valuesFor(CardType.audio)!['IsClozeCard'], '');
    });

    test('typeOf round-trips valuesFor for every supported type', () {
      for (final CardTypeSwitches s in <CardTypeSwitches>[
        lapis,
        senren,
        fushi,
      ]) {
        for (final CardType t in s.supported) {
          expect(s.typeOf(s.valuesFor(t)!), t, reason: t.name);
        }
      }
    });

    test('typeOf: Lapis precedence, blank counts as off', () {
      expect(
        lapis.typeOf(<String, String>{
          'IsAudioCard': 'x',
          'IsSentenceCard': 'x',
        }),
        CardType.sentence,
      );
      expect(
        lapis.typeOf(<String, String>{
          'IsWordAndSentenceCard': 'x',
          'IsClickCard': 'x',
        }),
        CardType.wordAndSentence,
      );
      expect(
        lapis.typeOf(<String, String>{'IsAudioCard': '  '}),
        CardType.word,
      );
      expect(lapis.typeOf(const <String, String>{}), CardType.word);
      expect(
        fushi.typeOf(<String, String>{'IsClozeCard': 'x'}),
        CardType.cloze,
      );
      // 挖空排在 Lapis 的四个开关之后。
      expect(
        fushi.typeOf(<String, String>{'IsClozeCard': 'x', 'IsAudioCard': 'x'}),
        CardType.audio,
      );
      expect(fushi.typeOf(<String, String>{'IsClozeCard': ' '}), CardType.word);
    });

    test('template family is read off the switch spelling', () {
      expect(lapis.family, CardTypeTemplateFamily.lapis);
      expect(senren.family, CardTypeTemplateFamily.senren);
      expect(
        CardTypeSwitches.of(const <String>['Front', 'Back']).family,
        CardTypeTemplateFamily.lapis,
      );
      // Every family only ranks real switch roles, and Lapis ranks all of them.
      for (final CardTypeTemplateFamily f in CardTypeTemplateFamily.values) {
        expect(kCardTypeSwitchRoles, containsAll(f.precedence), reason: f.name);
        expect(f.precedence.toSet().length, f.precedence.length);
      }
      expect(
        CardTypeTemplateFamily.lapis.precedence.toSet(),
        kCardTypeSwitchRoles.toSet(),
      );
      // A family must rank every switch its note types can carry, or typeOf
      // would read an open switch as a word card.
      expect(
        senren.fieldOf.keys.toSet(),
        CardTypeTemplateFamily.senren.precedence.toSet(),
      );
    });

    test('typeOf: Senren precedence (audio wins over sentence)', () {
      // Senren's front template checks {{#audioCard}} first and nests
      // sentenceCard inside {{^audioCard}}.
      expect(
        senren.typeOf(<String, String>{'audioCard': 'x', 'sentenceCard': 'x'}),
        CardType.audio,
      );
      expect(
        senren.typeOf(<String, String>{'sentenceCard': 'x'}),
        CardType.sentence,
      );
      expect(
        senren.typeOf(<String, String>{'audioCard': ' ', 'sentenceCard': ''}),
        CardType.word,
      );
    });
  });

  group('applyCardType', () {
    test('adds switch keys missing from the mapping', () {
      final Map<String, String> out = applyCardType(
        <String, String>{'Expression': '{expression}'},
        CardType.audio,
        fieldNameOfKey: <String, String>{
          for (final String f in LapisNoteType.fields) f: f,
        },
      );
      expect(out['Expression'], '{expression}');
      expect(out['IsAudioCard'], 'x');
      expect(out['IsSentenceCard'], '');
      expect(out['IsWordAndSentenceCard'], '');
      expect(out['IsClickCard'], '');
    });

    test('keys are mapping keys (fieldId) mapped to field names', () {
      final Map<String, String> out = applyCardType(
        <String, String>{'f1': '{expression}', 'f2': 'x'},
        CardType.sentence,
        fieldNameOfKey: <String, String>{
          'f1': 'word',
          'f2': 'audioCard',
          'f3': 'sentenceCard',
        },
      );
      expect(out, <String, String>{'f1': '{expression}', 'f2': '', 'f3': 'x'});
    });

    test('unsupported type or null leaves the mapping unchanged', () {
      final Map<String, String> m = <String, String>{'sentenceCard': 'x'};
      final Map<String, String> names = <String, String>{
        for (final String f in senrenFields) f: f,
      };
      expect(applyCardType(m, CardType.click, fieldNameOfKey: names), same(m));
      expect(applyCardType(m, null, fieldNameOfKey: names), same(m));
      final Map<String, String> basic = <String, String>{'Front': 'a'};
      expect(
        applyCardType(
          basic,
          CardType.word,
          fieldNameOfKey: <String, String>{'Front': 'Front', 'Back': 'Back'},
        ),
        same(basic),
      );
    });
  });

  group('MiningRequestOverrides.effectiveMapping precedence', () {
    final Map<String, String> names = <String, String>{
      for (final String f in LapisNoteType.fields) f: f,
    };
    // 映射：出厂 Lapis（单词 + 例句开）。
    final Map<String, String> base = LapisNoteType.defaultFieldMappings;
    CardType typeOf(Map<String, String> m) =>
        CardTypeSwitches.of(LapisNoteType.fields).typeOf(m);

    test('mapping only', () {
      final Map<String, String> m = MiningRequestOverrides.effectiveMapping(
        base,
        overrides: null,
        settingsCardType: null,
        fieldNameOfKey: names,
      );
      expect(m, base);
      expect(typeOf(m), CardType.wordAndSentence);
    });

    test('settings card type beats the mapping', () {
      expect(
        typeOf(
          MiningRequestOverrides.effectiveMapping(
            base,
            overrides: null,
            settingsCardType: CardType.click,
            fieldNameOfKey: names,
          ),
        ),
        CardType.click,
      );
    });

    test('button field template beats the settings card type', () {
      final Map<String, String> m = MiningRequestOverrides.effectiveMapping(
        base,
        overrides: const MiningRequestOverrides(
          fieldTemplates: <String, String>{'IsClickCard': ''},
        ),
        settingsCardType: CardType.click,
        fieldNameOfKey: names,
      );
      expect(m['IsClickCard'], '');
      expect(typeOf(m), CardType.word);
    });

    test('button card type beats the button template and settings', () {
      final Map<String, String> m = MiningRequestOverrides.effectiveMapping(
        base,
        overrides: const MiningRequestOverrides(
          cardType: CardType.audio,
          fieldTemplates: <String, String>{
            'IsSentenceCard': 'x',
            'Expression': '{reading}',
          },
        ),
        settingsCardType: CardType.click,
        fieldNameOfKey: names,
      );
      expect(typeOf(m), CardType.audio);
      expect(m['IsSentenceCard'], '');
      expect(m['IsClickCard'], '');
      expect(m['Expression'], '{reading}', reason: 'templates still apply');
    });

    test('hand-written switch templates define the button card type: other '
        'switches are turned off, also against the settings card type', () {
      final Map<String, String> m = MiningRequestOverrides.effectiveMapping(
        base,
        overrides: const MiningRequestOverrides(
          fieldTemplates: <String, String>{'IsAudioCard': 'x'},
        ),
        settingsCardType: CardType.sentence,
        fieldNameOfKey: names,
      );
      expect(typeOf(m), CardType.audio);
      expect(m['IsSentenceCard'], '');
      expect(m['IsWordAndSentenceCard'], '');
    });

    test('hand-written switch reaches a switch missing from a built-in '
        'fixed mapping', () {
      // 内置类型的出厂映射里没有 IsAudioCard：只替换已有键时手写的开关够不着。
      final Map<String, String> fixed = <String, String>{
        'Expression': '{expression}',
        'IsWordAndSentenceCard': 'x',
      };
      final Map<String, String> m = MiningRequestOverrides.effectiveMapping(
        fixed,
        overrides: const MiningRequestOverrides(
          fieldTemplates: <String, String>{
            'IsAudioCard': 'x',
            'IsWordAndSentenceCard': '',
          },
        ),
        settingsCardType: null,
        fieldNameOfKey: names,
      );
      expect(m['IsAudioCard'], 'x');
      expect(m['IsWordAndSentenceCard'], '');
      expect(typeOf(m), CardType.audio);
    });
  });

  group('AnkiSettings.cardType JSON', () {
    test('round-trips every card type and null', () {
      for (final CardType? t in <CardType?>[null, ...CardType.values]) {
        final AnkiSettings back = AnkiSettings.fromJson(
          jsonDecode(jsonEncode(AnkiSettings(cardType: t).toJson()))
              as Map<String, dynamic>,
        );
        expect(back.cardType, t);
      }
    });

    test('absent or garbage → null (follow the mapping)', () {
      expect(AnkiSettings.fromJson(const <String, dynamic>{}).cardType, isNull);
      expect(
        AnkiSettings.fromJson(const <String, dynamic>{
          'cardType': 'hologram',
        }).cardType,
        isNull,
      );
    });

    test('copyWith keeps, replaces and clears', () {
      const AnkiSettings s = AnkiSettings(cardType: CardType.audio);
      expect(s.copyWith().cardType, CardType.audio);
      expect(s.copyWith(cardType: CardType.click).cardType, CardType.click);
      expect(s.copyWith(clearCardType: true).cardType, isNull);
    });
  });

  group('AnkiSettings.forRequest with card types', () {
    final AnkiNoteType lapis = AnkiNoteType(
      id: 1,
      name: LapisNoteType.modelName,
      fields: LapisNoteType.fields,
    );
    const AnkiNoteType senren = AnkiNoteType(
      id: 2,
      name: SenrenPreset.modelName,
      fields: senrenFields,
    );
    const AnkiNoteType basic = AnkiNoteType(
      id: 3,
      name: 'Basic',
      fields: basicFields,
    );
    AnkiSettings on(
      AnkiNoteType t,
      Map<String, String> mapping, {
      CardType? c,
    }) => AnkiSettings(
      selectedNoteTypeId: t.id,
      selectedNoteTypeName: t.name,
      availableNoteTypes: <AnkiNoteType>[lapis, senren, basic],
      fieldMappings: mapping,
      cardType: c,
    );

    test('no card type, no overrides → same instance', () {
      final AnkiSettings s = on(lapis, LapisNoteType.defaultFieldMappings);
      expect(s.forRequest(null), same(s));
    });

    test('settings card type on Lapis sets the switches', () {
      final AnkiSettings s = on(
        lapis,
        LapisNoteType.defaultFieldMappings,
        c: CardType.audio,
      );
      final Map<String, String> m = s.forRequest(null).fieldMappings;
      expect(m['IsAudioCard'], 'x');
      expect(m['IsWordAndSentenceCard'], '');
      expect(m['IsSentenceCard'], '');
      expect(m['IsClickCard'], '');
      expect(m['Expression'], '{expression}');
    });

    test('settings card type on Senren adds the missing switch keys', () {
      final AnkiSettings s = on(
        senren,
        SenrenPreset.defaultFieldMappings,
        c: CardType.audio,
      );
      final Map<String, String> m = s.forRequest(null).fieldMappings;
      expect(m['audioCard'], 'x');
      expect(m['sentenceCard'], '');
      expect(m['word'], '{expression}');
    });

    test('settings card type on Basic leaves the mapping unchanged', () {
      final Map<String, String> mapping = <String, String>{
        'Front': '{expression}',
        'Back': '{glossary}',
      };
      final AnkiSettings s = on(basic, mapping, c: CardType.audio);
      expect(s.forRequest(null).fieldMappings, mapping);
    });

    test('button card type beats the settings card type', () {
      final AnkiSettings s = on(
        lapis,
        LapisNoteType.defaultFieldMappings,
        c: CardType.click,
      );
      final Map<String, String> m = s
          .forRequest(const MiningRequestOverrides(cardType: CardType.sentence))
          .fieldMappings;
      expect(m['IsSentenceCard'], 'x');
      expect(m['IsClickCard'], '');
    });

    test('note type swap + card type: switches of the target type', () {
      final AnkiSettings s = on(lapis, LapisNoteType.defaultFieldMappings);
      final AnkiSettings r = s.forRequest(
        const MiningRequestOverrides(
          noteTypeName: SenrenPreset.modelName,
          cardType: CardType.audio,
        ),
      );
      expect(r.selectedNoteTypeName, SenrenPreset.modelName);
      expect(r.fieldMappings.keys.toSet(), senrenFields.toSet());
      expect(r.fieldMappings['audioCard'], 'x');
      expect(r.fieldMappings['sentenceCard'], '');
      expect(r.fieldMappings['word'], '{expression}');
      expect(r.fieldMappings.containsKey('IsAudioCard'), isFalse);
    });
  });

  group('AnkiSettings.noteTypeFallbackFor', () {
    final AnkiNoteType lapis = AnkiNoteType(
      id: 1,
      name: LapisNoteType.modelName,
      fields: LapisNoteType.fields,
    );
    const AnkiNoteType senren = AnkiNoteType(
      id: 2,
      name: SenrenPreset.modelName,
      fields: senrenFields,
    );
    final AnkiSettings s = AnkiSettings(
      selectedNoteTypeId: 1,
      selectedNoteTypeName: LapisNoteType.modelName,
      availableNoteTypes: <AnkiNoteType>[lapis, senren],
      fieldMappings: LapisNoteType.defaultFieldMappings,
    );

    test('null when nothing is named, the current type, or a known type', () {
      expect(s.noteTypeFallbackFor(null), isNull);
      expect(
        s.noteTypeFallbackFor(const MiningRequestOverrides(deckName: 'D')),
        isNull,
      );
      expect(
        s.noteTypeFallbackFor(
          const MiningRequestOverrides(noteTypeName: LapisNoteType.modelName),
        ),
        isNull,
      );
      expect(
        s.noteTypeFallbackFor(
          const MiningRequestOverrides(noteTypeName: SenrenPreset.modelName),
        ),
        isNull,
      );
    });

    test('the requested name when forRequest stays on the settings type', () {
      const MiningRequestOverrides o = MiningRequestOverrides(
        noteTypeName: 'Fushi audio',
      );
      expect(s.noteTypeFallbackFor(o), 'Fushi audio');
      expect(s.forRequest(o).selectedNoteTypeName, LapisNoteType.modelName);
    });

    test('note types not fetched yet: the selected name is not a fallback', () {
      const AnkiSettings bare = AnkiSettings(
        selectedNoteTypeId: 1,
        selectedNoteTypeName: 'Lapis',
      );
      expect(
        bare.noteTypeFallbackFor(
          const MiningRequestOverrides(noteTypeName: 'Lapis'),
        ),
        isNull,
      );
      expect(
        bare.noteTypeFallbackFor(
          const MiningRequestOverrides(noteTypeName: 'Other'),
        ),
        'Other',
      );
    });
  });

  group('MiningRequestOverrides.cardType JSON', () {
    test('round-trips through the wire key', () {
      for (final CardType t in CardType.values) {
        final MiningRequestOverrides o = MiningRequestOverrides(cardType: t);
        expect(o.isEmpty, isFalse);
        expect(o.toJson()['cardType'], t.wire);
        final MiningRequestOverrides? back = MiningRequestOverrides.readFrom(
          MiningRequestOverrides.attach(<String, String>{'expression': '猫'}, o),
        );
        expect(back?.cardType, t);
      }
      expect(
        const MiningRequestOverrides().toJson().containsKey('cardType'),
        isFalse,
      );
    });

    test('tolerant parse: unknown / non-string → null, rest kept', () {
      for (final Object? raw in <Object?>['hologram', 3, true, null]) {
        final MiningRequestOverrides o = MiningRequestOverrides.fromJson(
          <String, dynamic>{'cardType': raw, 'noteType': 'Senren'},
        );
        expect(o.cardType, isNull, reason: '$raw');
        expect(o.noteTypeName, 'Senren');
      }
      expect(
        MiningRequestOverrides.fromJson(const <String, dynamic>{
          'cardType': 'wordAndSentence',
        }).cardType,
        CardType.wordAndSentence,
      );
    });

    test('copyWith sets and clears', () {
      const MiningRequestOverrides o = MiningRequestOverrides(
        cardType: CardType.audio,
      );
      expect(o.copyWith().cardType, CardType.audio);
      expect(o.copyWith(clearCardType: true).cardType, isNull);
      expect(o.copyWith(clearCardType: true).isEmpty, isTrue);
    });
  });
}
