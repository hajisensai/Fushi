## BUG-5818 · storage-usage-ledger-bytes
- **报告**：2026-12-03（第 3 批 D3 受管文件账本 PR 遗留项，设计 `docs/specs/2026-12-01-batch3-single-migration.md` §3.2 末段）
- **真实性**：✅ 真遗留。D3 落了账本（`managed_files.bytes` 由 `ManagedFileKeeper` 对账补、`ManagedFileLedger.usageByArea()` 已能按区域出总量），但存储页仍走自己的整树测量：`fushi/lib/src/storage/storage_usage_service.dart:41` 的 `StorageUsageSnapshotService` 按区域整树走盘求字节，与账本是两套口径（BUG-2096 要合一的正是这两套）。同批设计列给 D3 的 `library_content_audit.dart` / `android_library_db_witness.dart`（`android_library_db_witness.dart:125`、`:176` 仍「从右往左找自有顶层段」反推旧根，应改读 `StoredPath` 的根与 rel）也还没接账本。
- **[ ] ① 未修复** — 根本方案：存储页受管区域（`epub_books` / `audiobooks` / `video_covers` / `video_subtitles` / `game_covers`）的总量与明细改读账本（`usageByArea` + 按属主聚合），`unmeasured > 0` 时显示「测量中」并唤醒一次对账；非受管区域保持整树测量。witness / audit 改读 `StoredPath` 的根与 rel，删掉右找段的倒推。改动跨存储页 UI、快照服务与两份审计，单独一个 PR。
- **[ ] ② 未加自动化测试** — 存储页总量与账本 `usageByArea` 同源的组件测试；witness 读 `fushi-root://` 值不再依赖白名单段的单测。
- **备注**：D3 PR 里孤儿书找回（`orphan_book_recovery.dart`）已改为跳过账本里 `pending_delete` 的目录（`managedKeysAwaitingReclaim`），不在本条范围。
