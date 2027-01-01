## BUG-7069 · 多本音调词典时卡片里同一个音调重复
- **报告**：2026-11-27（反馈 g6FChvnRaz）
- **真实性**：✅ 真 bug。`tools/popup/src/00-core.js` `pitchPositionEntries` 逐词典把音调拼起来；前面的合并只认整组相同，一本标 [2][0]、另一本只标 [2] 时合不掉，卡片出现 [2][0][2]。
- **[x] ① 已修复** — 按条目去重，顺序取首次出现；列表与单行两个字段同源。
- **[x] ② 已加自动化测试** — `fushi/test/pages/popup_pitch_positions_inline_test.js`。
- **备注**：
