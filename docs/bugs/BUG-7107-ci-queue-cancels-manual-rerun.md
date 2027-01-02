## BUG-7107 · 有人手动重跑 develop 旧提交的检查，被队列清理当成「被新提交取代」撤掉
- **报告**：2027-01-02（PR #6383 审查意见）
- **真实性**：✅ 真 bug（按代码推断，没有在线上等到实例）。`tool/ci_queue.mjs` `staleRuns` 对 develop 的非发版 push run 只按创建时间比新旧：更新提交的那条在跑时，比它旧的一律撤。GitHub 的「重跑」沿用原 run（`created_at` 与 `head_sha` 不变，`run_attempt` 加一），所以刚点的重跑立刻就符合条件。重跑是有人点名要那个提交的结果，不是排在队里等着被顶掉的。发版 workflow 不经这条路（`isReleaseWorkflow`），不受影响。
- **[x] ① 已修复** — `staleRuns` 里「被后面的提交取代」只适用于第一次运行，`run_attempt` 大于 1 的不撤；`docs/agent/ci.md` 同步写明。发版让路（`staleReleases`）没有改。
- **[x] ② 已加自动化测试** — `tool/ci_queue.test.mjs`「有人重跑的旧提交不算被取代，同时排着的第一次运行照撤」。
- **备注**：PR 关了 / 推了新提交的重跑照旧撤。
