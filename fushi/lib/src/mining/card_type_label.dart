// 卡型（`CardType`，fushi_anki card_type.dart）的界面文字与「能选哪些卡型」的唯一实现：
// 复习浏览的批量设卡型、设置 › 制卡「卡型」行、制卡方案编辑器都从这里取，三处列出的卡型与
// 文字不会各写一份而漂移。与设计系统无关（只出文字与选项清单，控件由调用方的公共组件画）。
library;

import 'package:fushi_anki/fushi_anki_core.dart'
    show CardType, CardTypeSwitches;

import 'package:fushi/i18n/strings.g.dart';

/// 卡型的文字。
String cardTypeLabel(CardType type) => switch (type) {
  CardType.word => t.card_type_word,
  CardType.sentence => t.card_type_sentence,
  CardType.wordAndSentence => t.card_type_word_and_sentence,
  CardType.click => t.card_type_click,
  CardType.audio => t.card_type_audio,
  CardType.cloze => t.card_type_cloze,
};

/// 卡型下拉的选项：null（「照笔记类型」/「跟随设置」，由调用方给文字）+ [fieldNames] 这个
/// 笔记类型支持的卡型（[CardTypeSwitches.supported] 的顺序）。[current] 是已存的选择：笔记
/// 类型不支持它时也列在末尾（不静默丢掉，调用方另行提示它不生效）。
List<CardType?> cardTypeChoices(
  Iterable<String> fieldNames, {
  CardType? current,
}) {
  final List<CardType> supported = CardTypeSwitches.of(fieldNames).supported;
  return <CardType?>[
    null,
    ...supported,
    if (current != null && !supported.contains(current)) current,
  ];
}

/// [current] 已选、但 [fieldNames] 这个笔记类型没有它的开关（制卡时不生效，卡保持映射里的卡型）。
bool cardTypeUnsupported(Iterable<String> fieldNames, CardType? current) =>
    current != null && !CardTypeSwitches.of(fieldNames).supports(current);

/// 「卡型」设置行（`card_creation.anki.card_type`）里「照笔记类型」（`AnkiSettings.cardType`
/// 为 null）的值 token；其余 token 是 [CardType.wire]。设置页、设置搜索、`fushi_cli config`
/// 共用这一套 token（冻结）。它不是任何卡型的 wire 名，[CardType.tryParse] 认它为 null。
const String kCardTypeFollowNoteTypeToken = 'note-type';

/// [type] 在「卡型」设置行里的 token（null = [kCardTypeFollowNoteTypeToken]）。
String cardTypeSettingToken(CardType? type) =>
    type?.wire ?? kCardTypeFollowNoteTypeToken;
