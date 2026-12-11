## BUG-6049 · local-gate-reuses-never-ran-suites-as-pass
- **报告**：2026-12-11（集成批次 2 合并任务：`local_gate` 在 8af9ca26e9 上的 tests 项）
- **真实性**：✅ 真 bug。第 3 轮 dist_test 汇总「4 of 1576 suite(s) never ran (no worker can run them)」（`test/floating_ball/app_floating_ball_host_test.dart`、`test/media/video/graphic_subtitle_track_ocr_test.dart`、`test/tools/dist_shim_test.dart`、`test/tools/dist_worker_watch_test.dart`），但 `.git/fushi-local-gate/records/8af9ca26e9….json` 的 tests 项把这 4 个记成 `pass`（1572 条全是 `pass`），下一轮 `--only=tests,packages` 同 sha 报「all 1572 selected suites reused」当成绿。
  根因：dist_test 按**放置**（路径 × 平台，`fushi/tool/test_flow/dist_plan.dart:1563` `distUnits` 给声明了 Windows + macOS 的套件各出一个 unit）调度，gate 读结果却按**路径**收：
  - `fushi/tool/test_flow/local_gate_baseline.dart:192` `suites[path] = run` 以路径为键——同一路径的 Windows 放置跑过就占住这个键；
  - `local_gate_baseline.dart:208` / `:210` `noFairRun: infra.difference(suites.keys…)`、`unplaceable: unplaceable.difference(suites.keys…)` 再把「另一平台放置没跑」按路径减掉，macOS 那份从 `unplaceable` 里消失；
  - `fushi/tool/test_flow/local_gate_reuse.dart:403` `gateSuiteStatuses` 于是给路径记 `kSuitePass`；`local_gate.dart:1621` 把它写进记录（该轮 dist_test 本身是红，记录里套件状态却全绿）；
  - 下一轮 `planGateSuites` → `reusableSuites` 把 1572 条全当可复用，`local_gate.dart:1941` 报「all N selected suites reused」为绿。
  即：一个套件只要有任一平台放置跑绿，其余平台放置「从未运行」就被吞掉，而且复用让这次红在后续轮次变绿。
- **[ ] ① 未修复** — 修法（合并优先规则：本 PR 只登记，单独开单修）：`GateDistRun` 的 `suites` / `noFairRun` / `unplaceable` 改按放置（路径 + 平台标签，与 `DistUnit.label` 同一真值）收，`unaccounted` 同样按放置算；`gateSuiteStatuses` 只给**所有放置都有公平运行**的路径记 pass / red，任一放置 `noFairRun` / `unplaceable` 的路径不进记录（下一轮 `gateSuitesToRun` 从 `all` 推导，自然重跑）。另：记录写入只收公平运行这条不变量要用类型钉住（按放置的键类型），而不是在路径集合上做差集。
- **[ ] ② 未加自动化测试** — 计划：`fushi/test/tools/local_gate_reuse_test.dart` 加用例——构造 batches.jsonl 里某路径 Windows 放置 ok、run.log 里同路径 `NO WORKER CAN RUN: <path> needs macos…`，断言 `readGateDistRun(...).unplaceable` 含它、`gateSuiteStatuses` 不给它记 `pass`、`planGateSuites` 把它放进 `run`。
- **备注**：同类风险——凡把 dist_test 结果按路径折叠的读取点（`unaccounted`、rerun 分类 `reruns[path]`）都要随放置键一起改。
