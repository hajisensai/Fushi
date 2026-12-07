## BUG-5910 · 引擎测试用整个测试进程的 maxRss / currentRss 断言单次操作的峰值内存，并发伪红、早有高峰时假绿
- **报告**：2026-12-07（合并任务第三轮登记的遗留：`epub_archive_corrupt_test`「parseSyncFromPath streams entries to disk」并发时红）
- **真实性**：✅ 真 bug（测试侧）。`package:test` 在同一个进程里并发跑多个测试文件，`ProcessInfo.maxRss` / `currentRss` 是整个进程的数：
  - `packages/fushi_engine/test/epub/epub_archive_corrupt_test.dart:113-122`（`expectBoundedPeak`，调用点 `:124-133`、`:135-142`）：
    别的文件的分配推高峰值 → 伪红；另一半条件 `peakAfter <= peakBefore` 让进程早有更高峰值时「整本读进内存」的回归也绿 → 假绿。
  - 同类：`packages/fushi_engine/test/srs/apkg/srs_apkg_streaming_open_test.dart:254,262,265` 用进程级 `currentRss` 差值断言。
- **[x] ① 已修复** — 峰值与基线都在全新子进程里量，父进程只断言子进程自己的增量（阈值不变），删掉 `peakAfter <= peakBefore` 逃生口。
  共享 helper `packages/fushi_engine/test/support/peak_rss_subprocess.dart`（`runPeakRssWorker`，显式 `--packages`；`dartExecutable()`
  从 `atomic_text_file_lock_contention_windows_test.dart` 收成单一实现）与 worker 侧 `test/support/peak_rss_worker_kit.dart`
  （`measurePeakRss`）；worker：`test/epub/epub_archive_corrupt_worker.dart`、`test/srs/apkg/srs_apkg_streaming_open_worker.dart`。
  提交见集成分支 integ/merge-1207c。
- **[x] ② 已加自动化测试** — 就是上述两个测试本身（改为子进程量）；`dart test test/epub/epub_archive_corrupt_test.dart
  test/srs/apkg/srs_apkg_streaming_open_test.dart test/utils/atomic_text_file_lock_contention_windows_test.dart` 12 个全过。
- **备注**：没有拿旧实现做「回归能变红」的反证。
