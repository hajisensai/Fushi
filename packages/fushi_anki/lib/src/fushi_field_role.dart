/// 卡片字段角色：Lapis / Fushi 卡片字段的**唯一登记源**（架构重构 K5，审计
/// `srs-dart-mining-anki/card-field-role-tables-scattered`）。
///
/// 每个角色一处声明 Lapis 字段名、Fushi 卡片字段名、内容大类、默认制卡占位符、自动布局背面
/// 顺序、编辑页是否默认展开。由它派生：[LapisNoteType.fields] / `defaultFieldMappings`、
/// [FushiCardNoteType.fields] / `defaultFieldMappings`、[FushiCardFields.legacyNames]、复习的
/// 字段说明目录、编辑页主字段、Lapis 可视分组的来源字段。
///
/// 「字段名 → 角色」的启发式也只有一张表（[fieldRoleOfName]）：给任意 Anki 笔记类型猜默认
/// 映射（`noteTypeDefaultMappings`）、旧 Lapis 变体迁移（`srsLapisFieldSlot`）、复习模板预设找
/// 释义字段都查它。同一个名字在两个用途里本来就指向不同字段的（`pronunciation` 是读音还是
/// 单词音频、`meaning` 是全部释义还是主释义），表里显式标成歧义（[FieldRoleMatch.candidates]
/// 多于一个），由消费方按自己的偏好序 [FieldRoleMatch.pick] 决定，而不是两张表各写一个结论。
///
/// 持久化的字段名（[lapisName] / [fushiCardName]）冻结：存量笔记的字段值、字段 ID 的派生种子
/// （[FushiCardFields.legacyNameOf]）都按它们，改名必须走迁移。
library;

/// 字段内容的大类（决定图标、示例怎么画、自动布局放不放）。
enum FushiFieldKind {
  /// 普通文字。
  text,

  /// 带格式的 HTML（释义、词典内容）。
  rich,

  /// 音频（`[sound:...]`）。
  audio,

  /// 图片（`<img>`）。
  image,

  /// 开关：填任意字符即开启，本身不显示。
  flag,

  /// 只给模板脚本用的数据（音调位置、排序用词频），一般不直接显示。
  data,
}

/// 「来源」字段的默认映射（见 [FushiFieldRole.source]）。
///
/// 作品标题本身就是回跳链接（`{source-link}`：视频 = 剧集名 / 「系列名 - 剧集名」，本地视频
/// 即入库时由文件名得到的标题；无定位时退回纯标题），后接片段时间窗（`{clip-timestamp}`，
/// `HH:MM:SS - HH:MM:SS`；书籍等无时间轴来源渲染为空，字段写入时 trim 掉多余分隔）。反馈
/// GNiu1BuCKw：视频制卡要把文件名与时间点写进 MiscInfo。
const String kFushiSourceDefaultMapping = '{source-link} {clip-timestamp}';

/// 卡片字段角色。**枚举顺序 = Lapis / Fushi 卡片的字段顺序**（Fushi 卡片在末尾多一个
/// [sentenceTranslation]）。
enum FushiFieldRole {
  term(
    lapisName: 'Expression',
    fushiCardName: 'Term',
    kind: FushiFieldKind.text,
    defaultHandlebar: '{expression}',
    lapisEditorPrimary: true,
    fushiCardEditorPrimary: true,
  ),
  termFurigana(
    lapisName: 'ExpressionFurigana',
    fushiCardName: 'TermFurigana',
    kind: FushiFieldKind.text,
    defaultHandlebar: '{furigana-plain}',
    backOrder: 0,
    fushiCardEditorPrimary: true,
  ),
  termReading(
    lapisName: 'ExpressionReading',
    fushiCardName: 'TermReading',
    kind: FushiFieldKind.text,
    defaultHandlebar: '{reading}',
    backOrder: 1,
    lapisEditorPrimary: true,
    fushiCardEditorPrimary: true,
  ),
  termAudio(
    lapisName: 'ExpressionAudio',
    fushiCardName: 'TermAudio',
    kind: FushiFieldKind.audio,
    defaultHandlebar: '{audio}',
    backOrder: 2,
    fushiCardEditorPrimary: true,
  ),

