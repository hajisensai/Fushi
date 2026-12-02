## BUG-5807 · 覆盖导入用本机开库上下文迁移包内库（源设备根表丢失）
- **报告**：2026-12-02（第 3 批 L1 复审第 5 轮顺带发现，代理沿代码路径登记）
- **真实性**：✅ 代码路径确认（行为后果待 D2 段落地后才显现）。合并导入 / 合并预览 / 摘要窥探都先用 `AppDatabaseHostContexts.backupBlob(meta.sourceRoots)` 把包内库迁到当前 schema（`fushi/lib/src/sync/backup_service/restore.part.dart` 的 `_mergeRestore` 第 2 步、`previewMergeRestore`、`_peekContentRowCounts`）；覆盖导入把包内库字节直接写到 `fushi.db`（同文件 `_extractEntriesStreaming(... dbPath)`，「2) Overwrite with the backup DB bytes」）后，第一次开库是 `_reapplyDeviceLocalTablesFromBak` 等处的 `AppDatabaseHostContexts.live`，于是 v182 包的 v183 改写按**本机**根表判路径归属（设计 §4.1 要求包内库用源设备根），且按生产上下文做 `.pre-v183` 快照。
- **[ ] ① 未修复** — 根本方案：覆盖写入包内库后、任何别的开库之前，统一用 `AppDatabaseHostContexts.backupBlob(meta?.sourceRoots ?? StorageRootTable.none)` 开一次完成迁移（与合并路径同一入口，可抽一个 `_migrateBackupBlob(path, meta)` 三处共用），再走后续回灌 / 剥离 / 路径重定位。需与 D2（`d2/paths` 段）对齐 `_rebaseAllPaths` 在迁移后库上的语义，归 D2-app 处理。
- **[ ] ② 未加自动化测试** — 待 D2 段落地：v182 包（源设备根与本机不同）覆盖导入后，路径列按源设备根改写成根相对形态，再由重定位落到本机根。
- **备注**：第 3 批段未齐时生产上下文拒绝升级真实旧库，覆盖导入 v182 包本来就会被 `Batch3IncompleteError` 拦下，当前不会有用户命中。
