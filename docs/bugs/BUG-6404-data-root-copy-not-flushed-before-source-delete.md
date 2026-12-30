## BUG-6404 · 跨盘搬数据目录：复制出的文件内容没有强制落盘就删源，紧接着断电可能丢数据
- **报告**：2026-12-24（审查 #5582 时发现的既有问题，尚无用户报告）
- **真实性**：✅ 读代码确认，未在真机断电复现。`fushi/lib/src/storage/data_root_migrator.dart:1714` 用 `File.copy` 复制，之后没有对目标文件刷盘；提交新位置后删掉源。删源后、系统回写前断电，目标文件可能不完整而源已不在。
- **[x] ① 已修复** — 落盘原语收在 `packages/fushi_core/lib/src/utils/flush_file.dart`：单个文件 `copyFileToDisk`，成批 `FileFlushBatch`（64 个或 256 MB 一批，同时刷），目录项 `syncDirectoriesToDisk`。迁移器在提交新位置之前刷空本次复制的每个文件，刷不成按复制失败回滚、不删源；回滚复制回旧根的文件也先落盘再删副本。同类「复制后删 / 覆盖唯一原件」一并改：`directory_move.dart`（下载目录与媒体目录搬家）、`android_stray_library_merge.dart`、`legacy_support_dir_migration.dart`、`app_paths.dart`、`import_inbox.dart`、`feedback_store.dart`、`error_log_service.dart`、`audio_recorder_enhancement.dart`、还原前的主库备份（`restore.part.dart`）、备份导出（`backup.part.dart`）、`picked_video_copies.dart`、`manga_importer.dart`、`video_local_files.dart`。只读文件（`File.copy` 会带过去）也能刷。
- **[x] ② 已加自动化测试** — `data_root_migrator_rollback_fault_test.dart`（第 k 次落盘失败不丢数据；提交前每个复制出的文件都刷过）、`download_root_test.dart`、`android_library_db_witness_test.dart`、`packages/fushi_core/test/flush_file_test.dart`；守卫 `copy_flush_before_delete_guard_test.dart` 不许再出现「裸 copy 后删原件」。
- **反馈**：pLp0yZlT3Q
- **备注**：只影响跨盘复制；同盘改名不涉及文件内容。
- **复核**（2026-12-27，`3a5b24fa2cc`）：`data_root_migrator.dart:1714–1732` 复制后核对长度并记录目标文件信息，未强制写回文件内容。新位置在第 660 行提交，第 738 行进入旧位置清理。第 2703 行刷盘的是迁移日志，不能保证目标文件内容已落盘。未模拟断电。
