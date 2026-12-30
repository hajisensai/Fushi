## BUG-6878 · 没有词频的词，复习卡上显示「9999999」
- **报告**：2026-12-25（录 3.5.0 宣传片时发现：只装释义词典、没装词频词典，查词制卡后翻开背面，读音行旁边的词频标签写着「9999999」）
- **真实性**：✅ 真 bug。查不到词频时 `fushi/assets/popup/popup.js:3198` 返回占位数 `DEFAULT_HARMONIC_RANK`（`popup.js:219`，`'9999999'`），本意是让 Anki 按词频排序时把它排到最后。Fushi 卡片把同一个字段当作给人看的词频：软件内 `fushi/lib/src/pages/implementations/srs/srs_fushi_card_view.dart:890`、`:543` 与 `fushi/lib/src/srs/srs_fushi_card_plan.dart:52`、`:91` 只判字段有没有内容，占位数算「有」；导出到 Anki 的模板（`packages/fushi_anki/lib/src/fushi_card_template_data.dart:14`、`:129`，`fushi_card_blocks.dart:729`）是同一套条件，也会显示。
- **[ ] ① 未修复** — 排序用的占位数和给人看的词频是两件事，要在一处分开：软件内与模板共用同一条「这个词有没有真词频」的判据。改模板要动内置模板的历史版本登记（`fushi_card_template_history.dart`），已经存下的卡片也要能正确隐藏，所以不能只改制卡那一端。
- **[ ] ② 未加自动化测试** — 占位数的卡，软件内与模板都不出词频标签；真词频照常显示。
- **备注**：Lapis 等只拿这个字段排序的笔记类型不受影响，占位数对它们仍然有用。
