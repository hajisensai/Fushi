## BUG-6443 · cloud-machine-not-seen-yet-quarantined
- **报告**：2026-12-24（「审查合并PR和拍版」会话看调度器日志发现）
- **真实性**：✅ 真 bug。21:56:33 换上新调度器，21:56:37 起派给 cloud-3/5/6/8 的 4 批都以 `no cloud machine has been here yet` 立即失败，cloud-3/5/6 被隔离 10～20 分钟，cloud-8 几秒后却能正常领活。根因两层：
  1. 节点健康是本机各调度器共用的记录，新调度器一启动就读到 healthy，但它自己还没读过信箱；`fushi/tool/sched/sched_remote_cloud.dart` `CloudSchedRemote.ready` 把「还没读过」当成「机器不在」。
  2. 「这会儿没有机器」按 `unreachable` 记成机器故障（`sched_daemon.dart` `_remoteFailed`），算进隔离，也算那批测试在这个节点上失败过；可云端机器闲 20 分钟自己收工是正常的。
- **[x] ① 已修复** — `ready` 还没见过这台机器时先读一次信箱；仍然没有机器就报新的一类 `gone`：节点标为不健康直到下次探测，不隔离，也不记到测试头上。
- **[x] ② 已加自动化测试** — `sched_cloud_test.dart`「刚启动、还没读过信箱」「机器收工了」，`sched_daemon_test.dart`「没有机器不算机器坏了」。
- **备注**：同批把信箱 git 命令的报错从「最后一行」改成 git 标了 error / fatal / remote 的行：BUG-6439 当天 118 次断线都只留下 `the remote end hung up unexpectedly`，查不到原因。
