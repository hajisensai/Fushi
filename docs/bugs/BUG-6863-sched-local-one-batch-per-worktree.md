## BUG-6863 · 同一份代码在本机一次只能跑一批测试，合并门收尾时本机的槽空着排队
- **报告**：2026-12-25（合并门最后几十组只能在 Windows 本机跑的测试一批接一批排队，再多云端也帮不上）。近一天 117 个 200 个文件以上的作业，同一作业在本机的并发峰值全是 1。
- **真实性**：✅ 真问题。`flutter test` 往所在目录写 `build/`、`.dart_tool/hooks_runner`，所以 `fushi/tool/sched/sched_dist_job.dart` `schedJobWritesWorktree` 让每个本机批次独占工作树，`sched_policy.dart` 与 `heavy_job.dart` 的工作树锁据此一次只放一批。合并门的 9 组共用一个目录，本机 3 个槽只用得上 1 个。
- **[x] ① 已修复** — 工作树被占着时，测试批次改在本机自己的独立检出里跑（`sched_local_checkouts.dart`，用与别的机器同一个 `worker_prepare.sh` 准备）。只接别的机器接不了的测试；准备检出比排队还慢时不开（`sched_policy.dart` `doneBefore`）。必须在原目录跑的照旧互斥：集成测试、带本机变量的、`--update-goldens`、没有快照的。
- **[x] ② 已加自动化测试** — `sched_local_checkouts_test.dart`（选用、准备、清理界定、链接）、`sched_policy_test.dart`「a job with checkouts of its own」、`sched_dist_job_test.dart`「a local batch that finds the worktree taken」、`sched_daemon_test.dart` 一条、`heavy_worktree_writes_guard_test.dart`、`tool/vendored_binaries_test.py`。
- **备注**：实测与上限见 [heavy-lease.md](../agent/heavy-lease.md)「本机独立检出」。