  /// 保留样式的选中内容（拍板 RdmYdegMPJ 选 a）。
  lookupSelection(
    lapisName: 'SelectionText',
    fushiCardName: 'LookupSelection',
    kind: FushiFieldKind.rich,
    defaultHandlebar: '{popup-selection-html}',
    backOrder: 6,
  ),
  mainDefinition(
    lapisName: 'MainDefinition',
    fushiCardName: 'MainDefinition',
    kind: FushiFieldKind.rich,
    defaultHandlebar: '{glossary-first}',
    backOrder: 7,
    lapisEditorPrimary: true,
    fushiCardEditorPrimary: true,
  ),
  definitionMedia(
    lapisName: 'DefinitionPicture',
    fushiCardName: 'DefinitionMedia',
    kind: FushiFieldKind.image,
    backOrder: 8,
  ),
  sentence(
    lapisName: 'Sentence',
    fushiCardName: 'Sentence',
    kind: FushiFieldKind.rich,
    defaultHandlebar: '{sentence}',
    lapisEditorPrimary: true,
    fushiCardEditorPrimary: true,
  ),

  /// Lapis 官方建议留空。
  sentenceFurigana(
    lapisName: 'SentenceFurigana',
    fushiCardName: 'SentenceFurigana',
    kind: FushiFieldKind.rich,
  ),
  sentenceAudio(
    lapisName: 'SentenceAudio',
    fushiCardName: 'SentenceAudio',
    kind: FushiFieldKind.audio,
    defaultHandlebar: '{sentence-audio}',
    backOrder: 5,
    fushiCardEditorPrimary: true,
  ),
  media(
    lapisName: 'Picture',
    fushiCardName: 'Media',
    kind: FushiFieldKind.image,
    defaultHandlebar: '{card-image}',
    backOrder: 9,
    fushiCardEditorPrimary: true,
  ),
  glossary(
    lapisName: 'Glossary',
    fushiCardName: 'Glossary',
    kind: FushiFieldKind.rich,
    defaultHandlebar: '{glossary}',
    backOrder: 10,
  ),
  hint(lapisName: 'Hint', fushiCardName: 'Hint', kind: FushiFieldKind.text),

  /// 卡型选择器一次只填一个：默认是「单词 + 例句」卡。
  isWordAndSentenceCard(
    lapisName: 'IsWordAndSentenceCard',
    fushiCardName: 'IsWordAndSentenceCard',
    kind: FushiFieldKind.flag,
    defaultHandlebar: 'x',
  ),
  isClickCard(
    lapisName: 'IsClickCard',
    fushiCardName: 'IsClickCard',
    kind: FushiFieldKind.flag,
  ),
  isSentenceCard(
    lapisName: 'IsSentenceCard',
    fushiCardName: 'IsSentenceCard',
    kind: FushiFieldKind.flag,
  ),
  isAudioCard(
    lapisName: 'IsAudioCard',
    fushiCardName: 'IsAudioCard',
    kind: FushiFieldKind.flag,
  ),
  pitchPosition(
    lapisName: 'PitchPosition',
    fushiCardName: 'PitchPosition',
    kind: FushiFieldKind.data,
    defaultHandlebar: '{pitch-accent-positions}',
  ),
  pitchCategories(
    lapisName: 'PitchCategories',
    fushiCardName: 'PitchCategories',
    kind: FushiFieldKind.data,
    defaultHandlebar: '{pitch-accent-categories}',
  ),
  frequency(
    lapisName: 'Frequency',
    fushiCardName: 'Frequency',
    kind: FushiFieldKind.rich,
    defaultHandlebar: '{frequencies}',
    backOrder: 11,
  ),
  frequencyRank(
    lapisName: 'FreqSort',
    fushiCardName: 'FrequencyRank',
    kind: FushiFieldKind.data,
    defaultHandlebar: '{frequency-harmonic-rank}',
  ),

