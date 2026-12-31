## BUG-6992 · session-pool-never-asks-first-machine
- **报告**：2026-12-31（用户：「为什么云端机器没自动启动，根本性修复」）
- **真实性**：✅ 真 bug。云端会话切到独立调度后，17 分钟里 16 台云机一台没叫，十几个可外派的作业全压在会话机器唯一的正式槽上，多数排满 600 秒放弃。根因：带 `desk` 的池在 `fushi/tool/sched/sched_remote_cloud.dart` 的 `_cloudMode` 被写死 `sparing: true`，`tool/cloud_session/session.mjs` 的 `pool()` 也写死，于是 `schedWorthAsking`（`fushi/tool/sched/sched_policy.dart`）连第一台都要求省下的时间超过到位时间；全新会话没有到位实测，按约 21 分钟估。带 10 分钟等待上限的作业先放弃，积压攒不起来，永远不够叫。
- **[x] ① 已修复** — `sparing` 按配置取，会话配置写 `false`：有可外派的活就叫第一台，和 CI 的池一样；第二台起仍按值不值得估。上限、闲置 20 分钟退出、不给 CI 记结果都不变。
- **[x] ② 自动化测试** — `fushi/test/tools/sched_cloud_test.dart`（会话池读到的 `sparing` 为 false、`countForCi` 仍强制 false）、`fushi/test/tools/sched_policy_test.dart` 已有用例（不省的池为一点活也叫第一台，省的不叫）、`tool/claude_hooks/cloud_session.test.mjs`（会话写出的配置）。
- **备注**：代价是每个有活的云端会话至少用一台云机。
