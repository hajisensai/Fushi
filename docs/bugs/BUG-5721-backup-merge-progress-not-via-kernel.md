## BUG-5721 · 备份合并的进度类与学习事实段仍是与同步内核并行的一份 SQL
- **报告**：2026-12-01（架构重构 B7 复审，PR #4747）
- **真实性**：✅ 真缺口（结构性：同一语义两份实现，不是运行时错误）。审计 `docs/reviews/2026-11-28-architecture-audit/interconnect-client.md` 的 backup-merge-reimplements-sync「修正后的方案」要求 `_mergeReaderPositions` 随 B7 迁进内核后删除，没做：
  - ~~阅读位置：`_mergeReaderPositions` 手写 LWW SQL~~ **已收口（2026-12-02 核对）**：develop 合入 arch/reader-progress-store（BUG-5655）后，备份合并把 src 的每行阅读位置交给进度仓 `ReaderProgressStore.commitAll`（`SourceNewer`；只补缺模式 `AbsentLocally`），与在线同步（`interconnect_book_progress_sync.dart` 经 `ReaderProgressStore.commit`）同一个裁决、同一个落地、同一份毒戳纪律，引擎里不再有阅读位置的 SQL（`fushi/lib/src/sync/backup_merge/backup_merge_engine.dart` 的 `_mergeReaderPositions` / `_countReaderPositionChanges` 经门面 `BackupMergeTarget.commitReaderPositions` / `countReaderPositionLandings`）。`bookProgress` 种类剩下的自有一步是书签只增并集（书签在线上走聚合快照），归到下面「学习事实段 / 聚合家族」一并迁；
  - 视频 / 有声书播放位置、章级漫画进度：备份只随内容行只增并集（`_insertMissingVideoBooks`、`_mergeAudiobookPositionPrefs`），已有条目的位置不做 LWW；
  - 学习事实段与碑：`_mergeStudySegments` 是 `AggregateMergeService.mergeStudySegments` / `mergeStudyTombstones` 的 SQL 平行实现（判据已对齐，B7 第一块）。
  - 书签：`_mergeBookmarks` 只增并集，在线同步是聚合快照（`aggregate_sync_service.dart`）。
  覆盖表 `backupMergeCoverageOf` 里这五个种类现标 `BackupMergeOwnStep(kernelPending: 'BUG-5721')`（`bookProgress` 只剩书签那一半）。
- **[ ] ① 未修复（阅读位置一项已收口，见上）** — 根本解：`RegisterSyncKernel` 加「无基线、只并集」的导入模式（备份库视图物化成寄存器条目，走同一个判定与落地）；播放位置 / 章级进度同法；学习事实段把备份库视图物化成 `AggregateSnapshot` 的两个家族，经 `AggregateMergeService` 并、经同一个落库原语落地后删 `_mergeStudySegments`。每迁一种把覆盖表改成 `BackupMergeViaKernel`。
- **[x] ② 已加自动化测试（守卫）** — `fushi/test/sync/backup_merge_kernel_test.dart`「有寄存器 / 聚合内核的种类走内核，或带着已登记的跟踪 BUG」：这些种类不能无条件标自有 SQL，`kernelPending` 必须指向 `docs/bugs/` 里存在的 BUG。登记表补上「数据形态」一列（BUG-5697）后，种类清单改从 `kSyncKinds` 派生。
- **备注**：与 BUG-5697（登记表缺寄存器形态一列）同一处收口。
