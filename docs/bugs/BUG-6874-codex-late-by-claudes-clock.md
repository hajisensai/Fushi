## BUG-6874 · codex-late-by-claudes-clock
- **报告**：2026-12-25（用户：codex 叫来时活已经快干完；codex-9 叫了二十多分钟一直显示「正在来」）
- **真实性**：✅ 真 bug。`fushi/tool/sched/sched_remote_cloud.dart` 的 `kSchedCloudStart`（3.5 分钟）和 `kSchedCloudArrival`（6 分钟）是按 Claude 量的，两家共用。Codex 实测 6～8 分钟才到：17:33:21 叫、17:39:15～17:41:37 到，17:39:10 就判「did not come」并记成掉线。判断要不要叫 Codex 也按 3.5 分钟算，叫早了。codex-9：满 6 分钟后 `arriving` 已是空，不占别的机器的名额，重复打印的只是状态文字「asked for N min ago」每分钟变一次
- **[x] ① 已修复** — 从叫到第一声的时间按每家记最近 9 次（`SchedCloudArrivals`）：中位数用来算值不值得叫，最慢一次的 1.5 倍（6～15 分钟）之后才算没来；没量过取 6 分钟 / 10 分钟。来晚的也记，估短了会自己改过来。状态文字改写成叫的时刻，不再每分钟刷日志
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_cloud_test.dart`「到场时间按每家实测」
- **备注**：叫了没来的仍按原来的规矩退避（同一台 15 分钟、每家 20 分钟）
