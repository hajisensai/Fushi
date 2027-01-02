## BUG-7094 · 复验红测试时等一台已暂停的机器，白等 10 分钟
- **报告**：2027-01-02（用户：「怎么还在撞号，有问题就根本性修复。根本性优化调度器」）
- **真实性**：✅ 真 bug。根因：守护进程对所有排不上的单元用同一个 10 分钟时限（`fushi/tool/sched/sched_daemon.dart` `_checkPlaceable` 的 `stalledFor`），分不清「必须跑的套件」和「结论已经有了、只是换台机器再看一眼的复验」。唯一的另一台 Mac 被机主暂停时，红的结论要多等 10 分钟才出来。
- **[x] ① 已修复** — 复验单元带上 `SchedUnit.confirms`；没有任何能跑它的机器只是在忙时立即交回（`SchedOutlet.queues`），报告照样红并写明没有复验。有机器在忙就照常排队。
- **[x] ② 已加自动化测试** — `sched_daemon_test.dart`「a re-run that only confirms a red…」、`sched_policy_test.dart`、`sched_dist_job_test.dart`。
- **备注**：旧守护进程不认识这个标记，行为同以前。
