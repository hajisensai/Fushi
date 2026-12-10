## BUG-6030 · dist 批次里某个 flutter test 进程中途退出（255、无 done），没开跑的 suite 被门记成 never started 新红
- **报告**：2026-12-10（集成 PR #5079 的 local_gate：883e785580 的 local batch 6 和 d3f4eb952d 的 local batch 8 都以 `flutter test exited with 255 ... no "done" event` 结束，分别有 111 个 suite 没开跑，被记成 `<no events> [local]` 新红）
- **真实性**：✅ 真问题（结果判定机制），与 BUG-6029 同类：那边是整批 0 事件，这边是批次中途某个进程死掉。
  - 本机 worker 把一批分成几次 `flutter test` 跑（`dist_results.dart` `splitEventRuns`）。最后一次进程在 4 个 suite 还在 loading 时以 255 退出，stderr 为空，之后的 suite 一个都没开跑。两次挂的 suite 都不同，所以不是某个 suite 的代码问题。
  - `fushi/tool/sched/sched_dist_job.dart` 只对 infra 批次做一次 retry。这种批次被当成判决，没开跑的 suite 由 `DistBatchResult.missingSuites` 记红。`fushi/tool/test_flow/local_gate_baseline.dart:216` 把它们记成 `kGateNoEvents`（新红）；数量超过 `kDistMaxReruns` 时也不做分类重跑。
  - 历史 gate 记录（`%TEMP%/fushi-local-gate/*/tests.log`）里本机还有 4 次同样的 255 中止，与 PR 内容无关。
- **[ ] ① 未修复** — 根本方案：中途中止的那次运行里，没跑完的 suite（`missingSuites` 加上开始 loading 但测试没跑完的）不算判决，按 `_Purpose.retry` 换节点重跑一次；本批其余 suite 只按它们自己的事件判。为此要能把一批的事件按进程拆开判（中止的那次运行不进 summary 的 done 判定），`sched_dist_job.dart`、`dist_results.dart`、`local_gate_baseline.dart` 三处都要动。
- **[ ] ② 未加自动化测试** — 修复时补上：批次中止加未开跑 suite → 改派重跑，不记红；已跑完的 suite 照常判。
- **备注**：本轮集成在 d3f4eb952d 上遇到后，按「同 head 重跑」处理。
