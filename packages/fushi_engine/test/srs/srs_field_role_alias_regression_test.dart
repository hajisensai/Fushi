import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:test/test.dart';

/// 字段角色启发表合一（架构重构 K5）的回归钉：合并前四张已发布的表——「任意笔记类型 → 默认
/// 占位符」（`note_type_default_mappings.dart` 的 `_aliasMarkers`）、「旧 Lapis 变体字段 → Lapis
/// 字段」（`kSrsLapisFieldAliases`）、「复习制卡按字段名猜内容槽」（`srs_miner.dart` 的
/// `_fieldNameSynonyms` + Lapis / Fushi 卡片同名字段）、「复习模板预设找释义 / 单词音频字段」
/// （`srs_template_presets.dart` 的 `_kMeaningNames` / `_kTermAudioNames`）——经唯一的
/// [fieldRoleFor] 按各自的消费方投影。
///
/// **封闭集合**：每个消费方认得出的全部名字（[fieldRoleRecognizedNames]）投影出的完整表必须与
/// 合并前那张表**相等**——旧表里的每一条结论不变，旧表没有的名字照样认不出。要给某个消费方
/// 扩域，必须改这里的期望（并先上拍板台）。
///
/// 名字归一四个消费方共用 [normalizeFieldRoleName]（合并前猜映射只去掉空白 / 下划线 / 连字符，
/// 现在也去掉 `.` `:` `/` 括号等分隔符；只影响带这些符号的写法，不新增任何名字）。
void main() {
  /// [consumer] 认得出的每个名字 → [project] 的结果（null 的不进表）。
  Map<String, String> projection(
    FieldRoleConsumer consumer,
    String? Function(String name) project,
  ) => <String, String>{
    for (final String n in fieldRoleRecognizedNames(consumer))
      if (project(n) case final String v) n: v,
  };

  /// 角色自己的字段名（归一后）→ [value]。
  Map<String, String> ownNames(
    String? Function(FushiFieldRole role) value,
  ) => <String, String>{
    for (final FushiFieldRole r in FushiFieldRole.values) ...<String, String>{
      if (value(r) case final String v) ...<String, String>{
        normalizeFieldRoleName(r.fushiCardName): v,
        if (r.lapisName != null) normalizeFieldRoleName(r.lapisName!): v,
      },
    },
  };

  test('default-mapping guesses are exactly the legacy table', () {
    expect(
      projection(
        FieldRoleConsumer.noteTypeMapping,
        (String n) =>
            fieldRoleFor(n, FieldRoleConsumer.noteTypeMapping)?.defaultMapping,
      ),
      _legacyMappingAliases,
    );
    // 旧表没有的名字认不出（审查发现的扩域样本）。
    for (final String name in <String>[
      'Pitch',
      '音调',
      'アクセント',
      '中文',
      '翻译',
      '文',
      'kanji',
      '背面',
      '表面',
      'misc',
      'selection',
      'TermReading',
    ]) {
      expect(
        fieldRoleFor(name, FieldRoleConsumer.noteTypeMapping),
        isNull,
        reason: name,
      );
    }
  });

  test('Lapis-migration slots are exactly the legacy table', () {
    expect(
      projection(
        FieldRoleConsumer.lapisMigration,
        (String n) =>
            fieldRoleFor(n, FieldRoleConsumer.lapisMigration)?.fushiCardName,
      ),
      <String, String>{
        ...ownNames((FushiFieldRole r) => r.fushiCardName),
        for (final MapEntry<String, String> e
            in _legacyMigrationAliases.entries)
          e.key: FushiCardFields.canonical(e.value),
      },
    );
    for (final String name in <String>[
      'front',
      'back',
      'kanji',
      'headword',
      'hiragana',
      'pinyin',
      'sound',
      '意思',
      '背面',
      '文',
      '뜻',
      '의미',
      '出處',
      'translation',
      'English',
      'notes',
      'extra',
    ]) {
      expect(
        fieldRoleFor(name, FieldRoleConsumer.lapisMigration),
        isNull,
        reason: name,
      );
    }
  });

  test('review-mining guesses are exactly the legacy table', () {
    expect(
      projection(FieldRoleConsumer.reviewMiningGuess, srsGuessFieldMapping),
      <String, String>{
        ...ownNames((FushiFieldRole r) => r.defaultMapping),
        ..._legacySrsGuessSynonyms,
      },
    );
  });

  test('card-type switch names are exactly the four switches + Senren', () {
    // 卡型开关消费方（card_type.dart 的 CardTypeSwitches）认出的开关：四个角色自己的字段名
    // （Lapis / Fushi 卡片 / Kiku 同名）+ Senren 的 camelCase 开关。别的名字不是开关。
    const Set<FushiFieldRole> switches = <FushiFieldRole>{
      FushiFieldRole.isSentenceCard,
      FushiFieldRole.isWordAndSentenceCard,
      FushiFieldRole.isClickCard,
      FushiFieldRole.isAudioCard,
    };
    expect(
      projection(FieldRoleConsumer.cardTypeSwitch, (String n) {
        final FushiFieldRole? r = fieldRoleFor(
          n,
          FieldRoleConsumer.cardTypeSwitch,
        );
        return switches.contains(r) ? r!.name : null;
      }),
      <String, String>{
        'issentencecard': FushiFieldRole.isSentenceCard.name,
        'iswordandsentencecard': FushiFieldRole.isWordAndSentenceCard.name,
        'isclickcard': FushiFieldRole.isClickCard.name,
        'isaudiocard': FushiFieldRole.isAudioCard.name,
        'sentencecard': FushiFieldRole.isSentenceCard.name,
        'audiocard': FushiFieldRole.isAudioCard.name,
      },
    );
  });

  test('Senren switch aliases belong to the card-type consumer only', () {
    for (final FieldRoleConsumer c in FieldRoleConsumer.values) {
      if (c == FieldRoleConsumer.cardTypeSwitch) continue;
      for (final String n in <String>['sentenceCard', 'audioCard']) {
        expect(fieldRoleFor(n, c), isNull, reason: '${c.name} $n');
      }
    }
  });

  test('template-preset names are exactly the legacy lists', () {
    // 模板预设只消费释义三角色与单词音频；其余角色的同名字段它不用。
    const Set<FushiFieldRole> used = <FushiFieldRole>{
      FushiFieldRole.mainDefinition,
      FushiFieldRole.glossary,
      FushiFieldRole.lookupSelection,
      FushiFieldRole.termAudio,
    };
    expect(
      projection(FieldRoleConsumer.templatePreset, (String n) {
        final FushiFieldRole? r = fieldRoleFor(
          n,
          FieldRoleConsumer.templatePreset,
        );
        return used.contains(r) ? r!.name : null;
      }),
      <String, String>{
        // 合表前的 _kMeaningNames：MainDefinition, Glossary, Meaning, Definition,
        // Definitions, SelectionText, LookupSelection, Back。
        'maindefinition': FushiFieldRole.mainDefinition.name,
        'glossary': FushiFieldRole.glossary.name,
        'meaning': FushiFieldRole.glossary.name,
        'definition': FushiFieldRole.glossary.name,
        'definitions': FushiFieldRole.glossary.name,
        'selectiontext': FushiFieldRole.lookupSelection.name,
        'lookupselection': FushiFieldRole.lookupSelection.name,
        'back': FushiFieldRole.glossary.name,
        // 合表前的 _kTermAudioNames：TermAudio, ExpressionAudio, WordAudio。
        'termaudio': FushiFieldRole.termAudio.name,
        'expressionaudio': FushiFieldRole.termAudio.name,
        'wordaudio': FushiFieldRole.termAudio.name,
      },
    );
  });

  test('template-preset sentence / hint names (cloze preset)', () {
    // 挖空预设找例句与提示字段：角色自己的名字 + 这几个同义名，再无其它。
    const Set<FushiFieldRole> used = <FushiFieldRole>{
      FushiFieldRole.sentence,
      FushiFieldRole.hint,
    };
    expect(
      projection(FieldRoleConsumer.templatePreset, (String n) {
        final FushiFieldRole? r = fieldRoleFor(
          n,
          FieldRoleConsumer.templatePreset,
        );
        return used.contains(r) ? r!.name : null;
      }),
      <String, String>{
        'sentence': FushiFieldRole.sentence.name,
        'example': FushiFieldRole.sentence.name,
        'examplesentence': FushiFieldRole.sentence.name,
        '例句': FushiFieldRole.sentence.name,
        '例文': FushiFieldRole.sentence.name,
        '句子': FushiFieldRole.sentence.name,
        'hint': FushiFieldRole.hint.name,
        '提示': FushiFieldRole.hint.name,
        'ヒント': FushiFieldRole.hint.name,
      },
    );
  });
}

