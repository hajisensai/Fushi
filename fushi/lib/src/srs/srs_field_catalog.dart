/// 字段说明目录：把 Lapis / Fushi 卡片沿用的那批英文字段名（`ExpressionFurigana`、
/// `IsWordAndSentenceCard`……）翻译成「这个字段装什么、在卡面哪里出现」。
///
/// 这些字段名是为了与 Anki 生态（Lapis 笔记类型、Yomitan 制卡）互通才保留的，不能改名；
/// 所以名字不动，只在界面上配一个人话名字 + 说明 + 示例。目录**按字段名**匹配，不限于内置
/// 笔记类型：从 Anki 导入的 Lapis 牌组字段名一模一样，同样受益。用户自己给字段写了说明
/// （[SrsFieldDef.description]）时以用户的为准。
///
/// [SrsFieldInfo.suggestedSize] 等是可视化模板编辑器「按字段自动生成布局」时的默认摆法。
library;

import 'package:fushi_anki/fushi_anki_core.dart'
    show FushiFieldKind, FushiFieldRole;
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi/src/srs/srs_visual_template.dart';
import 'package:fushi/i18n/strings.g.dart';

/// 字段内容的大类（决定图标、示例怎么画、自动布局放不放）。与字段角色同一个枚举
/// （[FushiFieldKind]）：已知字段的大类就是它角色上声明的那个。
typedef SrsFieldKind = FushiFieldKind;

/// 一个已知字段的说明。大类与背面顺序来自字段角色（[FushiFieldRole]，唯一登记源），这里只补
/// 界面用的示例与自动布局摆法。
class SrsFieldInfo {
  const SrsFieldInfo({
    required this.role,
    required this.aiDescription,
    required this.example,
    this.suggestedSize = SrsVisualSize.body,
    this.suggestedFilter = SrsVisualFilter.plain,
  });

  final FushiFieldRole role;

  SrsFieldKind get kind => role.kind;

  /// 交给 AI 的一句英文短语（`{{note}}` 的 `meaning`、`{{target_meaning}}`）：写给模型看的
  /// 「这个字段装什么」，不是界面帮助（不讲怎么开、点了跳哪）。不走 i18n——它是发给模型的。
  final String aiDescription;

  /// 示例值（纯文字示意；图片 / 音频给的是说明性的占位文字）。
  final String example;

  final SrsVisualSize suggestedSize;
  final SrsVisualFilter suggestedFilter;

  /// 自动布局时在背面的先后（小的在上）；null = 自动布局不放（开关 / 数据 / 与别的字段重复）。
  int? get backOrder => role.backOrder;
}

