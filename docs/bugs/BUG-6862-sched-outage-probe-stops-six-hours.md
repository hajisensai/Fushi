## BUG-6862 · Claude 云端恢复后最长 6 小时没人探，期间一直花 Codex 额度
- **报告**：2026-12-25，独立复核 #5810 时提出，读代码核实，未在线上发生。
- **真实性 / 根因**：真 bug。
  - 掉线期间 `sched_daemon.dart` `_wantNodes` 每轮只探第一台没在线的，不看它此刻能不能叫；次数按单台记（`sched_remote_cloud.dart`），cloud-1 连着三次没来（429 也算）歇 6 小时，整家就没人探。Codex 上限是一次，一次没来整家歇 6 小时。
  - 只能去云端的活 10 分钟没处可去就退回，Claude 6 分钟才判掉线，留给 Codex 的只剩约 4 分钟。
  - 量到的速度只在有够格的批次时更新；被量慢的机器只分得到不够格的小批，一直慢下去。
- **[x] ① 已修复** — 探测节奏按家算（`sched_cloud_standing.dart` `schedCloudProbeDue`）：会自己好的每 20 分钟一次，要主人改的才歇 6 小时、改了配置或令牌马上再试；从叫得动的里挑最久没试过的；没有活在等不探；一恢复，掉线期间的失败全部作废，其余机器同一轮叫齐（`SchedCloudStanding.counts`）。有机器正在来时不计「没处可去」的时间（`_checkPlaceable`）。速度没有新批次印证时每 30 分钟向同类退回一半（`DistSpeed.factorAt`）。
- **[x] ② 已加自动化测试**：`sched_cloud_test`、`sched_daemon_test`（额度 1 小时后恢复、没有活不探、只能去云端的活不提前退回）、`dist_plan_test`、`sched_policy_test`。
