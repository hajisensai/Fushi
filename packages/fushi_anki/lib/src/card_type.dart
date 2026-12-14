/// 卡型（单词卡 / 例句卡 / 单词 + 例句 / 点击卡 / 听力卡 / 挖空卡）的**唯一登记源**。
///
/// Lapis 系模板（Lapis、Fushi 卡片、Kiku）与 Senren 都用「开关字段」决定正面画什么：填任意字符
/// 就开，全空 = 单词卡。以前同一组卡型在三处各写一遍——复习浏览的批量设卡型（只认 Lapis 字段名）、
/// Fushi 卡面的正面判定（只认 Fushi 卡片字段名），制卡则根本选不了卡型（内置类型的固定映射不含
/// 开关字段，制卡按钮的字段模板也够不着）。现在三处都从这里取：
///
/// * [CardType]：卡型本身与它的 wire 名（控制通道 / CLI / 持久化共用）。
/// * [CardTypeSwitches]：某个笔记类型上「哪个字段是哪个开关」——按字段**角色**认
///   （[FieldRoleConsumer.cardTypeSwitch]），所以 Lapis / Fushi 卡片 / Kiku 的 `IsAudioCard` 与
///   Senren 的 `audioCard` 是同一个开关；没有的开关 = 这个笔记类型不支持那种卡型。
/// * [applyCardType]：在一份字段映射上设卡型（制卡用，Anki 与 Fushi 复习两条后端同一实现）。
///
/// 设卡型 = 打开它的开关、**关掉其余所有开关**。于是写入不受各模板自己的开关优先级影响；
/// 读一条笔记现在是哪种卡型（[CardTypeSwitches.typeOf]，手改出多个开关同时开着时才有分歧）则按
/// 模板族各自的优先级判（[CardTypeTemplateFamily]：Lapis 系例句卡优先、Senren 听力卡优先）。
library;

import 'fushi_field_role.dart';

/// 开关字段打开时写的值（与 Lapis / Fushi 卡片出厂映射的 `x` 一致）。
const String kCardTypeSwitchOn = 'x';

/// 卡型。[switchRole] 是打开它的开关字段角色；[word] 没有开关（全部关掉）。
enum CardType {
  /// 正面只有单词（所有开关都关）。
  word(null),

  /// 正面只有例句。
  sentence(FushiFieldRole.isSentenceCard),

  /// 正面单词 + 例句（Fushi 卡片新制卡的出厂卡型）。
  wordAndSentence(FushiFieldRole.isWordAndSentenceCard),

  /// 正面单词，点一下展开例句。
  click(FushiFieldRole.isClickCard),

  /// 正面播例句音频、例句里的目标词遮住。
  audio(FushiFieldRole.isAudioCard),

  /// 静默挖空：正面只有挖掉目标词（例句里全部 `<b>`）的例句，没有音频；提示默认折叠。只有 Fushi
  /// 卡片有这个开关（`IsClozeCard`）。
  cloze(FushiFieldRole.isClozeCard);

  const CardType(this.switchRole);

  /// 打开这个卡型的开关字段角色；[word] 为 null。
  final FushiFieldRole? switchRole;

  /// wire 名（控制通道参数、CLI、设置与制卡方案的持久化值）：`word` / `sentence` /
  /// `word-and-sentence` / `click` / `audio` / `cloze`。冻结，不改。
  String get wire => switch (this) {
    CardType.wordAndSentence => 'word-and-sentence',
    _ => name,
  };

  /// 认 [wire] 名，也认 Dart 名（`wordAndSentence`）；认不出为 null。
  static CardType? tryParse(String? raw) {
    if (raw == null) return null;
    for (final CardType t in values) {
      if (t.wire == raw || t.name == raw) return t;
    }
    return null;
  }
}

/// 全部开关角色（顺序 = [CardTypeTemplateFamily.lapis] 的判定优先级）。挖空卡是 Fushi 卡片的
/// 扩展开关，排在 Lapis 的四个之后。
const List<FushiFieldRole> kCardTypeSwitchRoles = <FushiFieldRole>[
  FushiFieldRole.isSentenceCard,
  FushiFieldRole.isWordAndSentenceCard,
  FushiFieldRole.isClickCard,
  FushiFieldRole.isAudioCard,
  FushiFieldRole.isClozeCard,
];

/// 卡型开关的模板族：同时开着多个开关时，模板正面按哪个顺序判。**唯一登记**——读笔记卡型
/// （[CardTypeSwitches.typeOf]）只查这张表，不在调用方另写优先级。
enum CardTypeTemplateFamily {
  /// Lapis / Fushi 卡片 / Kiku（开关叫角色自己的名字 `Is…Card`）：模板里
  /// 例句 > 单词 + 例句 > 点击 > 听力（> 挖空，只有 Fushi 卡片有）。
  lapis(kCardTypeSwitchRoles),

  /// Senren（camelCase 开关 `sentenceCard` / `audioCard`）：正面模板先判 `{{#audioCard}}`，
  /// `sentenceCard` 整段包在 `{{^audioCard}}` 里，所以听力 > 例句。
  senren(<FushiFieldRole>[
    FushiFieldRole.isAudioCard,
    FushiFieldRole.isSentenceCard,
  ]);

