## BUG-5853 · widget-test-db-close-hangs-on-drift-opening-lock-in-dead-fakeasync
- **报告**：2026-12-05（第 3 批收口：根绑定重读回归排查中定位，非用户报告）
- **真实性**：✅ 真（测试宿主结构问题）。widget 测试里，停在已结束 FakeAsync 里、仍占着 drift `_openingLock`（drift 2.33 `engines.dart:584`，`super.close()` 与每条查询的 `ensureOpen` 共用）的查询，会让 `db.close()` 永远挂住；现有的停滞 Zone 释放（`packages/fushi_core/lib/src/database/database_background_work.dart` `_releaseWorkInStalledZones`）只管登记过的后台工作，管不到 drift 内部锁。第 3 批收口时根绑定的整份重读在真事件循环里与用例体并发查询，触发了这一类（video_resource_* / settings_home_search_breakpoint 超时），已从源头去掉（偏好写经写入口时不再额外重读，`watchDefinedRootsChangedUnhandled`），但同类并发写手仍可能撞上。
- **[ ] ① 未修复** — 机制上让测试库的关库不依赖已死 Zone 里的 drift 续体（例如测试宿主下关库前推进 / 释放挂在已结束 FakeAsync 上的连接续体，或禁止后台工作与用例体在不同时钟里共用同一连接并加守卫）。
- **[ ] ② 未加自动化测试** — 修时补「真事件循环里的查询与 FakeAsync 用例体交错后 close 不挂」。
- **备注**：另：`packages/fushi_core/lib/src/storage/root_registry.dart` 的重读依赖 drift 内部 Zone 键 `#DatabaseConnectionUser`，升级 drift 时由 `root_registry_test` 守住。
