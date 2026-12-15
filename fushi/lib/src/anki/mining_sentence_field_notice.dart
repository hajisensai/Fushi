import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_anki/fushi_anki_core.dart'
    show MiningCardStore, MiningFieldMappings;

/// 「句子非空，但卡上不会有句子」的提示文案；null = 不用提示（有字段接句子，或
/// 无法判定 / 没有任何映射——后者由制卡自己报「未配置」）。
///
/// [mappings] 是这张卡实际用的映射连同它出自哪一处
/// （`BaseAnkiRepository.effectiveFieldMappings`）。文案按出处选：落 Anki 的指向 Anki 的
/// 笔记类型与「创建 Lapis 卡组」；落 Fushi 复习的指向复习笔记类型自己的字段映射，不提
/// Anki（反馈 fvCxyVxE9l 的拍板：复习目标不弹 Anki 提示）。新增一种落点时这里的
/// `switch` 不补就编不过。
String? unmappedSentenceFieldNotice(MiningFieldMappings? mappings) {
  if (mappings == null ||
      mappings.byField.isEmpty ||
      mappings.consumesSentence) {
    return null;
  }
  return switch (mappings.store) {
    MiningCardStore.anki => t.card_mined_unmapped_sentence_field,
    MiningCardStore.review => t.card_mined_unmapped_sentence_field_review,
  };
}