  /// 「来源」中作品标题就是回跳链接；无定位时仍显示标题。时间轴来源保留片段时间。
  source(
    lapisName: 'MiscInfo',
    fushiCardName: 'Source',
    kind: FushiFieldKind.rich,
    defaultHandlebar: kFushiSourceDefaultMapping,
    backOrder: 12,
  ),

  /// Fushi 卡片的扩展字段：例句翻译（Lapis 没有；没有对应的制卡内容，留空；为空时卡面
  /// 整块不出现）。
  sentenceTranslation(
    lapisName: null,
    fushiCardName: 'SentenceTranslation',
    kind: FushiFieldKind.text,
    backOrder: 4,
    fushiCardEditorPrimary: true,
  );

  const FushiFieldRole({
    required this.lapisName,
    required this.fushiCardName,
    required this.kind,
    this.defaultHandlebar,
    this.backOrder,
    this.lapisEditorPrimary = false,
    this.fushiCardEditorPrimary = false,
  });

  /// Lapis 笔记类型里的字段名（冻结）；null = Lapis 没有这个字段。
  final String? lapisName;

  /// Fushi 卡片笔记类型里的字段名（冻结）。
  final String fushiCardName;

  final FushiFieldKind kind;

  /// 内置笔记类型的默认制卡映射；null = 故意留空。
  final String? defaultHandlebar;

  /// 自动布局时在背面的先后（小的在上）；null = 自动布局不放。
  final int? backOrder;

  /// Lapis 笔记编辑页默认展开（其余折进「更多字段」）。
  final bool lapisEditorPrimary;

  /// Fushi 卡片笔记编辑页默认展开。
  final bool fushiCardEditorPrimary;

  /// Lapis 的字段名与 Fushi 卡片的不同（2026-10-29 改名的 9 个字段）。
  bool get renamed => lapisName != null && lapisName != fushiCardName;

  /// 按**精确字段名**（Lapis 名或 Fushi 卡片名）认角色；不认识返回 null。不做归一、不查别名。
  static FushiFieldRole? ofFieldName(String name) => _byExactName[name];

  static final Map<String, FushiFieldRole> _byExactName =
      <String, FushiFieldRole>{
        for (final FushiFieldRole r in FushiFieldRole.values)
          r.fushiCardName: r,
        for (final FushiFieldRole r in FushiFieldRole.values)
          if (r.lapisName != null) r.lapisName!: r,
      };
}

/// Lapis 笔记类型的字段（按顺序）。
final List<String> kLapisFieldNames = List<String>.unmodifiable(<String>[
  for (final FushiFieldRole r in FushiFieldRole.values)
    if (r.lapisName != null) r.lapisName!,
]);

/// Fushi 卡片笔记类型的字段（按顺序）。
final List<String> kFushiCardFieldNames = List<String>.unmodifiable(<String>[
  for (final FushiFieldRole r in FushiFieldRole.values) r.fushiCardName,
]);

/// Lapis 的默认制卡映射（字段名 → 占位符）。
final Map<String, String> kLapisDefaultFieldMappings =
    Map<String, String>.unmodifiable(<String, String>{
      for (final FushiFieldRole r in FushiFieldRole.values)
        if (r.lapisName != null && r.defaultHandlebar != null)
          r.lapisName!: r.defaultHandlebar!,
    });

/// Fushi 卡片的默认制卡映射（字段名 → 占位符）。
final Map<String, String> kFushiCardDefaultFieldMappings =
    Map<String, String>.unmodifiable(<String, String>{
      for (final FushiFieldRole r in FushiFieldRole.values)
        if (r.defaultHandlebar != null) r.fushiCardName: r.defaultHandlebar!,
    });

/// [fieldRoleOfName] 的结果：一个名字落到的候选角色（多于一个 = 表里登记的歧义）。
class FieldRoleMatch {
  const FieldRoleMatch(this.candidates);

  /// 非空。单个 = 语义明确；多个 = 歧义，由消费方 [pick]。
  final Set<FushiFieldRole> candidates;

