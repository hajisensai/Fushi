## BUG-6445 · 合并门的整仓代码分析派到云端会因内存不够被杀
- **报告**：2026-12-24（用户：整个仓库的代码分析在云端跑不下，那你解决一下）
- **真实性**：✅ 真 bug。`fushi/tool/local_gate.dart` 的 analyze 整仓一次派给云端：cloud-8 上跑了 793 秒，峰值 13357 MB 时被系统杀掉（exit 247，oom-kill=1），再到别处从头跑。当初认为放得下，是因为量到的 11462 MB 其实是只分析 `lib` 那一份；整仓历史峰值 10.3～17 GB，云端机器一共 16 GB。
- **[x] ① 已修复** — 有云端可用时，合并门按 `fushi/` 顶层目录拆开派（沿用 `heavy_analyze_split.dart` 的分法），只派给本机以外的节点；每份历史峰值不超过 12.4 GB。每一份都干净才算过，否则不带云端整仓重跑，以重跑为准。
- **[x] ② 已加自动化测试** — `fushi/test/tools/local_gate_test.dart`「in parts: green only when every part is clean where it ran」；`sched_cloud_test.dart` 守住整仓那次从不说可以上云
- **备注**：开发会话直接敲 `dist_test --analyze` 整仓时，调度器仍可能派给云端撞一次，由调度器那边拦。
