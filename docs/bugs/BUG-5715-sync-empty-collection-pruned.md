## BUG-5715 · 合集同步内核表达不了空合集：新建未放内容的合集不会同步到对端
- **报告**：2026-12-01（架构重构 B7 迁移备份合并时发现）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/sync/collection_sync_engine.dart:583` `_prune` 把「活、无成员、无成员墓碑」的条目当成不携带知识的空壳从清单剪掉；`applyCollectionLocalChanges`（同文件 `:1220`）又把无成员的活目标态当成「移空自删」解散本机行。两处合起来，用户新建、还没放东西的合集在线同步不到对端；清单格式里没有「空但存在」这一态。
- **[ ] ① 未修复** — 根本解：清单条目区分「移空的壳」与「用户建的空合集」（例如带合集创建戳的活条目不剪、不解散），在线同步与备份合并同一个判据；备份合并现在由 `BackupMergeEngine._applyCollections` 自带的 `_CollectionCarry.empty` 补建空合集，内核能表达后删掉这段自带逻辑。改清单 wire 语义，需拍板。
- **[ ] ② 未加自动化测试** — 待修时在 `packages/fushi_engine/test/sync/` 加「空合集往返一轮仍在」用例。
- **备注**：备份合并路径不受影响（`fushi/test/sync/backup_merge_kernel_test.dart` 的 Empty 合集用例）。
