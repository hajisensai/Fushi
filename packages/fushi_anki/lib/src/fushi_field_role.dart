/// 卡片字段角色：Lapis / Fushi 卡片字段的**唯一登记源**（架构重构 K5，审计
/// `srs-dart-mining-anki/card-field-role-tables-scattered`）。
///
/// 每个角色一处声明 Lapis 字段名、Fushi 卡片字段名、内容大类、默认制卡占位符、自动布局背面
/// 顺序、编辑页是否默认展开。由它派生：[LapisNoteType.fields] / `defaultFieldMappings`、
/// [FushiCardNoteType.fields] / `defaultFieldMappings`、[FushiCardFields.legacyNames]、复习的
/// 字段说明目录、编辑页主字段、Lapis 可视分组的来源字段。
///
/// 「字段名 → 角色」的启发式也只有一张表（[fieldRoleOfName]），但**每个消费方认的名字范围
/// 显式登记**（[FieldRoleConsumer]）：给任意 Anki 笔记类型猜默认映射（`noteTypeDefaultMappings`）、
/// 旧 Lapis 变体迁移（`srsLapisFieldSlot`）、复习制卡猜映射（`srsGuessFieldMapping`）、复习模板
/// 预设找释义 / 单词音频字段各自只认表里标了自己的那些同义名——合表不扩域，某个消费方要多认
/// 一个名字必须在条目上加上它（回归测试按消费方钉住完整投影，扩域改测试才过）。同一个名字在
/// 两个用途里本来就指向不同字段的（`pronunciation` 是读音还是单词音频、`meaning` 是全部释义
/// 还是主释义），表里显式标成歧义（[FieldRoleMatch.candidates] 多于一个），由消费方按自己的
/// 偏好序 [FieldRoleConsumer.preference] 决定，而不是两张表各写一个结论。
///
/// 持久化的字段名（[lapisName] / [fushiCardName]）冻结：存量笔记的字段值、字段 ID 的派生种子
/// （[FushiCardFields.legacyNameOf]）都按它们，改名必须走迁移。
library;

import 'anki_models.dart' show AnkiHandlebar;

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

/// [kFushiSourceDefaultMapping] 的类型化形态（[FushiFieldRole.source] 的默认值；测试钉住两者的
/// [FushiFieldDefault.wire] 相等）。
const FushiFieldDefault kFushiSourceDefault = FushiFieldDefault.handlebars(
  <AnkiHandlebar>[AnkiHandlebar.sourceLink, AnkiHandlebar.clipTimestamp],
);

/// 内置字段的默认制卡值：登记过的占位符（[AnkiHandlebar]）按空格拼起来，或卡型开关的「开」。
/// 占位符与角色之间因此有编译期关联——占位符改名 / 删除时这里编不过，而不是默默写出一个
/// 渲染成空串的字面量。
final class FushiFieldDefault {
  /// 单个占位符。
  const FushiFieldDefault.handlebar(AnkiHandlebar this._single)
    : _composite = null;

  /// 几个占位符按空格拼接（来源 = 回跳链接 + 片段时间窗）。
  const FushiFieldDefault.handlebars(List<AnkiHandlebar> this._composite)
    : _single = null;

  const FushiFieldDefault._flag() : _single = null, _composite = null;

  /// 卡型开关的「开」：填任意字符即开启，内置默认写 `x`。
  static const FushiFieldDefault flagOn = FushiFieldDefault._flag();

  final AnkiHandlebar? _single;
  final List<AnkiHandlebar>? _composite;

  /// 用到的占位符（按顺序）；卡型开关为空表。
  List<AnkiHandlebar> get handlebars => <AnkiHandlebar>[
    ?_single,
    ...?_composite,
  ];

  bool get isFlag => _single == null && _composite == null;

  /// 写进字段映射的字面量（持久化格式，冻结）。
  String get wire =>
      isFlag ? 'x' : handlebars.map((AnkiHandlebar h) => h.wire).join(' ');
}

