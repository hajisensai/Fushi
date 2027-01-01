## BUG-6957 · 没有词频的词，复习卡上显示「9999999」
- **报告**：2026-12-25（录 3.5.0 宣传片时发现：只装释义词典、没装词频词典，查词制卡后翻开背面，读音行旁边的词频标签写着「9999999」）
- **真实性**：✅ 真 bug。查不到词频时 `fushi/assets/popup/popup.js:3198` 返回占位数 `DEFAULT_HARMONIC_RANK`（`popup.js:219`，`'9999999'`），本意是让 Anki 按词频排序时把它排到最后。Fushi 卡片把同一个字段当作给人看的词频：软件内 `fushi/lib/src/pages/implementations/srs/srs_fushi_card_view.dart:890`、`:543` 与 `fushi/lib/src/srs/srs_fushi_card_plan.dart:52`、`:91` 只判字段有没有内容，占位数算「有」；导出到 Anki 的模板（`packages/fushi_anki/lib/src/fushi_card_template_data.dart:14`、`:129`，`fushi_card_blocks.dart:729`）是同一套条件，也会显示。
- **[x] ① 已修复** — 「有没有真词频」收成一处判据 `hasFrequencyRank`（`packages/fushi_anki/lib/src/frequency_rank_field.dart`），软件内卡面三处显示都用它；占位数照旧写进字段供 Anki 排序。模板的词频标签带上字段值，由 `styling.css` 按同一个占位数隐藏，聚合模式下没有真词频时改出明细；旧模板与旧区块片段登记进历史版本，已存下的卡片不用改。查词弹窗的聚合词频同样不再显示占位数。
- **[x] ② 已加自动化测试** — `packages/fushi_anki/test/frequency_rank_field_test.dart`（判据，以及弹窗、样式、常量三处同值）、`fushi/test/srs/srs_fushi_card_view_test.dart`「排序用的占位数不算词频」、`packages/fushi_anki/test/fushi_card_template_history_guard_test.dart` 与 `fushi_card_template_sync_test.dart`（模板同步与历史登记）。
- **备注**：Lapis 等只拿这个字段排序的笔记类型不受影响，占位数对它们仍然有用。
