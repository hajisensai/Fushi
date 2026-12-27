## BUG-6500 · 两家云端都配置时，本机一直等一台没叫过的 Codex 机器
- **报告**：2026-12-25（PR #5810 合并审查）
- **真实性**：✅ 真 bug。「值得等」与「会去叫」是两个判断：`fushi/tool/sched/sched_remote_cloud.dart` `CloudSchedRemote.coming` 把每家的 1 号机没叫过也算「快来了」，而 `sched_policy.dart` `schedWorthAsking` 只对所有云端里的第一台无条件叫。cloud-1 叫不来、活又不够长到值得叫 codex-1 时，codex-1 从没被叫，却一直让本机把活留给它，任务没人接。
- **[x] ① 已修复** — 只有真的叫了的机器才算「快来了」（正在叫，或叫过且没过到达时限），叫不叫只由 `schedWorthAsking` 决定。为了不让本机抢在叫人之前开跑，调度器在每次有活新进来（提交、追加、掉线退回）的那一轮里先叫、再派活。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_cloud_test.dart`「两家都配置、Claude 那台叫不来」与「正在来只算刚叫过的头几分钟」；`sched_daemon_test.dart`「a cloud machine is asked for before the work is placed」三条。
- **备注**：没有真的叫云端机器。
