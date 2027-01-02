## BUG-7095 · develop 自己的红也会叫醒 PR 会话
- **报告**：2027-01-02（用户：「怎么还在撞号，有问题就根本性修复。根本性优化调度器」）
- **真实性**：✅ 真 bug。根因：`tool/claude_hooks/ci_red_watch.mjs` `verdictOf` 只对合进 develop 的提交减掉原有的红，PR 的红一律算它自己的。PR 检出的是分支头，带着分叉时 develop 上的红测试。实测 `fab75db41` 有 7 个红 job（不算汇总用的 `ci-failure`），其中 5 个只含 develop 上同样在红的测试。
- **[x] ① 已修复** — PR 按「失败的测试」与 develop 分叉点前后的全量结果比对（`newInPull`），全都在 develop 上也红的 job 不算；日志里认不出失败测试的一律照报。定时登记走同一判据。
- **[x] ② 已加自动化测试** — `tool/claude_hooks/ci_red_watch.test.mjs`「a PR is called only for what it broke itself」「a log names its failing tests alike」。
- **备注**：按测试名比而不按 job 名：PR 与 develop 跑的不是同一组 job。
