## BUG-6030 · dist 批次里某个 flutter test 进程中途退出（255、无 done），没开跑的 suite 被门记成 never started 新红
- **报告**：2026-12-10（集成 PR #5079 的 local_gate：883e785580 的 local batch 6 和 d3f4eb952d 的 local batch 8 都以 `flutter test exited with 255 ... no "done" event` 结束，分别有 111 个 suite 没开跑，被记成 `<no events> [local]` 新红）
- **真实性**：✅ 真问题（结果判定机制），与 BUG-6029 同类：那边是整批 0 事件，这边是批次中途某个进程死掉。
  - 本机 worker 把一批分成几次 `flutter test` 跑（`dist_results.dart` `splitEventRuns`）。最后一次进程在 4 个 suite 还在 loading 时以 255 退出，stderr 为空，之后的 suite 一个都没开跑。两次挂的 suite 都不同，所以不是某个 suite 的代码问题。
  - `fushi/tool/sched/sched_dist_job.dart` 只对 infra 批次做一次 retry。这种批次被当成判决，没开跑的 suite 由 `DistBatchResult.missingSuites` 记红。`fushi/tool/test_flow/local_gate_baseline.dart:216` 把它们记成 `kGateNoEvents`（新红）；数量超过 `kDistMaxReruns` 时也不做分类重跑。
  - 历史 gate 记录（`%TEMP%/fushi-local-gate/*/tests.log`）里本机还有 4 次同样的 255 中止，与 PR 内容无关。
- **[x] ① 已修复（机制）** — `fushi/tool/test_flow/dist_results.dart` 新增 `DistBatchResult.runAborted`：非 0 退出、没有 `done`（或零事件）且没有测试报错 → `infraError`。`sched_dist_job.dart` 已有的 infra 路径（首跑 → `_Purpose.retry` 换节点整批重跑一次，避开原节点）接住它：没开跑的 suite 不再由 `missingSuites` 记红；重跑也中止 / 无处可去 → 日志记 infra，local_gate 归入「没有公平运行」，仍判不绿。比原设想（拆开中止那次运行、只重跑没跑完的 suite）简单：整批重跑多花一点时间，但判定只有一处。代数 42。
- **[x] ② 已加自动化测试** — `fushi/test/tools/dist_results_test.dart`「a runner that died before its done ...」（中止 / 零事件 → infra、不记红；有报错的仍是判决；跑到 done 的仍是判决）；`fushi/test/tools/sched_dist_job_test.dart`「a local batch whose runner died before its done is retried elsewhere ...」（`FakeLocal(abortAfter: 2)`：整批改派、journal infra→ok、判 PASSED）。
- **备注**：本轮集成在 d3f4eb952d 上遇到后，按「同 head 重跑」处理。
