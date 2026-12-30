## BUG-6929 · 调度器退出后，它派出的「试跑批」还占着云机两小时，健康的机器没人用
- **报告**：2026-12-30（换调度器后 cloud-1、cloud-5 探活正常、槽空着，却一直显示 `its trial batch is out`，队列 90 分钟只有一台机器在接活）
- **真实性**：✅ 真 bug（根因 `fushi/tool/sched/sched_remote_nodes.dart` `claimTrial` / `quarantineAt`：名额只记到期时间，不记谁还活着）
- **[x] ① 已修复** — 名额里写明派它的调度器的存活锁文件；锁没人拿就立刻放掉
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_remote_nodes_test.dart`、`fushi/test/tools/sched_daemon_test.dart`
- **备注**：

### 根因

被隔离的机器休息期满后，只放一个单元的「试跑批」过去，结果回来之前不再派第二批。名额写在本机共用的机器记录里，只有派它的调度器会交还。那个调度器被停掉或崩溃，就没有人交还，要等 `kSchedQuarantineTrialFor`（2 小时）到期。

### 修复

名额 `trialBy` 末尾带上调度器的 `grant-<标签>.alive` 文件名，这个文件它从启动到退出一直锁着，本机授权已经靠它判断发放者还在不在。每个调度器同步机器记录时，看到名额在外而锁没人拿，就放掉名额，下一批仍按试跑批走，隔离级别不清零。旧调度器写的名额没有文件名，仍按两小时到期处理。
