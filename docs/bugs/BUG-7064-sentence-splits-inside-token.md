## BUG-7064 · 英文句点夹在 NO.11、3.5 里也被当成句末
- **报告**：2026-12-10（反馈 -0EmSzVTaa，视觉小说单句模式）
- **真实性**：✅ 真 bug。`fushi/assets/reader_engine/selection.js` `getSentenceContext`、`mode_vn.js` `buildSentenceUnits`、`fushi/assets/popup/selection.js`、`fushi/lib/src/lookup/sentence_extraction.dart` 都只看字符在不在句末标点表里，不看上下文，英文句点一律断句，制卡例句也跟着缺半句。
- **[x] ① 已修复** — 判据收成「这个位置是不是句末」`isSentenceDelimiterAt`：句点后面紧跟数字 / 小写字母（NO.11、3.5、example.com），或夹在两个大写字母之间（U.S.A）时不断。四处取句都改走它。
- **[x] ② 已加自动化测试** — `reader_get_sentence_context_boundary_test.js` CASE 15、`reader_selection_viewport_behavior_test.js`、`sentence_extraction_test.dart`。
- **备注**：「Mr. Smith」这类缩写后面带空格的仍会断，没有处理。