const Map<String, String> _legacyMappingAliases = <String, String>{
  'expression': '{expression}',
  'word': '{expression}',
  'vocab': '{expression}',
  'vocabulary': '{expression}',
  'term': '{expression}',
  'headword': '{expression}',
  'front': '{expression}',
  'target': '{expression}',
  'targetword': '{expression}',
  '单词': '{expression}',
  '單詞': '{expression}',
  '词语': '{expression}',
  '詞語': '{expression}',
  '単語': '{expression}',
  '단어': '{expression}',
  'reading': '{reading}',
  'expressionreading': '{reading}',
  'wordreading': '{reading}',
  'kana': '{reading}',
  'pronunciation': '{reading}',
  'pinyin': '{reading}',
  'romanization': '{reading}',
  '读音': '{reading}',
  '讀音': '{reading}',
  '読み': '{reading}',
  '발음': '{reading}',
  'furigana': '{furigana-plain}',
  'expressionfurigana': '{furigana-plain}',
  'meaning': '{glossary}',
  'definition': '{glossary}',
  'glossary': '{glossary}',
  'back': '{glossary}',
  'translation': '{glossary}',
  'english': '{glossary}',
  'maindefinition': '{glossary-first}',
  '释义': '{glossary}',
  '釋義': '{glossary}',
  '意思': '{glossary}',
  '意味': '{glossary}',
  '뜻': '{glossary}',
  '의미': '{glossary}',
  'sentence': '{sentence}',
  'example': '{sentence}',
  'examplesentence': '{sentence}',
  'context': '{sentence}',
  '例句': '{sentence}',
  '例文': '{sentence}',
  '예문': '{sentence}',
  '문장': '{sentence}',
  'audio': '{audio}',
  'wordaudio': '{audio}',
  'expressionaudio': '{audio}',
  'sound': '{audio}',
  'sentenceaudio': '{sentence-audio}',
  'picture': '{card-image}',
  'image': '{card-image}',
  'screenshot': '{card-image}',
  'photo': '{card-image}',
  '图片': '{card-image}',
  '圖片': '{card-image}',
  '画像': '{card-image}',
  '그림': '{card-image}',
  '이미지': '{card-image}',
  'frequency': '{frequencies}',
  'frequencies': '{frequencies}',
  'source': '{source-link} {clip-timestamp}',
  'miscinfo': '{source-link} {clip-timestamp}',
  '来源': '{source-link} {clip-timestamp}',
  '來源': '{source-link} {clip-timestamp}',
  '出处': '{source-link} {clip-timestamp}',
  '出處': '{source-link} {clip-timestamp}',
  '出典': '{source-link} {clip-timestamp}',
  '출처': '{source-link} {clip-timestamp}',
};

