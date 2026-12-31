## BUG-6899 · 排队分片：PR 改了调度器时自己的机器闲着不接
- **报告**：2026-12-30（用户：PR #5998 有 8 片在 GitHub 排队，本机、Mac、Linux、云端都闲着，为什么不自动分过去）
- **真实性**：✅ 真 bug。自动协助 09:50 启动过一次就退出了。`fushi/tool/local_gate.dart` 的 `assistReachesCloud` 要求提交的调度器已发布，否则整轮退出，连自己的机器也不用；退出码 1 还被 `sched_auto_gate.dart` 的账本记成有结论，这个头提交不再重试。「没发布就上不了云」的理由也过时了：第 70 代起私有调度器转交作业时带着云端标记（BUG-6499）。
- **[x] ① 已修复** — 第 70 代及以后的提交照常上云，并与自己的机器一起跑；真上不了云的只用自己的机器跑（`LocalGateOptions.withoutCloud`），不再退出。
- **[x] ② 已加自动化测试** — `fushi/test/tools/local_gate_test.dart`「提交自己改了调度器（没发布）：分片照样上云，自己的机器也接」；`sched_priority_test.dart` 核对传给 `dist_test` 的环境。
- **备注**：合进 `develop`、主检出更新后生效（守护进程起的是主检出的 `local_gate.dart`）。
