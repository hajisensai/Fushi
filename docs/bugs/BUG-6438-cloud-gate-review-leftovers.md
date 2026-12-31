## BUG-6438 · 合并门用上云端机器后的五处收尾：golden 误红、双平台漏跑、信箱来回覆盖
- **报告**：2026-12-24（PR #5762 合入前审查发现；行号以该 PR 头 754051d6d23 为准）
- **真实性**：✅ 审查用真实判定函数复现了 1、2、5；3 用淘汰逻辑模拟；4 只读了代码。
  1. **误红（已修，PR #5762：`gateRunnableSuites`）**：快测清单含 golden 套件、且这轮有批次上了云端时，`fushi/tool/local_gate.dart:728`（`gateSuitesAgain`）把被 `--exclude-tags golden` 整份排除的套件当「没跑成」收进重跑，`judgeRunAgain` 必判红。改法：进 `runSuites` 前按 `distSuiteExcludedWhole` 去掉。
  2. **窄假绿（已修，PR #5762：`gateRunFinished`，首轮没写出 `summary.md` 就全部重跑）**：首轮用到云端又被中途结束、某个双平台套件只跑完一个平台时，`judgeRunAgain`（`local_gate.dart:748`）不看首轮退出状态，判绿。改法：首轮没正常跑完就全部重跑，或按「套件 × 平台」对账。
  3. **信箱来回覆盖**：同一个库的不同版本合计超过 8 份时，`fushi/tool/cloud_worker.dart:437` 起几台机器互相淘汰又推回，直到空闲 20 分钟退出。改法：推过的键被淘汰后不再重推。
  4. **交库永久失败时反复重试（原报告约 5 秒一次）**（`cloud_worker.dart:437`），同样以空闲 20 分钟为上限。
  5. **误红**：云端批次退出码非 0、但日志里每条都绿时不重跑、直接判红（`fushi/tool/test_flow/local_gate_baseline.dart:217`、`cloud_credit.dart` 的 `_batchBars`）。
- **[ ] ① 未修复** — 1、2 已修；3、4、5 未修
- **[ ] ② 未加自动化测试** — 1、2：`fushi/test/tools/local_gate_test.dart`；3、4、5 未加
- **备注**：都不影响 app；1、2、5 只影响本机合并门的判定，3、4 只多耗推送次数。

### 复核（#5564，`2b7ee37dac36`）

- 1、2 在 `27c6db1a78` 已修，3、4、5 仍在。
- 3 用 `cloudNativeDrop` 模拟。信箱已有同一库的键 1～8，两台机器分别持有 1～8 和 9。交替四轮，8 和 9 每轮互相挤掉，产生八次推送需求。`cloud_worker.dart` 的 `_fetchNative` 把 `_nativeKept` 换成信箱现存的集合，`_haveNew` 又把被挤掉的版本当成新产物。
- 4 在 `1173515f31` 后有变化。现在 `_share` 遇异常至少等 20 秒再试（`cloud_worker.dart:534–548`），仍没有区分永久失败和临时冲突。
- 5 在本机按 `cloud_credit_test.dart` 的结构回放两份套件，设 `node=cloud-1`、`purpose=first`、`outcome=failed`、退出码 1，两条 `testDone` 均为 `success`。无论最后的 `done.success` 是真是假，`cloudUnproven` 的重跑集合均为空，`readGateDistRun` 却把两套件都判为失败。换成 `ok`、退出码 0，既不重跑也没有失败。未调用云端机器。