const Map<String, String> _legacyMigrationAliases = <String, String>{
  'word': 'Expression',
  'term': 'Expression',
  'vocab': 'Expression',
  'vocabulary': 'Expression',
  'targetword': 'Expression',
  '单词': 'Expression',
  '生词': 'Expression',
  '単語': 'Expression',
  '見出し語': 'Expression',
  'furigana': 'ExpressionFurigana',
  'wordfurigana': 'ExpressionFurigana',
  'vocabfurigana': 'ExpressionFurigana',
  '注音': 'ExpressionFurigana',
  'ふりがな': 'ExpressionFurigana',
  'reading': 'ExpressionReading',
  'wordreading': 'ExpressionReading',
  'vocabreading': 'ExpressionReading',
  'kana': 'ExpressionReading',
  '读音': 'ExpressionReading',
  '読み': 'ExpressionReading',
  'audio': 'ExpressionAudio',
  'wordaudio': 'ExpressionAudio',
  'vocabaudio': 'ExpressionAudio',
  'expressionsound': 'ExpressionAudio',
  'pronunciation': 'ExpressionAudio',
  '发音': 'ExpressionAudio',
  '単語音声': 'ExpressionAudio',
  'selection': 'SelectionText',
  'selectedtext': 'SelectionText',
  'popupselectiontext': 'SelectionText',
  'definition': 'MainDefinition',
  'meaning': 'MainDefinition',
  'primarydefinition': 'MainDefinition',
  'selecteddefinition': 'MainDefinition',
  '释义': 'MainDefinition',
  '词义': 'MainDefinition',
  '意味': 'MainDefinition',
  '定義': 'MainDefinition',
  'definitionimage': 'DefinitionPicture',
  'primarydefinitionpicture': 'DefinitionPicture',
  'example': 'Sentence',
  'examplesentence': 'Sentence',
  'context': 'Sentence',
  '例句': 'Sentence',
  '句子': 'Sentence',
  '例文': 'Sentence',
  'sentencereading': 'SentenceFurigana',
  'sentencesound': 'SentenceAudio',
  '例句音频': 'SentenceAudio',
  '例文音声': 'SentenceAudio',
  'image': 'Picture',
  'screenshot': 'Picture',
  '图片': 'Picture',
  '截图': 'Picture',
  '画像': 'Picture',
  'definitions': 'Glossary',
  'fullglossary': 'Glossary',
  'dictionary': 'Glossary',
  '词典': 'Glossary',
  '辞書': 'Glossary',
  '提示': 'Hint',
  'ヒント': 'Hint',
  'pitch': 'PitchPosition',
  'pitchaccent': 'PitchPosition',
  'pitchaccentpositions': 'PitchPosition',
  'papositions': 'PitchPosition',
  '音调': 'PitchPosition',
  'アクセント': 'PitchPosition',
  'pitchaccentcategories': 'PitchCategories',
  'frequencies': 'Frequency',
  'frequenciesstylized': 'Frequency',
  '词频': 'Frequency',
  '頻度': 'Frequency',
  'frequencysort': 'FreqSort',
  'frequencyrank': 'FreqSort',
  'freqrank': 'FreqSort',
  'misc': 'MiscInfo',
  'miscellaneous': 'MiscInfo',
  'source': 'MiscInfo',
  'sourceinfo': 'MiscInfo',
  'documenttitle': 'MiscInfo',
  '来源': 'MiscInfo',
  '出处': 'MiscInfo',
  '出典': 'MiscInfo',
  'sentencemeaning': 'SentenceTranslation',
  'sentenceenglish': 'SentenceTranslation',
  'translatedsentence': 'SentenceTranslation',
  'sentencetrans': 'SentenceTranslation',
  '例句翻译': 'SentenceTranslation',
  '句子翻译': 'SentenceTranslation',
  '例句释义': 'SentenceTranslation',
  '例文訳': 'SentenceTranslation',
  '文訳': 'SentenceTranslation',
};

