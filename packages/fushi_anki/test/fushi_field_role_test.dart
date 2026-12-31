import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:test/test.dart';

/// 字段角色表（[FushiFieldRole]）是 Lapis / Fushi 卡片字段的唯一登记源；这里用字面量钉住
/// 持久化相关的部分（字段名、字段顺序、默认映射的占位符 wire 名），防止改表时悄悄漂移——
/// 存量笔记的字段值、字段 ID 的派生种子、用户映射偏好都按这些字符串。
void main() {
  test('persisted field names and order are frozen', () {
    expect(
      <(String?, String)>[
        for (final FushiFieldRole r in FushiFieldRole.values)
          (r.lapisName, r.fushiCardName),
      ],
      const <(String?, String)>[
        ('Expression', 'Term'),
        ('ExpressionFurigana', 'TermFurigana'),
        ('ExpressionReading', 'TermReading'),
        ('ExpressionAudio', 'TermAudio'),
        ('SelectionText', 'LookupSelection'),
        ('MainDefinition', 'MainDefinition'),
        ('DefinitionPicture', 'DefinitionMedia'),
        ('Sentence', 'Sentence'),
        ('SentenceFurigana', 'SentenceFurigana'),
        ('SentenceAudio', 'SentenceAudio'),
        ('Picture', 'Media'),
        ('Glossary', 'Glossary'),
        ('Hint', 'Hint'),
        ('IsWordAndSentenceCard', 'IsWordAndSentenceCard'),
        ('IsClickCard', 'IsClickCard'),
        ('IsSentenceCard', 'IsSentenceCard'),
        ('IsAudioCard', 'IsAudioCard'),
        ('PitchPosition', 'PitchPosition'),
        ('PitchCategories', 'PitchCategories'),
        ('Frequency', 'Frequency'),
        ('FreqSort', 'FrequencyRank'),
        ('MiscInfo', 'Source'),
        (null, 'SentenceTranslation'),
        (null, 'IsClozeCard'),
        (null, 'IPA'),
      ],
    );
    expect(LapisNoteType.fields.length, 22);
    expect(FushiCardNoteType.fields[23], 'IsClozeCard');
    expect(FushiCardNoteType.fields.last, 'IPA');
  });

  test('default mappings (placeholder wire names) are frozen', () {
    expect(LapisNoteType.defaultFieldMappings, const <String, String>{
      'Expression': '{expression}',
      'ExpressionFurigana': '{furigana-plain}',
      'ExpressionReading': '{reading}',
      'ExpressionAudio': '{audio}',
      'SelectionText': '{popup-selection-html}',
      'MainDefinition': '{glossary-first}',
      'Sentence': '{sentence}',
      'SentenceAudio': '{sentence-audio}',
      'Picture': '{card-image}',
      'Glossary': '{glossary}',
      'IsWordAndSentenceCard': 'x',
      'PitchPosition': '{pitch-accent-positions}',
      'PitchCategories': '{pitch-accent-categories}',
      'Frequency': '{frequencies}',
      'FreqSort': '{frequency-harmonic-rank}',
      'MiscInfo': '{source-link} {clip-timestamp}',
    });
    expect(FushiCardNoteType.defaultFieldMappings, <String, String>{
      for (final MapEntry<String, String> e
          in LapisNoteType.defaultFieldMappings.entries)
        FushiCardFields.canonical(e.key): e.value,
      'IPA': '{phonetic-transcriptions}',
    });
  });

  test('exact field names resolve to their role, unknown names do not', () {
    expect(FushiFieldRole.ofFieldName('Expression'), FushiFieldRole.term);
    expect(FushiFieldRole.ofFieldName('Term'), FushiFieldRole.term);
    expect(FushiFieldRole.ofFieldName('MiscInfo'), FushiFieldRole.source);
    expect(FushiFieldRole.ofFieldName('expression'), isNull);
    expect(FushiFieldRole.ofFieldName('Notes'), isNull);
  });

  test('ambiguous names are declared once and resolved by each consumer', () {
    final FieldRoleMatch pronunciation = fieldRoleOfName(
      'Pronunciation',
      FieldRoleConsumer.noteTypeMapping,
    )!;
    expect(pronunciation.ambiguous, isTrue);
    // 给任意笔记类型猜映射：读音；旧 Lapis 迁移：单词音频。
    expect(
      fieldRoleFor('Pronunciation', FieldRoleConsumer.noteTypeMapping),
      FushiFieldRole.termReading,
    );
    expect(
      fieldRoleFor('Pronunciation', FieldRoleConsumer.lapisMigration),
      FushiFieldRole.termAudio,
    );
    expect(
      fieldRoleFor('Meaning', FieldRoleConsumer.noteTypeMapping),
      FushiFieldRole.glossary,
    );
    expect(
      fieldRoleFor('Meaning', FieldRoleConsumer.lapisMigration),
      FushiFieldRole.mainDefinition,
    );
    // 没有取向的歧义宁可不认。
    expect(
      fieldRoleOfName(
        'Meaning',
        FieldRoleConsumer.noteTypeMapping,
      )!.pick(FieldRolePreference.none),
      isNull,
    );
    expect(
      fieldRoleFor('Misc Info', FieldRoleConsumer.noteTypeMapping),
      FushiFieldRole.source,
    );
    for (final FieldRoleConsumer c in FieldRoleConsumer.values) {
      expect(fieldRoleOfName('Notes', c), isNull, reason: c.name);
    }
  });

  test('each consumer only recognizes the names registered for it', () {
    // `misc` 只有旧 Lapis 迁移认；猜映射与复习猜映射都不认。
    expect(
      fieldRoleFor('Misc', FieldRoleConsumer.lapisMigration),
      FushiFieldRole.source,
    );
    expect(fieldRoleFor('Misc', FieldRoleConsumer.noteTypeMapping), isNull);
    expect(fieldRoleFor('Misc', FieldRoleConsumer.reviewMiningGuess), isNull);
    // 猜映射不整体认角色自己的字段名。
    expect(
      fieldRoleFor('TermReading', FieldRoleConsumer.noteTypeMapping),
      isNull,
    );
    expect(
      fieldRoleFor('TermReading', FieldRoleConsumer.reviewMiningGuess),
      FushiFieldRole.termReading,
    );
    for (final FieldRoleConsumer c in FieldRoleConsumer.values) {
      expect(fieldRoleRecognizedNames(c), isNotEmpty, reason: c.name);
    }
  });

  test('note type default mappings are projected from field roles', () {
    const AnkiNoteType type = AnkiNoteType(
      id: 1,
      name: 'Custom',
      fields: <String>['Word', 'Pronunciation', 'Meaning', 'Audio', 'Source'],
    );
    expect(noteTypeDefaultMappings(type), <String, String>{
      'Word': '{expression}',
      'Pronunciation': '{reading}',
      'Meaning': '{glossary}',
      'Audio': '{audio}',
      'Source': '{source-link} {clip-timestamp}',
    });
  });

  test('placeholder wire names are frozen (user mappings store them)', () {
    expect(AnkiHandlebarOptions.coreOptions, const <String>[
      '-',
      '{expression}',
      '{reading}',
      '{furigana-plain}',
      '{audio}',
      '{glossary}',
      '{glossary-first}',
      '{glossary-first-2}',
      '{glossary-first-3}',
      '{selected-glossary}',
      '{popup-selection-text}',
      '{popup-selection-html}',
      '{sentence}',
      '{sentence-furigana}',
      '{sentence-reading}',
      '{cue-sentence}',
      '{primary-subtitle}',
      '{secondary-subtitle}',
      '{frequencies}',
      '{frequency-harmonic-rank}',
      '{pitch-accent-positions}',
      '{pitch-accent-positions-inline}',
      '{pitch-accent-categories}',
      '{phonetic-transcriptions}',
      '{document-title}',
      '{source-link}',
      '{url}',
      '{url-plain}',
      '{clip-timestamp}',
      '{subtitle-timings}',
      '{card-image}',
      '{card-video}',
      '{book-cover}',
      '{video-clip}',
      '{sentence-audio}',
    ]);
    expect(AnkiHandlebarOptions.deprecatedAliases, <String>{
      '{book-cover}',
      '{video-clip}',
    });
    // 每个内置字段的默认映射都是登记过的占位符（或卡型开关的 'x'）。
    for (final FushiFieldRole r in FushiFieldRole.values) {
      final FushiFieldDefault? d = r.defaultValue;
      if (d == null) continue;
      expect(
        d.wire,
        d.isFlag
            ? 'x'
            : d.handlebars.map((AnkiHandlebar h) => h.wire).join(' '),
        reason: r.name,
      );
    }
    expect(FushiFieldRole.source.defaultMapping, kFushiSourceDefaultMapping);
    for (final FushiFieldRole r in <FushiFieldRole>[
      FushiFieldRole.isWordAndSentenceCard,
    ]) {
      expect(r.defaultValue, same(FushiFieldDefault.flagOn), reason: r.name);
    }
  });
}
