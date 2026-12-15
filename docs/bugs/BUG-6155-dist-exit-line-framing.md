## BUG-6155 · worker 末行无换行时退出报告粘连，丢失内存超限记录
- **报告**：2026-12-14（排查远端分析的内存占用时发现）
- **真实性**：✅ 真 bug。12 月 10 日至 11 日，Mac 上三份整包分析记录都停在没有换行的 Analyzing fushi...，同一行跟着退出码 0 和 over-cap=13056/13368。fushi/tool/dist_test/worker_proc.sh:890 的 wp_exit 只在报告结尾换行，fushi/tool/sched/sched_worker_config.dart:159 的 DistExitLine.status 严格按行首判定，因此调度器记成缺失退出行，无法用超限结果排除该节点。
- **[x] ① 已修复** — 1849aa904e 让所有 worker 在输出带 nonce 的退出报告前先换行。子进程正常换行时多一个空行，没有有效 nonce 时输出保持原样。分析、测试、构建和准备步骤共用该逻辑。
- **[x] ② 已加自动化测试** — fushi/test/tools/dist_worker_watch_test.dart 用真实脚本输出未终止的进度行，经 DistExitTail 校验普通输出和内存超限字段。fushi/test/tools/dist_shim_test.dart 核对正常换行时的完整输出与旧调用兼容性。
- **备注**：修复只影响新 worker 后续发出的报告。另有一次分析的 stdout 根本没有退出报告，不能据此推断它也曾超限。