const Map<String, String> _legacySrsGuessSynonyms = <String, String>{
  'front': '{expression}',
  'word': '{expression}',
  'term': '{expression}',
  'vocab': '{expression}',
  'vocabulary': '{expression}',
  'targetword': '{expression}',
  'kanji': '{expression}',
  '单词': '{expression}',
  '生词': '{expression}',
  '词语': '{expression}',
  '词汇': '{expression}',
  '正面': '{expression}',
  '単語': '{expression}',
  '語彙': '{expression}',
  '表面': '{expression}',
  '見出し語': '{expression}',
  'reading': '{reading}',
  'kana': '{reading}',
  'hiragana': '{reading}',
  'wordreading': '{reading}',
  '读音': '{reading}',
  '读法': '{reading}',
  '假名': '{reading}',
  '読み': '{reading}',
  '読み方': '{reading}',
  'よみ': '{reading}',
  'furigana': '{furigana-plain}',
  'wordfurigana': '{furigana-plain}',
  '注音': '{furigana-plain}',
  '振假名': '{furigana-plain}',
  'ふりがな': '{furigana-plain}',
  'back': '{glossary-first}',
  'meaning': '{glossary-first}',
  'definition': '{glossary-first}',
  'translation': '{glossary-first}',
  'english': '{glossary-first}',
  '释义': '{glossary-first}',
  '意思': '{glossary-first}',
  '词义': '{glossary-first}',
  '翻译': '{glossary-first}',
  '中文': '{glossary-first}',
  '背面': '{glossary-first}',
  '意味': '{glossary-first}',
  '定義': '{glossary-first}',
  '訳': '{glossary-first}',
  '裏面': '{glossary-first}',
  'definitions': '{glossary}',
  'dictionary': '{glossary}',
  '词典': '{glossary}',
  '辞書': '{glossary}',
  'sentence': '{sentence}',
  'example': '{sentence}',
  'examplesentence': '{sentence}',
  'context': '{sentence}',
  '例句': '{sentence}',
  '句子': '{sentence}',
  '例文': '{sentence}',
  '文': '{sentence}',
  'audio': '{audio}',
  'sound': '{audio}',
  'wordaudio': '{audio}',
  'pronunciation': '{audio}',
  '发音': '{audio}',
  '音频': '{audio}',
  '音声': '{audio}',
  '発音': '{audio}',
  'sentenceaudio': '{sentence-audio}',
  'sentencesound': '{sentence-audio}',
  '例句音频': '{sentence-audio}',
  '例句发音': '{sentence-audio}',
  '例文音声': '{sentence-audio}',
  'picture': '{card-image}',
  'image': '{card-image}',
  'screenshot': '{card-image}',
  '图片': '{card-image}',
  '截图': '{card-image}',
  '图像': '{card-image}',
  '画像': '{card-image}',
  '来源': '{source-link} {clip-timestamp}',
  '來源': '{source-link} {clip-timestamp}',
  '出典': '{source-link} {clip-timestamp}',
  '出处': '{source-link} {clip-timestamp}',
  '出處': '{source-link} {clip-timestamp}',
  '출처': '{source-link} {clip-timestamp}',
};