/// 卡片字段角色。**枚举顺序 = Lapis / Fushi 卡片的字段顺序**（Fushi 卡片的扩展字段追加在末尾）。
enum FushiFieldRole {
  term(
    lapisName: 'Expression',
    fushiCardName: 'Term',
    kind: FushiFieldKind.text,
    defaultValue: FushiFieldDefault.handlebar(AnkiHandlebar.expression),
    lapisEditorPrimary: true,
    fushiCardEditorPrimary: true,
  ),
  termFurigana(
    lapisName: 'ExpressionFurigana',
    fushiCardName: 'TermFurigana',
    kind: FushiFieldKind.text,
    defaultValue: FushiFieldDefault.handlebar(AnkiHandlebar.furiganaPlain),
    backOrder: 0,
    fushiCardEditorPrimary: true,
  ),
  termReading(
    lapisName: 'ExpressionReading',
    fushiCardName: 'TermReading',
    kind: FushiFieldKind.text,
    defaultValue: FushiFieldDefault.handlebar(AnkiHandlebar.reading),
    backOrder: 1,
    lapisEditorPrimary: true,
    fushiCardEditorPrimary: true,
  ),
  termAudio(
    lapisName: 'ExpressionAudio',
    fushiCardName: 'TermAudio',
    kind: FushiFieldKind.audio,
    defaultValue: FushiFieldDefault.handlebar(AnkiHandlebar.audio),
    backOrder: 3,
    fushiCardEditorPrimary: true,
  ),

  /// 保留样式的选中内容（拍板 RdmYdegMPJ 选 a）。
  lookupSelection(
    lapisName: 'SelectionText',
    fushiCardName: 'LookupSelection',
    kind: FushiFieldKind.rich,
    defaultValue: FushiFieldDefault.handlebar(AnkiHandlebar.popupSelectionHtml),
    backOrder: 6,
  ),
  mainDefinition(
    lapisName: 'MainDefinition',
    fushiCardName: 'MainDefinition',
    kind: FushiFieldKind.rich,
    defaultValue: FushiFieldDefault.handlebar(AnkiHandlebar.glossaryFirst),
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
    defaultValue: FushiFieldDefault.handlebar(AnkiHandlebar.sentence),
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
    defaultValue: FushiFieldDefault.handlebar(AnkiHandlebar.sentenceAudio),
    backOrder: 5,
    fushiCardEditorPrimary: true,
  ),
  media(
    lapisName: 'Picture',
    fushiCardName: 'Media',
    kind: FushiFieldKind.image,
    defaultValue: FushiFieldDefault.handlebar(AnkiHandlebar.cardImage),
    backOrder: 9,
    fushiCardEditorPrimary: true,
  ),
  glossary(
    lapisName: 'Glossary',
    fushiCardName: 'Glossary',
    kind: FushiFieldKind.rich,
    defaultValue: FushiFieldDefault.handlebar(AnkiHandlebar.glossary),
    backOrder: 10,
  ),
  hint(lapisName: 'Hint', fushiCardName: 'Hint', kind: FushiFieldKind.text),

  /// 卡型选择器一次只填一个：默认是「单词 + 例句」卡。
  isWordAndSentenceCard(
    lapisName: 'IsWordAndSentenceCard',
    fushiCardName: 'IsWordAndSentenceCard',
    kind: FushiFieldKind.flag,
    defaultValue: FushiFieldDefault.flagOn,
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
    defaultValue: FushiFieldDefault.handlebar(
      AnkiHandlebar.pitchAccentPositions,
    ),
  ),
  pitchCategories(
    lapisName: 'PitchCategories',
    fushiCardName: 'PitchCategories',
    kind: FushiFieldKind.data,
    defaultValue: FushiFieldDefault.handlebar(
      AnkiHandlebar.pitchAccentCategories,
    ),
  ),
  frequency(
    lapisName: 'Frequency',
    fushiCardName: 'Frequency',
    kind: FushiFieldKind.rich,
    defaultValue: FushiFieldDefault.handlebar(AnkiHandlebar.frequencies),
    backOrder: 11,
  ),
  frequencyRank(
    lapisName: 'FreqSort',
    fushiCardName: 'FrequencyRank',
    kind: FushiFieldKind.data,
    defaultValue: FushiFieldDefault.handlebar(
      AnkiHandlebar.frequencyHarmonicRank,
    ),
  ),

