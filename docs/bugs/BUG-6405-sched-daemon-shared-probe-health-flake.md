## BUG-6405 · sched-daemon-shared-probe-health-flake
- **报告**：2026-12-24（本机 Windows 整批跑 15 个测试文件时红一次）
- **真实性**：未定。`fushi/test/tools/sched_daemon_test.dart:2855`「a remote node is probed by one scheduler of the machine, the others read its result」：私有守护进程已读到节点健康，共享守护进程的 `debugWorld().nodes.last.healthy` 却是 false。随后单独跑 3 次、六路并行共 30 次都绿，没复现。已排除：不是写盘与更新内存之间的时间窗，`_RemoteNode.update` 在同一个同步步骤里做完两件事。待查：`SchedRemoteNodeStore` 的记录读取偶尔失败时，`sync()` 是否会把状态退回「未探测」。
- **[ ] ① 未修复** — 根因未明，不放宽断言、不加重试。
- **[ ] ② 未加自动化测试** — 待根因明确。
- **备注**：BUG-6402 的改动没碰这段逻辑。
- **复核**（2026-12-27，`3a5b24fa2cc`）：Windows 单独运行 `sched_daemon_test.dart:2832–2855` 的共享探测用例，1 项通过，未重现原先整批运行时的失败。`tool/sched/sched_remote_nodes.dart:468–476` 分别读节点与健康记录，返回的序号取自节点记录。`tool/sched/sched_daemon.dart:693–698` 按该序号判断是否替换内存状态。尚无失败现场能证明两份记录读取不一致，保留待查。