  bool get ambiguous => candidates.length > 1;

  /// 语义明确时就是那一个；歧义时按 [preference] 决定（见 [FieldRolePreference]）。
  FushiFieldRole? pick(FieldRolePreference preference) {
    if (!ambiguous) return candidates.single;
    if (candidates.any(preference.undecidedWith.contains)) return null;
    for (final FushiFieldRole r in preference.prefer) {
      if (candidates.contains(r)) return r;
    }
    return null;
  }
}

/// 一个消费方对歧义名字的取向。
class FieldRolePreference {
  const FieldRolePreference(
    this.prefer, {
    this.undecidedWith = const <FushiFieldRole>{},
  });

  /// 不取向任何歧义（只认语义明确的名字）。
  static const FieldRolePreference none = FieldRolePreference(
    <FushiFieldRole>[],
  );

  /// 歧义时按序取第一个落在候选里的角色。
  final List<FushiFieldRole> prefer;

  /// 候选里含这些角色的歧义名一律不认（宁可不认，也不猜）。
  final Set<FushiFieldRole> undecidedWith;
}

/// 字段名归一：小写、去掉空白与常见分隔符（`Misc Info` = `misc_info` = `MiscInfo`）。
String normalizeFieldRoleName(String name) =>
    name.toLowerCase().replaceAll(RegExp(r'[\s_\-\.:/·・（）()\[\]【】「」]'), '');

/// 字段名（任意笔记类型、任意写法）→ 角色的**唯一**启发表入口。
///
/// 先认角色自己的字段名（Lapis 名、Fushi 卡片名，归一后），再查同义名表。认不出返回 null。
FieldRoleMatch? fieldRoleOfName(String name) {
  final String n = normalizeFieldRoleName(name);
  if (n.isEmpty) return null;
  final FushiFieldRole? own = _roleByNormalizedOwnName[n];
  if (own != null) return FieldRoleMatch(<FushiFieldRole>{own});
  final Set<FushiFieldRole>? alias = _kFieldRoleAliases[n];
  return alias == null ? null : FieldRoleMatch(alias);
}

/// 名字里**含有**某个释义 / 翻译类字样时落到的角色（复习模板预设找「意思」字段的兜底，
/// 例如 `English Definition`）。只收语义上不会误伤的子串；精确匹配一律先走 [fieldRoleOfName]。
FieldRoleMatch? fieldRoleMentionedIn(String name) {
  final String n = normalizeFieldRoleName(name);
  for (final MapEntry<String, Set<FushiFieldRole>> e
      in _kFieldRoleSubstrings.entries) {
    if (n.contains(e.key)) return FieldRoleMatch(e.value);
  }
  return null;
}

final Map<String, FushiFieldRole> _roleByNormalizedOwnName =
    <String, FushiFieldRole>{
      for (final FushiFieldRole r in FushiFieldRole.values)
        normalizeFieldRoleName(r.fushiCardName): r,
      for (final FushiFieldRole r in FushiFieldRole.values)
        if (r.lapisName != null) normalizeFieldRoleName(r.lapisName!): r,
    };

const Set<FushiFieldRole> _term = <FushiFieldRole>{FushiFieldRole.term};
const Set<FushiFieldRole> _furigana = <FushiFieldRole>{
  FushiFieldRole.termFurigana,
};
const Set<FushiFieldRole> _reading = <FushiFieldRole>{
  FushiFieldRole.termReading,
};
const Set<FushiFieldRole> _termAudio = <FushiFieldRole>{
  FushiFieldRole.termAudio,
};

/// 歧义：`pronunciation` 在「给任意笔记类型猜映射」里一直当读音，在「旧 Lapis 迁移」里一直当
/// 单词音频——两边都已发布，各自保留。
const Set<FushiFieldRole> _readingOrAudio = <FushiFieldRole>{
  FushiFieldRole.termReading,
  FushiFieldRole.termAudio,
};
const Set<FushiFieldRole> _selection = <FushiFieldRole>{
  FushiFieldRole.lookupSelection,
};

