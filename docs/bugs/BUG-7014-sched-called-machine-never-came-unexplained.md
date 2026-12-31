## BUG-7014 · 叫云机被受理了却一台都没来，日志里查不到原因
- **报告**：2026-12-31（调度器日志：11:58～12:07 叫了 12 台，全部 `trigger accepted`，40 分钟后一台都没到）
- **真实性**：✅ 真 bug（查不到原因这一半）。`fushi/tool/sched/sched_claude_accounts.dart` `_post` 收到 2xx 就丢掉应答正文，正文里的 `claude_code_session_url` 正是那次运行的页面，没开起来的原因只写在账号那边。官方文档写明，同时运行的任务到了上限时，那次运行会显示「This didn't run」。这 12 台是不是撞了这个上限，没有证据，要主人看任务的历史记录。云端那一端已排除：同一份代码在本地临时信箱上 8 秒就报到。
- **[x] ① 已修复** — 应答里的会话链接写进日志和 `asked-N.json`，机器没来时状态里带着它，换一代调度器也还在。没来过的占着「在路上」最多到平时到位时间的两倍（`SchedCloudArrivals.late`）；有 2 台没来、或 2 台过了平时该到的时间，就不再一次叫满：没来那时在场几台就按几台叫，再多的一台一台试，来一台上限加一（`SchedCloudStanding.letIn`、`_roomToAsk`）。体检加 `cloud-no-show`，带会话号。状态不再拿上一台的结束语充数，如实写「叫了，还没到」或「没到，打开该会话看」。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_claude_accounts_test.dart`「one that is asked for says which session was to be it」、`sched_daemon_test.dart`「machines that do not come…」、`sched_health_test.dart`「叫了好几台都没来…」、`services/leaderboard/test/sched_health.test.js`「没来的会话号」
- **备注**：同日 12:59 叫的一台查到了原因：云端会话起来 29 秒后，启动命令被 Claude Code 自动模式拦下，会话正常结束，运行状态却是成功。同一条命令同日也放行过。放不放行由用户定，这里不绕。
