## BUG-6440 · 合并门的全量 analyze 派到云端，每次都内存不够被杀
- **报告**：2026-12-24（#5762 合入后第一次真跑时看到：#5656 的合并门）
- **真实性**：✅ 真 bug，`fushi/tool/sched/sched_model.dart` 的 `kSchedCloudAnalyzeMb`。它按「整个 app 要 11.5 GB」放行，但那个数是只分析 `lib` 量出来的。真机器上整次 analyze 到 13.4 GB 被系统杀掉（`exit 247 oom-kill=1`），同样的镜像上再试两次也一样，限制虚拟机的堆（`--old_gen_heap_size`）没用。门随后不带云端重跑，结论没错，但白等了约 16 分钟：等机器、准备环境、跑到被杀。
- **[x] ① 已修复** — 整个 app 的 analyze 不再派给云端，也不为它等机器（`sched_policy.dart` `_nodeBar`）；合并门改成按顶层目录拆开派（`local_gate.dart` `judgeAnalyzeParts`，拆法沿用 `heavy_analyze_split.dart`），每块都证明干净才算，否则不带云端整个重跑。整个目录的 analyze 让给云端，不占本机。调度器代数 62。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_cloud_test.dart`「全量 analyze 不派给云端也不为它等」、`fushi/test/tools/local_gate_test.dart`「分块的 analyze」、`fushi/test/tools/sched_daemon_test.dart`「an analyze of lib asks a cloud machine」
- **备注**：实测 `lib` 11.5 GB（真机器）、`test` 7.2 GB（同样的镜像）。拆开后的合并门还没在真机器上跑过。
