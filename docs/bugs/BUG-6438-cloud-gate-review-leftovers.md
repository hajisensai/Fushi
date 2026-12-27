## BUG-6438 · 合并门用上云端机器后的五处收尾：golden 误红、双平台漏跑、信箱来回覆盖
- **报告**：2026-12-24（PR #5762 合入前审查发现；行号以该 PR 头 754051d6d23 为准）
- **真实性**：✅ 审查用真实判定函数复现了 1、2、5；3 用淘汰逻辑模拟；4 只读了代码。
  1. **误红（已修，PR #5762：`gateRunnableSuites`）**：快测清单含 golden 套件、且这轮有批次上了云端时，`fushi/tool/local_gate.dart:728`（`gateSuitesAgain`）把被 `--exclude-tags golden` 整份排除的套件当「没跑成」收进重跑，`judgeRunAgain` 必判红。改法：进 `runSuites` 前按 `distSuiteExcludedWhole` 去掉。
  2. **窄假绿（已修，PR #5762：`gateRunFinished`，首轮没写出 `summary.md` 就全部重跑）**：首轮用到云端又被中途结束、某个双平台套件只跑完一个平台时，`judgeRunAgain`（`local_gate.dart:748`）不看首轮退出状态，判绿。改法：首轮没正常跑完就全部重跑，或按「套件 × 平台」对账。
  3. **信箱来回覆盖**：同一个库的不同版本合计超过 8 份时，`fushi/tool/cloud_worker.dart:437` 起几台机器互相淘汰又推回，直到空闲 20 分钟退出。改法：推过的键被淘汰后不再重推。
  4. **交库永久失败时每约 5 秒重试**（`cloud_worker.dart:437`），同样以空闲 20 分钟为上限。
  5. **误红**：云端批次退出码非 0、但日志里每条都绿时不重跑、直接判红（`fushi/tool/test_flow/local_gate_baseline.dart:217`、`cloud_credit.dart` 的 `_batchBars`）。
- **[ ] ① 未修复** — 1、2 已修；3、4、5 未修
- **[ ] ② 未加自动化测试** — 1、2：`fushi/test/tools/local_gate_test.dart`；3、4、5 未加
- **备注**：都不影响 app；1、2、5 只影响本机合并门的判定，3、4 只多耗推送次数。
