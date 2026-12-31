## BUG-7018 · 每个调度器各有一套云机，互相用不上
- **报告**：2026-12-31（用户：「修一下，多个云端本地都应该用同一个池子」）
- **真实性**：✅ 真 bug。信箱分支名带调度器的位置（`fushi/tool/sched/sched_cloud_box.dart` `cloudBranch`），机器报到时只认叫它的那一个（`fushi/tool/cloud_worker.dart` `_claim` 定下 `desk`，之后只读那一个收件箱），所以每个会话各占一套 1～16 号；开发机与会话又被 `sched_remote_cloud.dart` `SchedCloudConfig.fromJson` 强制用两个信箱。空着的机器别人用不上，还各自去叫，抢同一个账号的并发数
- **[x] ① 已修复** — 机位与结果分支改为全池一份，每个调度器只写自己的收件箱，机器读全部收件箱；在用的写明是谁，别人绕开；同一个号只由先要的去叫；放开同一信箱（代数 107）
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_cloud_test.dart`「几台调度器合用一个池」、`fushi/test/tools/sched_cloud_worker_test.dart`「几台调度器共用一个信箱」（后者只在 Linux 跑）
- **备注**：第 106 代及更早的会话检出仍按旧办法各用各的机器，位置名保留 7 天，之后可删兼容（`CloudPlace.desk`）。池满时调度器之间不互相让位
