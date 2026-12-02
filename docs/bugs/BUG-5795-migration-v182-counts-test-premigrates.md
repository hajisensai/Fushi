## BUG-5795 · v182 计数校验用例预迁包内库，onSourceMigrated 的真实 v182→v183 路径未端到端验
- **报告**：2026-12-02（第 3 批 L1 复审 nit：`fushi/test/migration/migration_import_v182_counts_test.dart`）
- **真实性**：✅ 测试缺口（不是产品 bug）。第 3 批各段落齐之前，`segments.dart` 里还有 `PendingSegment`，生产开库上下文（`BackupRestoreService.mergeRestoreBackup` 第 2 步给包内库副本用的 backupBlob 上下文）对真实 v182 库抛 `Batch3IncompleteError`。所以用例先用测试开库上下文把包内库迁到当前 schema 再交给 `mergeRestoreBackup`，第 2 步的迁移实际是空操作。`onSourceMigrated` 的调用时机（迁完、ATTACH 之前）在真实 v182→v183 路径上还没有端到端验过。
- **[ ] ① 未修复** — 收口时做（集成方收口清单）：`packages/fushi_core/lib/src/database/migrations/v183/segments.dart` 的 `PendingSegment` 清空后，删掉用例里「`FushiDatabase.forTestingDirectory` 预迁 + 重新打包」那一步，直接拿 v182 原包走 `mergeRestoreBackup`，让 backupBlob 上下文真跑 v183 段，`onSourceMigrated` 数到的就是生产路径的合并源。
- **[ ] ② 未加自动化测试** — 同上，改的就是这个用例本身。
- **备注**：arch/b3-l1-manga-progress（PR #4801）登记。同 PR 已把 `manga_chapter_states` 加进 `MigrationManifest.countedTables`，用例断言本地卷搬过来的 `fushi:volume` 章状态被合并源计数覆盖、活库少一行即判红。