  /// 「来源」中作品标题就是回跳链接；无定位时仍显示标题。时间轴来源保留片段时间。
  source(
    lapisName: 'MiscInfo',
    fushiCardName: 'Source',
    kind: FushiFieldKind.rich,
    defaultValue: kFushiSourceDefault,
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
  ),

  /// Fushi 卡片的扩展卡型开关：挖空卡（正面是挖掉目标词的例句，无音频，回忆目标词）。Lapis 没有
  /// 这个开关，所以 Lapis / Kiku / Senren 不支持挖空卡（`CardTypeSwitches.supports` 为 false）。
  /// 追加在末尾：内置字段只能追加（字段种子表见 native/fushi_fsrs/src/gen4_ids/builtins.rs），
  /// 存量字段的 ord 与 Anki 里已导出的字段顺序都不动。
  isClozeCard(
    lapisName: null,
    fushiCardName: 'IsClozeCard',
    kind: FushiFieldKind.flag,
  ),

  /// 专用词典提供的音标，独立于普通读音和声调。
  ipa(
    lapisName: null,
    fushiCardName: 'IPA',
    kind: FushiFieldKind.rich,
    defaultValue: FushiFieldDefault.handlebar(
      AnkiHandlebar.phoneticTranscriptions,
    ),
    backOrder: 2,
    fushiCardEditorPrimary: true,
  );

  const FushiFieldRole({
    required this.lapisName,
    required this.fushiCardName,
    required this.kind,
    this.defaultValue,
    this.backOrder,
    this.lapisEditorPrimary = false,
    this.fushiCardEditorPrimary = false,
  });

  /// Lapis 笔记类型里的字段名（冻结）；null = Lapis 没有这个字段。
  final String? lapisName;

  /// Fushi 卡片笔记类型里的字段名（冻结）。
  final String fushiCardName;

  final FushiFieldKind kind;

  /// 内置笔记类型的默认制卡值；null = 故意留空。
  final FushiFieldDefault? defaultValue;

  /// [defaultValue] 写进字段映射的字面量（`{expression}` / `x` …）；null = 故意留空。
  String? get defaultMapping => defaultValue?.wire;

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
        if (r.lapisName != null && r.defaultMapping != null)
          r.lapisName!: r.defaultMapping!,
    });

