## BUG-6451 · 叫云端机器按固定档位，第几台要多少活写死，与它值不值得来无关
- **报告**：2026-12-24（用户：合并门的测试要跑几个小时，要根本修）
- **真实性**：✅ 真 bug。`fushi/tool/sched/sched_remote_cloud.dart` `wanted` 要求等着的活超过 (N-1)×8 分钟才叫第 N 台，不看已有几台在干、机器多快、准备要多久；配 16 台时第 9 台起要 64 分钟以上的活。
- **[x] ① 已修复** — 由 `sched_policy.dart` `schedWorthAsking` 决定：连它在内把等着的活做完要 T，它从叫到能干活要 S（到位约 3.5 分钟加实测准备时间），T − S > S 才叫，也就是它干活的时间比它的冷启动长；头一台仍是有活就叫。每叫一台都算进下一台的判断，已在路上的按还差多久算，迟到或被拒的不算。
- **[x] ② 已加自动化测试** — `sched_policy_test.dart`「asking for one more cloud machine」；`sched_daemon_test.dart`「cloud machines are asked for one by one」；`sched_cloud_test.dart`「叫的那一刻起就算在路上」
- **备注**：叫过没来的重试次数与间隔没有变。