/// 歧义：裸「意思 / 释义」既可能是全部释义也可能是主释义（同属释义，只差全部 / 首条）。
const Set<FushiFieldRole> _definition = <FushiFieldRole>{
  FushiFieldRole.mainDefinition,
  FushiFieldRole.glossary,
};

/// 歧义：裸 `translation` / `english` / 「翻译」在带主释义的类型里既可能是释义也可能是例句翻译。
const Set<FushiFieldRole> _definitionOrTranslation = <FushiFieldRole>{
  FushiFieldRole.mainDefinition,
  FushiFieldRole.glossary,
  FushiFieldRole.sentenceTranslation,
};
const Set<FushiFieldRole> _definitionMedia = <FushiFieldRole>{
  FushiFieldRole.definitionMedia,
};
const Set<FushiFieldRole> _sentence = <FushiFieldRole>{FushiFieldRole.sentence};
const Set<FushiFieldRole> _sentenceFurigana = <FushiFieldRole>{
  FushiFieldRole.sentenceFurigana,
};
const Set<FushiFieldRole> _sentenceAudio = <FushiFieldRole>{
  FushiFieldRole.sentenceAudio,
};
const Set<FushiFieldRole> _media = <FushiFieldRole>{FushiFieldRole.media};
const Set<FushiFieldRole> _glossary = <FushiFieldRole>{FushiFieldRole.glossary};
const Set<FushiFieldRole> _hint = <FushiFieldRole>{FushiFieldRole.hint};
const Set<FushiFieldRole> _pitch = <FushiFieldRole>{
  FushiFieldRole.pitchPosition,
};
const Set<FushiFieldRole> _frequency = <FushiFieldRole>{
  FushiFieldRole.frequency,
};
const Set<FushiFieldRole> _frequencyRank = <FushiFieldRole>{
  FushiFieldRole.frequencyRank,
};
const Set<FushiFieldRole> _source = <FushiFieldRole>{FushiFieldRole.source};
const Set<FushiFieldRole> _sentenceTranslation = <FushiFieldRole>{
  FushiFieldRole.sentenceTranslation,
};