/// Fushi 卡片的默认制卡映射（字段名 → 占位符）。
final Map<String, String> kFushiCardDefaultFieldMappings =
    Map<String, String>.unmodifiable(<String, String>{
      for (final FushiFieldRole r in FushiFieldRole.values)
        if (r.defaultMapping != null) r.fushiCardName: r.defaultMapping!,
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

/// 「字段名 → 角色」启发表的消费方。每个消费方声明两件事：认不认角色自己的字段名
/// （[ownNames]），以及歧义名字的取向（[preference]）；它认哪些同义名由 [_kFieldRoleAliases]
/// 每个条目上的消费方集合决定。
enum FieldRoleConsumer {
  /// 给任意 Anki 笔记类型猜默认映射（`noteTypeDefaultMappings`）。不整体认角色自己的字段名
  /// （只认表里单独登记的十几个 Lapis 名），`pronunciation` 当读音、裸「意思 / 释义 /
  /// translation」当全部释义（`{glossary}`，Basic 类型的背面）。
  noteTypeMapping(
    FieldRolePreference(<FushiFieldRole>[
      FushiFieldRole.termReading,
      FushiFieldRole.glossary,
    ]),
    ownNames: false,
  ),

  /// 旧 Lapis 变体迁移（`srsLapisFieldSlot`）：`pronunciation` 当单词音频、裸「意思 / 释义」当
  /// 主释义（Lapis 的 MainDefinition）。裸 `translation` / `english` 不认（在带 MainDefinition 的
  /// 类型里既可能是释义也可能是例句翻译，宁可在预演里显示「没有对应字段」让用户走「调整映射」）。
  lapisMigration(
    FieldRolePreference(
      <FushiFieldRole>[FushiFieldRole.termAudio, FushiFieldRole.mainDefinition],
      undecidedWith: <FushiFieldRole>{FushiFieldRole.sentenceTranslation},
    ),
  ),

  /// 复习制卡按字段名猜内容槽（`srsGuessFieldMapping`）：`pronunciation` 当单词音频、裸「意思 /
  /// 释义 / translation / 背面」当主释义（`{glossary-first}`，与内置类型的 MainDefinition 一致）。
  reviewMiningGuess(
    FieldRolePreference(<FushiFieldRole>[
      FushiFieldRole.termAudio,
      FushiFieldRole.mainDefinition,
    ]),
  ),

  /// 复习「添加卡片模板」的起点预设找释义 / 单词音频 / 例句 / 提示字段（`srs_template_presets.dart`）：
  /// 裸「意思 / 释义 / Back」按全部释义认。例句 / 提示的同义名（`Example`、`例句`、`提示` …）是挖空
  /// 预设加的，只影响这个消费方。
  templatePreset(
    FieldRolePreference(<FushiFieldRole>[FushiFieldRole.glossary]),
  ),

  /// 复习笔记类型没显式设「单词字段」、也不是内置类型时，按字段名认单词字段（查词弹窗的复习标记、
  /// 「不允许重复」的查重都按它匹配，BUG-5943）。只认 [FushiFieldRole.term] 的名字，`kanji` 不认
  /// （汉字卡组的字段是单个汉字，不是挖过的词）。真正做判断的是 Rust 内核
  /// （`native/fushi_fsrs/src/registers.rs` 的 `WORD_FIELD_NAMES`），它与本消费方的投影由
  /// `packages/fushi_anki/test/review_word_field_names_parity_test.dart` 对表。
  reviewWordField(FieldRolePreference(<FushiFieldRole>[FushiFieldRole.term])),

  /// 卡型开关字段（`card_type.dart` 的 `CardTypeSwitches`）：制卡设卡型、复习浏览批量设卡型、
  /// Fushi 卡面判正面卡型都按它认。认角色自己的名字（Lapis / Fushi 卡片 / Kiku 的
  /// `IsSentenceCard` …），外加 Senren 的 camelCase 开关（`sentenceCard` / `audioCard`）。
  cardTypeSwitch(FieldRolePreference.none);

  const FieldRoleConsumer(this.preference, {this.ownNames = true});

  /// 歧义名字的取向。
  final FieldRolePreference preference;

  /// 是否认角色自己的字段名（Lapis 名、Fushi 卡片名，归一后）。
  final bool ownNames;
}

/// 字段名（任意笔记类型、任意写法）→ 角色的**唯一**启发表入口，只在 [consumer] 认的范围里认。
///
/// 先认角色自己的字段名（[FieldRoleConsumer.ownNames] 时，归一后），再查同义名表里标了
/// [consumer] 的条目。认不出返回 null。
FieldRoleMatch? fieldRoleOfName(String name, FieldRoleConsumer consumer) {
  final String n = normalizeFieldRoleName(name);
  if (n.isEmpty) return null;
  if (consumer.ownNames) {
    final FushiFieldRole? own = _roleByNormalizedOwnName[n];
    if (own != null) return FieldRoleMatch(<FushiFieldRole>{own});
  }
  final FieldRoleAlias? alias = _kFieldRoleAliases[n];
  return alias == null || !alias.consumers.contains(consumer)
      ? null
      : FieldRoleMatch(alias.roles);
}

/// [name] 是不是 [role] **自己的**字段名（Fushi 卡片名或 Lapis 名，归一后比），而不是靠同义名表
/// 认出来的别的模板的叫法。卡型开关据此分模板族（`card_type.dart` 的 `CardTypeTemplateFamily`）。
bool isFieldRoleOwnName(String name, FushiFieldRole role) =>
    _roleByNormalizedOwnName[normalizeFieldRoleName(name)] == role;

/// [fieldRoleOfName] 按 [consumer] 的取向选定的角色；认不出或歧义不认时为 null。
FushiFieldRole? fieldRoleFor(String name, FieldRoleConsumer consumer) =>
    fieldRoleOfName(name, consumer)?.pick(consumer.preference);

/// [consumer] 认得出的全部名字（已归一）：它的识别范围，回归测试据此钉住完整投影。
Set<String> fieldRoleRecognizedNames(FieldRoleConsumer consumer) => <String>{
  if (consumer.ownNames) ..._roleByNormalizedOwnName.keys,
  for (final MapEntry<String, FieldRoleAlias> e in _kFieldRoleAliases.entries)
    if (e.value.consumers.contains(consumer)) e.key,
};

/// 同义名表的一个条目：候选角色 + 认它的消费方。
class FieldRoleAlias {
  const FieldRoleAlias(this.roles, this.consumers);

  /// 非空；多于一个 = 歧义（见 [FieldRoleMatch]）。
  final Set<FushiFieldRole> roles;

  /// 认这个名字的消费方（各自已发布的识别范围，合表时逐条照搬，不扩域）。
  final Set<FieldRoleConsumer> consumers;
}

/// 名字里**含有**某个释义 / 翻译类字样时落到的角色（只有 [FieldRoleConsumer.templatePreset]
/// 找「意思」字段的兜底用，例如 `English Definition`）。只收语义上不会误伤的子串；精确匹配一律先走 [fieldRoleOfName]。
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

const FieldRoleConsumer _m = FieldRoleConsumer.noteTypeMapping;
const FieldRoleConsumer _l = FieldRoleConsumer.lapisMigration;
const FieldRoleConsumer _g = FieldRoleConsumer.reviewMiningGuess;
const FieldRoleConsumer _t = FieldRoleConsumer.templatePreset;
const Set<FieldRoleConsumer> _cM = <FieldRoleConsumer>{_m};
const Set<FieldRoleConsumer> _cG = <FieldRoleConsumer>{_g};
const Set<FieldRoleConsumer> _cL = <FieldRoleConsumer>{_l};
const Set<FieldRoleConsumer> _cLG = <FieldRoleConsumer>{_l, _g};
const Set<FieldRoleConsumer> _cLT = <FieldRoleConsumer>{_l, _t};
const Set<FieldRoleConsumer> _cLGT = <FieldRoleConsumer>{_l, _g, _t};
const Set<FieldRoleConsumer> _cMG = <FieldRoleConsumer>{_m, _g};
const Set<FieldRoleConsumer> _cMGT = <FieldRoleConsumer>{_m, _g, _t};
const FieldRoleConsumer _w = FieldRoleConsumer.reviewWordField;
const Set<FieldRoleConsumer> _cMW = <FieldRoleConsumer>{_m, _w};
const Set<FieldRoleConsumer> _cGW = <FieldRoleConsumer>{_g, _w};
const Set<FieldRoleConsumer> _cLGW = <FieldRoleConsumer>{_l, _g, _w};
const Set<FieldRoleConsumer> _cMGW = <FieldRoleConsumer>{_m, _g, _w};
const Set<FieldRoleConsumer> _cMLGW = <FieldRoleConsumer>{_m, _l, _g, _w};
const Set<FieldRoleConsumer> _cML = <FieldRoleConsumer>{_m, _l};
const Set<FieldRoleConsumer> _cMLG = <FieldRoleConsumer>{_m, _l, _g};
const Set<FieldRoleConsumer> _cMLGT = <FieldRoleConsumer>{_m, _l, _g, _t};
const Set<FieldRoleConsumer> _cS = <FieldRoleConsumer>{
  FieldRoleConsumer.cardTypeSwitch,
};

/// 同义名（已归一）→ 候选角色 + 认它的消费方。英文 / 中文 / 日文 / 韩文常见写法，含 Lapis 各版本 /
/// 分支模板与常见挖词模板对同一内容的叫法。消费方集合逐条照搬合表前四张已发布的表（`_cM` =
/// 只有猜映射认……），**不要为了「顺手」给别的消费方加名字**：迁移侧扩域会改变已发布迁移的结果，
/// 猜映射扩域会往用户自己的字段里灌模板数据，要扩先上拍板台。
const Map<String, FieldRoleAlias> _kFieldRoleAliases = <String, FieldRoleAlias>{
  // 猜映射（[FieldRoleConsumer.noteTypeMapping]）不整体认角色自己的字段名，只认这几个
  // （其余消费方走 [_roleByNormalizedOwnName]，到不了这里）。
  // Senren 的卡型开关（camelCase，没有 `is` 前缀）：只给卡型开关消费方认（card_type.dart）。
  'sentencecard': FieldRoleAlias(<FushiFieldRole>{
    FushiFieldRole.isSentenceCard,
  }, _cS),
  'audiocard': FieldRoleAlias(<FushiFieldRole>{
    FushiFieldRole.isAudioCard,
  }, _cS),
  'expression': FieldRoleAlias(_term, _cMW),
  'term': FieldRoleAlias(_term, _cMW),
  'expressionreading': FieldRoleAlias(_reading, _cM),
  'expressionfurigana': FieldRoleAlias(_furigana, _cM),
  'expressionaudio': FieldRoleAlias(_termAudio, _cM),
  'maindefinition': FieldRoleAlias(<FushiFieldRole>{
    FushiFieldRole.mainDefinition,
  }, _cM),
  'glossary': FieldRoleAlias(_glossary, _cM),
  'sentence': FieldRoleAlias(_sentence, _cM),
  'sentenceaudio': FieldRoleAlias(_sentenceAudio, _cM),
  'picture': FieldRoleAlias(_media, _cM),
  'frequency': FieldRoleAlias(_frequency, _cM),
  'source': FieldRoleAlias(_source, _cM),
  'miscinfo': FieldRoleAlias(_source, _cM),
  // 词条
  'word': FieldRoleAlias(_term, _cMLGW),
  'vocab': FieldRoleAlias(_term, _cMLGW),
  'vocabulary': FieldRoleAlias(_term, _cMLGW),
  'headword': FieldRoleAlias(_term, _cMW),
  'front': FieldRoleAlias(_term, _cMGW),
  'target': FieldRoleAlias(_term, _cMW),
  'targetword': FieldRoleAlias(_term, _cMLGW),
  '单词': FieldRoleAlias(_term, _cMLGW),
  '單詞': FieldRoleAlias(_term, _cMW),
  '生词': FieldRoleAlias(_term, _cLGW),
  '词语': FieldRoleAlias(_term, _cMGW),
  '詞語': FieldRoleAlias(_term, _cMW),
  '単語': FieldRoleAlias(_term, _cMLGW),
  '見出し語': FieldRoleAlias(_term, _cLGW),
  'kanji': FieldRoleAlias(_term, _cG),
  '词汇': FieldRoleAlias(_term, _cGW),
  '語彙': FieldRoleAlias(_term, _cGW),
  '正面': FieldRoleAlias(_term, _cGW),
  '表面': FieldRoleAlias(_term, _cGW),
  '단어': FieldRoleAlias(_term, _cMW),
  // 词条注音
  'furigana': FieldRoleAlias(_furigana, _cMLG),
  'wordfurigana': FieldRoleAlias(_furigana, _cLG),
  'vocabfurigana': FieldRoleAlias(_furigana, _cL),
  '注音': FieldRoleAlias(_furigana, _cLG),
  'ふりがな': FieldRoleAlias(_furigana, _cLG),
  '振假名': FieldRoleAlias(_furigana, _cG),
  // 读音
  'reading': FieldRoleAlias(_reading, _cMLG),
  'wordreading': FieldRoleAlias(_reading, _cMLG),
  'vocabreading': FieldRoleAlias(_reading, _cL),
  'kana': FieldRoleAlias(_reading, _cMLG),
  'pinyin': FieldRoleAlias(_reading, _cM),
  'romanization': FieldRoleAlias(_reading, _cM),
  '读音': FieldRoleAlias(_reading, _cMLG),
  '讀音': FieldRoleAlias(_reading, _cM),
  '読み': FieldRoleAlias(_reading, _cMLG),
  '발음': FieldRoleAlias(_reading, _cM),
  'hiragana': FieldRoleAlias(_reading, _cG),
  '读法': FieldRoleAlias(_reading, _cG),
  '假名': FieldRoleAlias(_reading, _cG),
  '読み方': FieldRoleAlias(_reading, _cG),
  'よみ': FieldRoleAlias(_reading, _cG),
  'pronunciation': FieldRoleAlias(_readingOrAudio, _cMLG),
  // 单词音频
  'audio': FieldRoleAlias(_termAudio, _cMLG),
  'wordaudio': FieldRoleAlias(_termAudio, _cMLGT),
  'vocabaudio': FieldRoleAlias(_termAudio, _cL),
  'sound': FieldRoleAlias(_termAudio, _cMG),
  'expressionsound': FieldRoleAlias(_termAudio, _cL),
  '发音': FieldRoleAlias(_termAudio, _cLG),
  '単語音声': FieldRoleAlias(_termAudio, _cL),
  '音频': FieldRoleAlias(_termAudio, _cG),
  '音声': FieldRoleAlias(_termAudio, _cG),
  '発音': FieldRoleAlias(_termAudio, _cG),
  // 选中内容
  'selection': FieldRoleAlias(_selection, _cL),
  'selectedtext': FieldRoleAlias(_selection, _cL),
  'popupselectiontext': FieldRoleAlias(_selection, _cL),
  // 释义
  'definition': FieldRoleAlias(_definition, _cMLGT),
  'meaning': FieldRoleAlias(_definition, _cMLGT),
  'back': FieldRoleAlias(_definition, _cMGT),
  '释义': FieldRoleAlias(_definition, _cMLG),
  '釋義': FieldRoleAlias(_definition, _cM),
  '意思': FieldRoleAlias(_definition, _cMG),
  '意味': FieldRoleAlias(_definition, _cMLG),
  '뜻': FieldRoleAlias(_definition, _cM),
  '의미': FieldRoleAlias(_definition, _cM),
  '背面': FieldRoleAlias(_definition, _cG),
  '裏面': FieldRoleAlias(_definition, _cG),
  'primarydefinition': FieldRoleAlias(<FushiFieldRole>{
    FushiFieldRole.mainDefinition,
  }, _cL),
  'selecteddefinition': FieldRoleAlias(<FushiFieldRole>{
    FushiFieldRole.mainDefinition,
  }, _cL),
  '词义': FieldRoleAlias(<FushiFieldRole>{FushiFieldRole.mainDefinition}, _cLG),
  '定義': FieldRoleAlias(<FushiFieldRole>{FushiFieldRole.mainDefinition}, _cLG),
  'translation': FieldRoleAlias(_definitionOrTranslation, _cMG),
  'english': FieldRoleAlias(_definitionOrTranslation, _cMG),
  '翻译': FieldRoleAlias(_definitionOrTranslation, _cG),
  '中文': FieldRoleAlias(_definitionOrTranslation, _cG),
  '訳': FieldRoleAlias(_definitionOrTranslation, _cG),
  // 释义图片
  'definitionimage': FieldRoleAlias(_definitionMedia, _cL),
  'primarydefinitionpicture': FieldRoleAlias(_definitionMedia, _cL),
  // 例句
  'example': FieldRoleAlias(_sentence, _cMLGT),
  'examplesentence': FieldRoleAlias(_sentence, _cMLGT),
  'context': FieldRoleAlias(_sentence, _cMLG),
  '例句': FieldRoleAlias(_sentence, _cMLGT),
  '句子': FieldRoleAlias(_sentence, _cLGT),
  '例文': FieldRoleAlias(_sentence, _cMLGT),
  '예문': FieldRoleAlias(_sentence, _cM),
  '문장': FieldRoleAlias(_sentence, _cM),
  '文': FieldRoleAlias(_sentence, _cG),
  'sentencereading': FieldRoleAlias(_sentenceFurigana, _cL),
  'sentencesound': FieldRoleAlias(_sentenceAudio, _cLG),
  '例句音频': FieldRoleAlias(_sentenceAudio, _cLG),
  '例文音声': FieldRoleAlias(_sentenceAudio, _cLG),
  '例句发音': FieldRoleAlias(_sentenceAudio, _cG),
  // 图片
  'image': FieldRoleAlias(_media, _cMLG),
  'screenshot': FieldRoleAlias(_media, _cMLG),
  'photo': FieldRoleAlias(_media, _cM),
  '图片': FieldRoleAlias(_media, _cMLG),
  '圖片': FieldRoleAlias(_media, _cM),
  '截图': FieldRoleAlias(_media, _cLG),
  '画像': FieldRoleAlias(_media, _cMLG),
  '그림': FieldRoleAlias(_media, _cM),
  '이미지': FieldRoleAlias(_media, _cM),
  '图像': FieldRoleAlias(_media, _cG),
  // 全部释义
  'definitions': FieldRoleAlias(_glossary, _cLGT),
  'fullglossary': FieldRoleAlias(_glossary, _cL),
  'dictionary': FieldRoleAlias(_glossary, _cLG),
  '词典': FieldRoleAlias(_glossary, _cLG),
  '辞書': FieldRoleAlias(_glossary, _cLG),
  // 提示
  '提示': FieldRoleAlias(_hint, _cLT),
  'ヒント': FieldRoleAlias(_hint, _cLT),
  // 音调
  'pitch': FieldRoleAlias(_pitch, _cL),
  'pitchaccent': FieldRoleAlias(_pitch, _cL),
  'pitchaccentpositions': FieldRoleAlias(_pitch, _cL),
  'papositions': FieldRoleAlias(_pitch, _cL),
  '音调': FieldRoleAlias(_pitch, _cL),
  'アクセント': FieldRoleAlias(_pitch, _cL),
  'pitchaccentcategories': FieldRoleAlias(<FushiFieldRole>{
    FushiFieldRole.pitchCategories,
  }, _cL),
  // 词频
  'frequencies': FieldRoleAlias(_frequency, _cML),
  'frequenciesstylized': FieldRoleAlias(_frequency, _cL),
  '词频': FieldRoleAlias(_frequency, _cL),
  '頻度': FieldRoleAlias(_frequency, _cL),
  'frequencysort': FieldRoleAlias(_frequencyRank, _cL),
  'freqrank': FieldRoleAlias(_frequencyRank, _cL),
  // 来源（MiscInfo 等价字段）
  'misc': FieldRoleAlias(_source, _cL),
  'miscellaneous': FieldRoleAlias(_source, _cL),
  'sourceinfo': FieldRoleAlias(_source, _cL),
  'documenttitle': FieldRoleAlias(_source, _cL),
  '来源': FieldRoleAlias(_source, _cMLG),
  '來源': FieldRoleAlias(_source, _cMG),
  '出处': FieldRoleAlias(_source, _cMLG),
  '出處': FieldRoleAlias(_source, _cMG),
  '出典': FieldRoleAlias(_source, _cMLG),
  '출처': FieldRoleAlias(_source, _cMG),
  // 例句翻译
  'sentencemeaning': FieldRoleAlias(_sentenceTranslation, _cL),
  'sentenceenglish': FieldRoleAlias(_sentenceTranslation, _cL),
  'translatedsentence': FieldRoleAlias(_sentenceTranslation, _cL),
  'sentencetrans': FieldRoleAlias(_sentenceTranslation, _cL),
  '例句翻译': FieldRoleAlias(_sentenceTranslation, _cL),
  '句子翻译': FieldRoleAlias(_sentenceTranslation, _cL),
  '例句释义': FieldRoleAlias(_sentenceTranslation, _cL),
  '例文訳': FieldRoleAlias(_sentenceTranslation, _cL),
  '文訳': FieldRoleAlias(_sentenceTranslation, _cL),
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
