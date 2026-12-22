## BUG-6311 · Mihon 仓库刷新期间删除或改地址的仓库被这一轮刷新写回
- **报告**：2026-12-22（来源：GitHub #5376 / #5421）
- **真实性**：✅ 真 bug。`mihon_manager.dart` 的 `_refreshStores`（旧 :431）拿开跑时的仓库快照逐个联网，返回后无条件 `upsertMangaExtensionStore`；期间用户删 / 改掉的仓库被写回库里，目录也用旧快照整份覆盖。成功、失败两条分支都会写回。
- **[x] ① 已修复** — 联网与落库分开：落库在一个事务里先重读现行行，已删 / 已改的不写；目录按现行仓库集合合并；增删改仓库推进代际，在途刷新在同一个 future 里再跑一轮（`OnlineStoreRefreshCoordinator`，与 LNReader 共用一份实现）。
- **[x] ② 已加自动化测试** — `fushi/test/media/manga/mihon_store_refresh_concurrency_test.dart`（删 / 改 / 加 / 并发 / 持闸等待）。
- **备注**：外部报告 #5376 里编号 6256。协调器取自 #5421；没有照搬它在 `onlineWriteGate` 里落库的做法：ctl 撤销持着这把闸等 `initialise()`，等到的正是在途这轮刷新，会互相等死。未在真实设备上复测。
