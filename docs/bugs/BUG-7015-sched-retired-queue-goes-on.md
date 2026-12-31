## BUG-7015 · 调度器换代后，旧的那个带着自己的队列继续排，和新的抢云机
- **报告**：2026-12-31（换代半小时后，退役的调度器还占着一台云机跑 17 份测试，新的那边 5 个作业在等）
- **真实性**：✅ 真 bug。`fushi/tool/sched/sched_daemon.dart` `_retire` 只是不再收新活，收下的作业全部留到跑完，没开跑的也留着；新旧两条队列互相看不到先后。客户端 `sched_entry.dart` `runJob` 只重投一次，所以也不能简单地把连接断掉：连着两次换代就退 71。
- **[x] ① 已修复** — 请求带上「从什么时候开始要的」（`sinceMs`）。退役时把一份都没开跑的退回给会带这个字段的客户端，它改投新调度器，次数不限，排队时间照旧。已经开跑的、旧客户端的照旧由旧调度器跑完。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_daemon_test.dart`「what nothing of has begun goes on to the next scheduler, however often…」「a scheduler of before that…」
- **备注**：
