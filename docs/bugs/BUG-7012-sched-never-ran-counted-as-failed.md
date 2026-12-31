## BUG-7012 · 测试一次都没在云端开跑，却被记成「每台云机都失败过」
- **报告**：2026-12-31（用户：「大部分其实派上去了，但有些一次都没在云端开跑，就被记成每台云机都失败过，又退回本机排队」）
- **真实性**：✅ 真 bug。`fushi/tool/sched/sched_daemon.dart` `_remoteFailed`：一份测试在两台机器上「没有结论」就避开其余所有云机，不分有没有真的开跑；`sched_policy.dart` `_unitBar` 一律写成 `avoided (failed it there)`。信箱里 5 个当天的作业共有 130 份这样被挡下，全部从未开跑过，其中两份几分钟后在云端跑全部通过。
- **[x] ① 已修复** — 没开跑的只避开那一台；真开跑过、在两台上都被中途打断的才避开其余机器；一份快照在 3 台上都准备不起来才停。避开的原因照实写。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_daemon_test.dart`「what never began on two nodes runs on a third…」「a suite cut short on two nodes goes to no other…」
- **备注**：
