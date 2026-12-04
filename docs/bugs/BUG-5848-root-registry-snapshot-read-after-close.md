## BUG-5848 · 偏好快照替换后 RootRegistry 的 unawaited 重读与关库竞争
- **报告**：2026-12-05（F7 第一刀定向测试中发现，非用户报告）
- **真实性**：✅ 真 bug。`packages/fushi_core/lib/src/storage/root_registry.dart:350`（`bindDatabaseDefinedRoots` 里的 `onSnapshot`）对每次「偏好底表整体替换」做 `unawaited(rootRegistry.refreshDatabaseRootsOf(db))`：这次读库不登记在库会话的后台工作里，也没人等它。快照替换（例如 `PreferencesRepository.refreshFromDbIfChanged` 发现 `prefs_version` 变了、`PrefsCore._runSnapshot` 发事件）之后紧接着关库时，这次读在已封口的连接上被拒：`DatabaseWorkCancelledException(unregistered): database is closing`（`database_background_work.dart:385`），以未捕获异步错误冒出。
  - 复现：`test/models/app_model_pref_refresh_gating_test.dart` 的「a profile-switch-style direct DB version bump is detected」「a per-source font-size change (MediaSource path) triggers one refresh」两条，dist 两台机器都红（`redOnBoth`），同一会话早些时候的一轮是绿的（时序相关）。用例的 tearDown 在刷新后立即 `db.close()`。
  - 与 F7（`arch/b4-f7-appmodel`）无关：该路径（`PrefsCore` → `RootRegistry`）不经 `AppModel`，F7 只改了用例里的调用名（`appModel.refreshPrefCacheIfChanged()` → `appModel.prefsRepo.refreshFromDbIfChanged()`，原转发体就是这一句）。
- **[ ] ① 未修复** — 根本方案：`onSnapshot` 触发的重读登记为本代库会话的后台工作（`runBackgroundWork` / 会话所有的任务），关库前排空或取消；或把刷新挂到 `DatabaseRootsBinding` 自己持有、`cancel()` 时等待在飞的那次。不吞异常、不加延迟。
- **[ ] ② 未加自动化测试** — 建议：fushi_core 层「快照替换后立即关库不抛」的行为测试，外加把上述两条 gating 用例恢复为稳定绿。
- **备注**：归 fushi_core 存储根（batch3 path-value-typed 一带）的负责方。
