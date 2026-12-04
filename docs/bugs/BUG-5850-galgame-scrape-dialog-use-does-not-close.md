## BUG-5850 · galgame-scrape-dialog-use-does-not-close
- **报告**：2026-12-05（第 3 批收口全量测试中发现，非用户报告；develop 基线 0dde208e44 上同样红）
- **真实性**：✅ 真（develop 已有，非第 3 批引入）。`fushi/test/mining/galgame_scrape_dialog_test.dart`「已有封面时点『使用』显式覆盖：下载新封面并改写 coverPath」「在线搜索封面模式：『使用』只换封面，不落源快照、不改显示名（拍板 left3612）」：点「使用」后弹窗 20s 内不关，本机与 linux 都红。根因未定位。
- **[ ] ① 未修复** — 沿「使用」→ 封面下载 → 关弹窗链路定位卡住的 await。
- **[ ] ② 未加自动化测试** — 现有用例即回归测试。
- **备注**：develop 已有。
