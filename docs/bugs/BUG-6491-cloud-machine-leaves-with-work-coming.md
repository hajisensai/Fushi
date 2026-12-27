## BUG-6491 · 有活要派时云端机器照样因闲置退出
- **报告**：2026-12-25（用户：测试刚派出去 cloud-1 就因闲置退出，活改派到别处）
- **真实性**：✅ 真 bug。云端机器判「闲置」只看自己手上空了多久（修复前 `fushi/tool/cloud_worker.dart:95` 的 `_idle`，`:157` 到点就退），不知道调度器那边有活排着、快照正在推、批次刚派出；「决定退出」到「推送 closed」之间也不再看收件箱。调度器派活前只看它还没 closed，不知道它快走了（修复前 `fushi/tool/sched/sched_remote_cloud.dart:335`、`:343`）。本机 `daemon.log` 2026-12-25 的一次：00:39:54 cloud-1 做完最后一件，00:59:44 提交新活并开始推快照，00:59:50 派出 12 批，00:59:56 全部以 255「nothing to do for a while」退回。
- **[x] ① 已修复** — `sched_daemon.dart` `_expectNodes` 每次探测对「有能给它的活在等或在跑」的云端机器续约；`sched_cloud_box.dart` 收件箱加 `stay` / 发件箱加 `leavesIn`，`CloudBox.leave()` 把「退出」与「收件箱没变」放进同一次原子推送；`sched_remote_cloud.dart` 派活前剩得太少先续约。没有加长 20 分钟的闲置时限。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_cloud_test.dart`（名字带 BUG-6491 的各条：续约、快走时先续再派、退出与新活相撞时留下；最后一条要 Linux）、`sched_daemon_test.dart`「a cloud machine is told of work for it that waits or runs there」。
- **备注**：
  - 云端跑的是 `develop` 上的脚本，合并前没有在真的云端机器上验过。旧机器不写 `leavesIn`，行为和以前一样。
