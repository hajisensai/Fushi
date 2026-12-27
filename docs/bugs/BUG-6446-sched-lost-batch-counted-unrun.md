## BUG-6446 · 被节点退回、后来跑绿的批次仍被合并门当成没跑，整批白重跑
- **报告**：2026-12-24（用户：合并门的测试要跑几个小时，要根本修）
- **真实性**：✅ 真 bug。`fushi/tool/sched/sched_dist_job.dart` `_remoteLost` 把退回的一批记成 `purpose=first`、`outcome=infra`；同样的单元随后由调度器改派，跑绿的那批仍记 `first`，而 `local_gate_baseline.dart` `readGateDistRun` 只认 `retry` / `recovered` 来抵欠账。#5656 那轮的 8-of-9 因此白重跑 83 个文件。
- **[x] ① 已修复** — 记账处按「一次投放」（不是按文件名）记住欠了几次；同一投放后来跑绿，就在流水里补一行 `settled` 说明已补上。红的、没回来的、只跑到一半的一律不补；一个文件在两个平台各跑一次时互不相抵。首跑与重试混在一批里时记 `first`，不再让重试的名义替首跑抵账。
- **[x] ② 已加自动化测试** — `sched_dist_job_test.dart`「a batch the scheduler took back」三条；`local_gate_baseline_test.dart`「补上了的记号只抵有结果的文件」
- **备注**：「什么算绿」没有变：结果仍只从真正跑过的那一行读。