/// 同义名（已归一）→ 候选角色。英文 / 中文 / 日文 / 韩文常见写法，含 Lapis 各版本 / 分支模板
/// 与常见挖词模板对同一内容的叫法。
const Map<String, Set<FushiFieldRole>> _kFieldRoleAliases =
    <String, Set<FushiFieldRole>>{
      // 词条
      'word': _term,
      'vocab': _term,
      'vocabulary': _term,
      'headword': _term,
      'front': _term,
      'target': _term,
      'targetword': _term,
      '单词': _term,
      '單詞': _term,
      '生词': _term,
      '词语': _term,
      '詞語': _term,
      '単語': _term,
      '見出し語': _term,
      'kanji': _term,
      '词汇': _term,
      '語彙': _term,
      '正面': _term,
      '表面': _term,
      '단어': _term,
      // 词条注音
      'furigana': _furigana,
      'wordfurigana': _furigana,
      'vocabfurigana': _furigana,
      '注音': _furigana,
      'ふりがな': _furigana,
      '振假名': _furigana,
      // 读音
      'reading': _reading,
      'wordreading': _reading,
      'vocabreading': _reading,
      'kana': _reading,
      'pinyin': _reading,
      'romanization': _reading,
      '读音': _reading,
      '讀音': _reading,
      '読み': _reading,
      '발음': _reading,
      'hiragana': _reading,
      '读法': _reading,
      '假名': _reading,
      '読み方': _reading,
      'よみ': _reading,
      'pronunciation': _readingOrAudio,
      // 单词音频
      'audio': _termAudio,
      'wordaudio': _termAudio,
      'vocabaudio': _termAudio,
      'sound': _termAudio,
      'expressionsound': _termAudio,
      '发音': _termAudio,
      '単語音声': _termAudio,
      '音频': _termAudio,
      '音声': _termAudio,
      '発音': _termAudio,
      // 选中内容
      'selection': _selection,
      'selectedtext': _selection,
      'popupselectiontext': _selection,
      // 释义
      'definition': _definition,
      'meaning': _definition,
      'back': _definition,
      '释义': _definition,
      '釋義': _definition,
      '意思': _definition,
      '意味': _definition,
      '뜻': _definition,
      '의미': _definition,
      '背面': _definition,
      '裏面': _definition,
      'primarydefinition': <FushiFieldRole>{FushiFieldRole.mainDefinition},
      'selecteddefinition': <FushiFieldRole>{FushiFieldRole.mainDefinition},
      '词义': <FushiFieldRole>{FushiFieldRole.mainDefinition},
      '定義': <FushiFieldRole>{FushiFieldRole.mainDefinition},
      'translation': _definitionOrTranslation,
      'english': _definitionOrTranslation,
      '翻译': _definitionOrTranslation,
      '中文': _definitionOrTranslation,
      '訳': _definitionOrTranslation,
      // 释义图片
      'definitionimage': _definitionMedia,
      'primarydefinitionpicture': _definitionMedia,
      // 例句
      'example': _sentence,
      'examplesentence': _sentence,
      'context': _sentence,
      '例句': _sentence,
      '句子': _sentence,
      '例文': _sentence,
      '예문': _sentence,
      '문장': _sentence,
      '文': _sentence,
      'sentencereading': _sentenceFurigana,
      'sentencesound': _sentenceAudio,
      '例句音频': _sentenceAudio,
      '例文音声': _sentenceAudio,
      '例句发音': _sentenceAudio,
      // 图片
      'image': _media,
      'screenshot': _media,
      'photo': _media,
      '图片': _media,
      '圖片': _media,
      '截图': _media,
      '画像': _media,
      '그림': _media,
      '이미지': _media,
      '图像': _media,
      // 全部释义
      'definitions': _glossary,
      'fullglossary': _glossary,
      'dictionary': _glossary,
      '词典': _glossary,
      '辞書': _glossary,
      // 提示
      '提示': _hint,
      'ヒント': _hint,
      // 音调
      'pitch': _pitch,
      'pitchaccent': _pitch,
      'pitchaccentpositions': _pitch,
      'papositions': _pitch,
      '音调': _pitch,
      'アクセント': _pitch,
      'pitchaccentcategories': <FushiFieldRole>{FushiFieldRole.pitchCategories},
      // 词频
      'frequencies': _frequency,
      'frequenciesstylized': _frequency,
      '词频': _frequency,
      '頻度': _frequency,
      'frequencysort': _frequencyRank,
      'freqrank': _frequencyRank,
      // 来源（MiscInfo 等价字段）
      'misc': _source,
      'miscellaneous': _source,
      'sourceinfo': _source,
      'documenttitle': _source,
      '来源': _source,
      '來源': _source,
      '出处': _source,
      '出處': _source,
      '出典': _source,
      '출처': _source,
      // 例句翻译
      'sentencemeaning': _sentenceTranslation,
      'sentenceenglish': _sentenceTranslation,
      'translatedsentence': _sentenceTranslation,
      'sentencetrans': _sentenceTranslation,
      '例句翻译': _sentenceTranslation,
      '句子翻译': _sentenceTranslation,
      '例句释义': _sentenceTranslation,
      '例文訳': _sentenceTranslation,
      '文訳': _sentenceTranslation,
    };

/// [fieldRoleMentionedIn] 的子串表（已归一，按先后匹配）。
const Map<String, Set<FushiFieldRole>> _kFieldRoleSubstrings =
    <String, Set<FushiFieldRole>>{
      'meaning': _definition,
      'definition': _definition,
      'gloss': _glossary,
      'translation': _definitionOrTranslation,
      '释义': _definition,
      '釋義': _definition,
      '意味': _definition,
      '意思': _definition,
      '词义': _definition,
      '詞義': _definition,
      '定義': _definition,
      '訳': _definitionOrTranslation,
    };
