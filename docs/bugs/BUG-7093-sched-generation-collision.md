## BUG-7093 · 两条改调度器的 PR 总会取到同一个代数
- **报告**：2027-01-02（用户：「怎么还在撞号，有问题就根本性修复。根本性优化调度器」）
- **真实性**：✅ 真 bug。根因：代数写在源码里、由每条分支自己加一（`fushi/tool/sched/sched_protocol.dart` `kSchedGeneration`），行为哈希登记 `sched_generation.json` 也由分支写，提交钩子和 `sched_protocol_test.dart` 还强制这么做。并行的两条 PR 从同一个 develop 出发，取到的必然是同一个号，后合的要改号、重测、重审（#6157、#6180；一天半从 86 涨到 114）。
- **[x] ① 已修复** — 号改由 develop 合并后取：`.github/workflows/sched-generation-settle.yml` 跑 `sched_generation.dart --settle`；分支不写号（`sched_generation_guard.sh` 拦）；新能力的门槛写 `kSchedSinceThis`，取号时换成数字；哈希不含代数那一行，取号前拉出的检出仍连共用调度器（`sched_launch.dart` `schedMergedUnchanged`）。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_generation_guard_test.dart`（两条分支同时改调度器、先后合并各得一个号；手写号被拦；未取号的检出）、`sched_scope_test.dart`、`sched_protocol_test.dart`。
- **备注**：同一机制的先例是 BUG 号（`bug-number-settle.yml`）。
