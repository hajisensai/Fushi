/// 词频字段（`FrequencyRank` / FreqSort）里「查不到词频」的占位数。
///
/// 制卡端（查词弹窗 popup.js 的 `DEFAULT_HARMONIC_RANK`）写它，好让 Anki 按词频排序时把没有
/// 词频的词排到最后。它只给排序用，不是给人看的词频。Fushi 模板的 styling.css 按同一个值
/// 隐藏标签（frequency_rank_field_test 核对三处一致）。
const String kFrequencyRankPlaceholder = '9999999';

/// 词频字段的值 [field] 是不是真词频：有内容，且不是 [kFrequencyRankPlaceholder]。凡是把
/// 这个字段显示给人看的地方都用它判，不只判「有没有内容」。
bool hasFrequencyRank(String? field) {
  final String value = (field ?? '').trim();
  return value.isNotEmpty && value != kFrequencyRankPlaceholder;
}
