## BUG-5850 · galgame-scrape-dialog-use-does-not-close
- **报告**：2026-12-05（第 3 批收口全量测试中发现，非用户报告；develop 基线 0dde208e44 上同样红）
- **真实性**：✅ 真（develop 已有，非第 3 批引入）。`fushi/test/mining/galgame_scrape_dialog_test.dart`「已有封面时点『使用』显式覆盖：下载新封面并改写 coverPath」「在线搜索封面模式：『使用』只换封面，不落源快照、不改显示名（拍板 left3612）」：点「使用」后弹窗 20s 内不关，本机与 linux 都红。根因未定位。
- **[x] ① 已修复（3f7b61ed4c，第 6 批 `arch/b6-bugs-misc` 核对后结案）** — 不是产品代码卡住：用例等「树里没有弹窗」，而 `pumpRealUntil` 只 `pump(Duration.zero)`、不推进假时钟，路由退场动画永远播不完，弹窗 pop 了也一直在树里。改成等弹窗 pop 出结果（`pumpUntilPopped`），再 `pumpAndSettle` 收退场动画。同类（等待条件与断言读的状态错位）由 BUG-5855 盘点。
- **[x] ② 已加自动化测试** — 原用例即回归测试：integration/batch6 尖端 0588ed2bc5 上 `galgame_scrape_dialog_test.dart` 全绿。
- **备注**：develop 已有。