  const CardTypeTemplateFamily(this.precedence);

  /// 同时开着多个开关时的判定顺序（靠前的赢）。
  final List<FushiFieldRole> precedence;

  /// 按一个笔记类型上认出的开关字段（角色 → 字段名）定模板族：有任何一个开关叫角色自己的
  /// 名字（[isFieldRoleOwnName]）就是 [lapis]；全是靠同义名认出来的（Senren 的写法）是 [senren]。
  static CardTypeTemplateFamily of(Map<FushiFieldRole, String> fieldOf) =>
      fieldOf.isEmpty ||
          fieldOf.entries.any(
            (MapEntry<FushiFieldRole, String> e) =>
                isFieldRoleOwnName(e.value, e.key),
          )
      ? CardTypeTemplateFamily.lapis
      : CardTypeTemplateFamily.senren;
}

/// 一个笔记类型上的卡型开关：开关角色 → 字段名（只含这个笔记类型真有的开关）。
class CardTypeSwitches {
  CardTypeSwitches._(this.fieldOf)
    : family = CardTypeTemplateFamily.of(fieldOf);

  /// 按字段名（任意笔记类型的字段清单）认开关。同一角色有多个字段时取第一个。
  factory CardTypeSwitches.of(Iterable<String> fieldNames) {
    final Map<FushiFieldRole, String> found = <FushiFieldRole, String>{};
    for (final String name in fieldNames) {
      final FushiFieldRole? role = fieldRoleFor(
        name,
        FieldRoleConsumer.cardTypeSwitch,
      );
      if (role != null && kCardTypeSwitchRoles.contains(role)) {
        found.putIfAbsent(role, () => name);
      }
    }
    return CardTypeSwitches._(Map<FushiFieldRole, String>.unmodifiable(found));
  }

  /// 开关角色 → 这个笔记类型上的字段名。
  final Map<FushiFieldRole, String> fieldOf;

  /// 这个笔记类型的模板族（定 [typeOf] 的判定优先级）。
  final CardTypeTemplateFamily family;

  /// 一个开关都没有：这个笔记类型没有卡型（不是 Lapis 系 / Senren 模板）。
  bool get isEmpty => fieldOf.isEmpty;

  /// 能不能设成 [type]：要有开关字段，且 [type] 自己的开关存在（[CardType.word] 只要有开关可关）。
  bool supports(CardType type) {
    if (fieldOf.isEmpty) return false;
    final FushiFieldRole? on = type.switchRole;
    return on == null || fieldOf.containsKey(on);
  }

  /// 这个笔记类型支持的卡型（[CardType.values] 的顺序）。
  List<CardType> get supported => <CardType>[
    for (final CardType t in CardType.values)
      if (supports(t)) t,
  ];

  /// 设成 [type] 时每个开关字段的值（字段名 → [kCardTypeSwitchOn] / 空串）；不支持时为 null。
  Map<String, String>? valuesFor(CardType type) {
    if (!supports(type)) return null;
    return <String, String>{
      for (final MapEntry<FushiFieldRole, String> e in fieldOf.entries)
        e.value: e.key == type.switchRole ? kCardTypeSwitchOn : '',
    };
  }

  /// 一条笔记（字段名 → 值）现在是哪种卡型：按这个笔记类型的模板族正面的优先级
  /// （[CardTypeTemplateFamily.precedence]；Lapis 系例句优先、Senren 听力优先），都没开 = 单词卡。
  /// 值只要有非空白内容就算开（与模板 `{{#字段}}` 同义）。
  CardType typeOf(Map<String, String> valuesByName) {
    for (final FushiFieldRole role in family.precedence) {
      final String? field = fieldOf[role];
      if (field != null && (valuesByName[field] ?? '').trim().isNotEmpty) {
        return CardType.values.firstWhere((CardType t) => t.switchRole == role);
      }
    }
    return CardType.word;
  }
}

/// 在一份字段映射上设卡型 [type]（null = 不改，原样返回）。
///
/// [fieldNameOfKey]：这个笔记类型**全部**字段的「映射键 → 字段名」（Anki 后端键就是字段名；Fushi
/// 复习的键是 fieldId）。开关字段不在 [mapping] 里也会加进去——内置类型的出厂映射不含开关，
/// 只替换已有键就设不了卡型。笔记类型不支持 [type]（没有对应开关）时原样返回：宁可保持映射里的
/// 卡型，也不把卡悄悄变成单词卡。
Map<String, String> applyCardType(
  Map<String, String> mapping,
  CardType? type, {
  required Map<String, String> fieldNameOfKey,
}) {
  if (type == null) return mapping;
  final CardTypeSwitches switches = CardTypeSwitches.of(fieldNameOfKey.values);
  final Map<String, String>? values = switches.valuesFor(type);
  if (values == null) return mapping;
  final Map<String, String> out = <String, String>{...mapping};
  for (final MapEntry<String, String> e in fieldNameOfKey.entries) {
    final String? value = values[e.value];
    if (value != null) out[e.key] = value;
  }
  return out;
}
