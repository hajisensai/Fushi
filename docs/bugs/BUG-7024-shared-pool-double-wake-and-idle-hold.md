## BUG-7024 · 共用云机池：一个号叫两台、空机器被整池占住、占用者认错
- **报告**：2026-12-31（审查 #6180 时发现；该 PR 已随第 107 代合入）
- **真实性**：✅ 真 bug，三处都要几个调度器合用一个池才会发生，新用例在第 107 代的代码上全红
  1. `fushi/tool/sched/sched_remote_cloud.dart` `CloudLink.offer`：两个调度器同时要一个号，按各自写下的时刻排先后。时钟慢或推得慢的后来者排到已经去叫的那台前面，于是两边都叫；读信箱失败时也照叫
  2. `fushi/tool/sched/sched_remote_cloud.dart` `CloudSchedRemote.prefetch`：每次提交都把快照提前传给所有在线机器，传一次就在那台上占一次检出锁，别人约 2 分钟内只能绕开。提交得勤的一方会把空着的机器全占住
  3. `fushi/tool/cloud_worker.dart` `_used`：按最后一次调用是谁的来认占用者。没抢到锁的一方也被当成在用，真正占着的反而绕开自己的机器；放掉锁以后别人还要空等约 2 分钟
- **[x] ① 已修复** — 谁去叫写在全池共用的 `claude/cloud-<k>-wanted`，带条件推送，先到信箱的算数；占用者看检出锁的主人；快照只提前传给自己正占着的机器（代数 108）
  另外，推信箱时关掉 `push.negotiate`：云端会话的 git 开着它，每推一次多等约 2 秒（同机实测 1.9 秒降到 0.1 秒）
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_cloud_test.dart`、`fushi/test/tools/sched_cloud_worker_test.dart` 里标 BUG-7024 的用例（后者只在 Linux 跑）
- **备注**：池满时调度器之间仍不互相让位。第 107 代与第 108 代并存时，107 不看那条共用分支，两边仍可能各叫一台
