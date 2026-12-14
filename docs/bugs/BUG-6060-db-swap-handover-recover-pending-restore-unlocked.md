## BUG-6060 · 换库交接遗留：recoverPendingRestore 在启动期不在换库锁内，崩溃窗口只被回滚日志挡住
- **报告**：2026-12-12（post-merge 汇总，集成 PR #5136 合并后登记）
- **真实性**：✅ 真遗留（design-db-swap-handover / #5132 合并后登记）。fushi/lib/src/models/app_model.dart:4149 启动期调 BackupRestoreService.recoverPendingRestore（restore.part.dart:2777，覆盖导入崩溃补完），发生在主库会话打开之后，没放进 runDatabaseSwap 的换库锁；主进程崩在换库中途、辅助进程（:popup 等）随后开库的窗口里，目前只有 #5126 的回滚日志这一种会被拒开。根本做法：把 recoverPendingRestore 与「换库中途崩溃」的标记统一进换库锁 / 共享锁判据：任何进程开库前先看换库日志（覆盖导入与回滚同一种日志），有则拒绝或先收尾，补完本身持换库锁执行。测试：database_swap 子进程夹具（packages/fushi_core/test/support/database_swap_child.dart）加崩在中途后辅助进程开库被拒的用例。
- **[ ] ① 未修复** — 根因修法见备注
- **[ ] ② 未加自动化测试** — 见备注
- **备注**：来源：PR #5132 正文末段与拍板台 design-db-swap-handover 的遗留说明。
