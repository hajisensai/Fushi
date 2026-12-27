## BUG-6450 · 冷机器的准备时间固定按 20 秒估，实际要几分钟
- **报告**：2026-12-24（用户：合并门的测试要跑几个小时，要根本修）
- **真实性**：✅ 真 bug。`fushi/tool/sched/sched_policy.dart` `kSchedColdPrepareMs` 对所有节点都是 20 秒，而 2026-12-24 云端首批 594～793 秒、wight-mac 698 秒。估得太短，快收尾时仍把活放到没准备好的机器上，整轮等它；准备的几分钟还被算进该机器的速度，准备期间看起来慢了好几倍。
- **[x] ① 已修复** — 调度器记下每次准备的实际用时（`tasks.jsonl` 的 `prepareMs`；此前什么都没有的机器另记 `fresh`），最近 9 次取中位数，云端机器合用，重启后读回；所有估时只经 `schedPrepareMs` 一处。没准备好的槽，如果正在跑这个作业的机器会在它准备好之前把剩下的全做完，就不放过去；没有机器在跑这个作业、或有别人跑不了的文件时照放。准备时间不再计入速度，没跑过活的云端机器按其他云端机器的速度估。
- **[x] ② 已加自动化测试** — `sched_policy_test.dart`「getting ready as measured」；`sched_daemon_test.dart`「getting ready is measured, from nothing and from another commit apart」
- **备注**：升级后第一次准备之前没有记录，仍按 20 秒估。