/// [role] 的说明（按角色穷举：加一个角色不补这里编译不过）。
SrsFieldInfo srsFieldInfoOf(FushiFieldRole role) => switch (role) {
  FushiFieldRole.term => SrsFieldInfo(
    role: role,
    aiDescription: 'headword',
    example: '食べる',
    suggestedSize: SrsVisualSize.display,
  ),
  FushiFieldRole.termFurigana => SrsFieldInfo(
    role: role,
    aiDescription: 'headword with readings in 漢字[かな] form',
    example: '食[た]べる',
    suggestedSize: SrsVisualSize.display,
    suggestedFilter: SrsVisualFilter.furigana,
  ),
  FushiFieldRole.termReading => SrsFieldInfo(
    role: role,
    aiDescription: 'headword reading (kana)',
    example: 'たべる',
    suggestedSize: SrsVisualSize.small,
  ),
  FushiFieldRole.ipa => SrsFieldInfo(
    role: role,
    aiDescription: 'dictionary pronunciation in IPA',
    example: '[ˈdɪkʃənəri]',
    suggestedSize: SrsVisualSize.small,
  ),
  FushiFieldRole.termAudio => SrsFieldInfo(
    role: role,
    aiDescription: 'headword audio',
    example: '[sound:taberu.mp3]',
  ),
  FushiFieldRole.lookupSelection => SrsFieldInfo(
    role: role,
    aiDescription: 'part of the dictionary entry the user selected',
    example: 'to eat',
  ),
  FushiFieldRole.mainDefinition => SrsFieldInfo(
    role: role,
    aiDescription: 'dictionary definition',
    example: '食物を口に入れ、かんで飲みこむ。',
  ),
  FushiFieldRole.definitionMedia => SrsFieldInfo(
    role: role,
    aiDescription: 'picture for the definition',
    example: '<img>',
  ),
  FushiFieldRole.sentence => SrsFieldInfo(
    role: role,
    aiDescription: 'example sentence; <b> marks the headword',
    example: '毎朝パンを<b>食べる</b>。',
    suggestedSize: SrsVisualSize.title,
  ),
  FushiFieldRole.sentenceFurigana => SrsFieldInfo(
    role: role,
    aiDescription: 'example sentence with readings in 漢字[かな] form',
    example: '毎朝[まいあさ]パンを 食[た]べる。',
    suggestedFilter: SrsVisualFilter.furigana,
  ),
  FushiFieldRole.sentenceTranslation => SrsFieldInfo(
    role: role,
    aiDescription: 'translation of the sentence',
    example: 'I eat bread every morning.',
    suggestedSize: SrsVisualSize.small,
  ),
  FushiFieldRole.sentenceAudio => SrsFieldInfo(
    role: role,
    aiDescription: 'sentence audio',
    example: '[sound:sentence.mp3]',
  ),
  FushiFieldRole.media => SrsFieldInfo(
    role: role,
    aiDescription: 'screenshot or clip from the source',
    example: '<img>',
  ),
  FushiFieldRole.glossary => SrsFieldInfo(
    role: role,
    aiDescription: 'all dictionary entries',
    example: '1. to eat  2. to live on',
    suggestedSize: SrsVisualSize.small,
  ),
  FushiFieldRole.hint => SrsFieldInfo(
    role: role,
    aiDescription: 'hint shown on the front',
    example: '動詞',
    suggestedFilter: SrsVisualFilter.hint,
  ),
  FushiFieldRole.isWordAndSentenceCard ||
  FushiFieldRole.isClickCard ||
  FushiFieldRole.isSentenceCard ||
  FushiFieldRole.isAudioCard ||
  FushiFieldRole.isClozeCard => SrsFieldInfo(
    role: role,
    aiDescription: 'card-type flag (non-empty = on)',
    example: 'x',
  ),
  FushiFieldRole.pitchPosition => SrsFieldInfo(
    role: role,
    aiDescription: 'pitch accent position (number)',
    example: '2',
  ),
  FushiFieldRole.pitchCategories => SrsFieldInfo(
    role: role,
    aiDescription: 'pitch accent pattern names',
    example: 'nakadaka',
  ),
  FushiFieldRole.frequency => SrsFieldInfo(
    role: role,
    aiDescription: 'frequency ranks by corpus',
    example: 'JPDB: 1234',
    suggestedSize: SrsVisualSize.small,
  ),
  FushiFieldRole.frequencyRank => SrsFieldInfo(
    role: role,
    aiDescription: 'single frequency rank for sorting',
    example: '1234',
  ),
  FushiFieldRole.source => SrsFieldInfo(
    role: role,
    aiDescription: 'where the sentence came from',
    example: '『作品名』 00:12:34',
    suggestedSize: SrsVisualSize.small,
  ),
};

/// [fieldName] 的已知说明；不认识返回 null。
///
/// 按精确字段名认角色（Lapis 名与 Fushi 卡片名都认，[FushiFieldRole.ofFieldName]）：从 Anki
/// 导入的 Lapis 牌组字段名一模一样，同样受益。
SrsFieldInfo? srsKnownField(String fieldName) {
  final FushiFieldRole? role = FushiFieldRole.ofFieldName(fieldName);
  return role == null ? null : srsFieldInfoOf(role);
}

/// 已知字段的人话名字（按界面语言）；不认识返回 null。
String? srsKnownFieldLabel(
  String fieldName,
) => switch (FushiFieldRole.ofFieldName(fieldName)) {
  FushiFieldRole.term => t.srs_field_info_expression_name,
  FushiFieldRole.termFurigana => t.srs_field_info_expression_furigana_name,
  FushiFieldRole.termReading => t.srs_field_info_expression_reading_name,
  FushiFieldRole.ipa => t.srs_field_info_ipa_name,
  FushiFieldRole.termAudio => t.srs_field_info_expression_audio_name,
  FushiFieldRole.lookupSelection => t.srs_field_info_selection_text_name,
  FushiFieldRole.mainDefinition => t.srs_field_info_main_definition_name,
  FushiFieldRole.definitionMedia => t.srs_field_info_definition_picture_name,
  FushiFieldRole.sentence => t.srs_field_info_sentence_name,
  FushiFieldRole.sentenceFurigana => t.srs_field_info_sentence_furigana_name,
  FushiFieldRole.sentenceTranslation =>
    t.srs_field_info_sentence_translation_name,
  FushiFieldRole.sentenceAudio => t.srs_field_info_sentence_audio_name,
  FushiFieldRole.media => t.srs_field_info_picture_name,
  FushiFieldRole.glossary => t.srs_field_info_glossary_name,
  FushiFieldRole.hint => t.srs_field_info_hint_name,
  FushiFieldRole.isWordAndSentenceCard =>
    t.srs_field_info_is_word_and_sentence_card_name,
  FushiFieldRole.isClickCard => t.srs_field_info_is_click_card_name,
  FushiFieldRole.isSentenceCard => t.srs_field_info_is_sentence_card_name,
  FushiFieldRole.isAudioCard => t.srs_field_info_is_audio_card_name,
  FushiFieldRole.isClozeCard => t.srs_field_info_is_cloze_card_name,
  FushiFieldRole.pitchPosition => t.srs_field_info_pitch_position_name,
  FushiFieldRole.pitchCategories => t.srs_field_info_pitch_categories_name,
  FushiFieldRole.frequency => t.srs_field_info_frequency_name,
  FushiFieldRole.frequencyRank => t.srs_field_info_freq_sort_name,
  FushiFieldRole.source => t.srs_field_info_misc_info_name,
  null => null,
};

