## BUG-6060 · 换库交接遗留：recoverPendingRestore 在启动期不在换库锁内，崩溃窗口只被回滚日志挡住
- **报告**：2026-12-12（post-merge 汇总，集成 PR #5136 合并后登记）
- **真实性**：✅ 真遗留（design-db-swap-handover / #5132 合并后登记）。fushi/lib/src/models/app_model.dart:4149 启动期调 BackupRestoreService.recoverPendingRestore（restore.part.dart:2777，覆盖导入崩溃补完），发生在主库会话打开之后，没放进 runDatabaseSwap 的换库锁；主进程崩在换库中途、辅助进程（:popup 等）随后开库的窗口里，目前只有 #5126 的回滚日志这一种会被拒开。根本做法：把 recoverPendingRestore 与「换库中途崩溃」的标记统一进换库锁 / 共享锁判据：任何进程开库前先看换库日志（覆盖导入与回滚同一种日志），有则拒绝或先收尾，补完本身持换库锁执行。测试：database_swap 子进程夹具（packages/fushi_core/test/support/database_swap_child.dart）加崩在中途后辅助进程开库被拒的用例。
- **[x] ① 已修复** — 主进程在正式开库前按顺序补完回滚、覆盖导入。覆盖导入与暂存清理统一持换库排他锁，只有无标记也无暂存时跳过。所有进程取得开库共享锁后、创建连接前查回滚与覆盖标记，消除检查与拿锁之间的崩溃窗口。回灌或撤标记失败保留恢复现场，禁止业务连接读写半成品。沿用原标记名，新旧现场都可恢复。
- **[x] ② 已加自动化测试** — `packages/fushi_core/test/database_swap_test.dart` 由真实子进程持换库锁写下覆盖标记后直接退出，验证主、辅进程都被拒且不建空库，恢复方能回灌并重新放行。另有 `fushi/test/sync/video_download_backup_restore_test.dart` 的受损快照修复后重试、`fushi/test/build/database_swap_single_entry_guard_test.dart` 的启动顺序与锁边界守卫。
- **备注**：PR #5132 与拍板台 design-db-swap-handover 的遗留。合并导入的事务本身原子提交，其标记只用于暂存清理，不阻塞业务连接。
