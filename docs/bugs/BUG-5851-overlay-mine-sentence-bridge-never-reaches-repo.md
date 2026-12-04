## BUG-5851 · overlay-mine-sentence-bridge-never-reaches-repo
- **报告**：2026-12-05（第 3 批收口全量测试中发现，非用户报告；develop 基线 0dde208e44 上同样红）
- **真实性**：✅ 真（develop 已有，非第 3 批引入）。`fushi/test/lookup/overlay_mine_sentence_behavior_test.dart` 5 条用例 20s 内 mine 桥一直没调到 `repo.mineEntry`，本机与 linux 都红。根因未定位。
- **[ ] ① 未修复** — 沿查词浮层制卡桥（JS → Dart → AnkiMiningContext）定位。
- **[ ] ② 未加自动化测试** — 现有用例即回归测试。
- **备注**：develop 已有。