/// 已知字段的说明（按界面语言）；不认识返回 null。
String? srsKnownFieldDescription(
  String fieldName,
) => switch (FushiFieldRole.ofFieldName(fieldName)) {
  FushiFieldRole.term => t.srs_field_info_expression_desc,
  FushiFieldRole.termFurigana => t.srs_field_info_expression_furigana_desc,
  FushiFieldRole.termReading => t.srs_field_info_expression_reading_desc,
  FushiFieldRole.ipa => t.srs_field_info_ipa_desc,
  FushiFieldRole.termAudio => t.srs_field_info_expression_audio_desc,
  FushiFieldRole.lookupSelection => t.srs_field_info_selection_text_desc,
  FushiFieldRole.mainDefinition => t.srs_field_info_main_definition_desc,
  FushiFieldRole.definitionMedia => t.srs_field_info_definition_picture_desc,
  FushiFieldRole.sentence => t.srs_field_info_sentence_desc,
  FushiFieldRole.sentenceFurigana => t.srs_field_info_sentence_furigana_desc,
  FushiFieldRole.sentenceTranslation =>
    t.srs_field_info_sentence_translation_desc,
  FushiFieldRole.sentenceAudio => t.srs_field_info_sentence_audio_desc,
  FushiFieldRole.media => t.srs_field_info_picture_desc,
  FushiFieldRole.glossary => t.srs_field_info_glossary_desc,
  FushiFieldRole.hint => t.srs_field_info_hint_desc,
  FushiFieldRole.isWordAndSentenceCard =>
    t.srs_field_info_is_word_and_sentence_card_desc,
  FushiFieldRole.isClickCard => t.srs_field_info_is_click_card_desc,
  FushiFieldRole.isSentenceCard => t.srs_field_info_is_sentence_card_desc,
  FushiFieldRole.isAudioCard => t.srs_field_info_is_audio_card_desc,
  FushiFieldRole.isClozeCard => t.srs_field_info_is_cloze_card_desc,
  FushiFieldRole.pitchPosition => t.srs_field_info_pitch_position_desc,
  FushiFieldRole.pitchCategories => t.srs_field_info_pitch_categories_desc,
  FushiFieldRole.frequency => t.srs_field_info_frequency_desc,
  FushiFieldRole.frequencyRank => t.srs_field_info_freq_sort_desc,
  FushiFieldRole.source => t.srs_field_info_misc_info_desc,
  null => null,
};

/// 字段在界面上显示的名字：已知字段给人话名字，其余原样用字段名。
String srsFieldDisplayName(SrsFieldDef field) =>
    srsKnownFieldLabel(field.name) ?? field.name;

/// 字段在界面上显示的说明：用户写的优先，其次已知字段的内置说明；都没有返回空串。
String srsFieldDisplayDescription(SrsFieldDef field) =>
    field.description.isNotEmpty
    ? field.description
    : (srsKnownFieldDescription(field.name) ?? '');

/// 字段交给 AI 的说明：用户自己写的（[SrsFieldDef.description]）优先，其次已知字段的
/// [SrsFieldInfo.aiDescription]；都没有返回空串（调用方据此不写 `meaning`）。
String srsFieldModelDescription(SrsFieldDef field) =>
    field.description.isNotEmpty
    ? field.description
    : (srsKnownField(field.name)?.aiDescription ?? '');

/// 字段大类：已知字段按目录；未知字段按名字猜（含 audio / image 字样），猜不到算文字。
SrsFieldKind srsFieldKind(SrsFieldDef field) {
  final SrsFieldInfo? known = srsKnownField(field.name);
  if (known != null) return known.kind;
  final String n = field.name.toLowerCase();
  if (RegExp(r'audio|sound|发音|音频|音声').hasMatch(n)) {
    return SrsFieldKind.audio;
  }
  if (RegExp(r'image|picture|screenshot|图|画像').hasMatch(n)) {
    return SrsFieldKind.image;
  }
  return SrsFieldKind.text;
}
