## BUG-5857 · server-root-path-raw-update-bypasses-root-registry
- **报告**：2026-12-05（第 3 批收口：根绑定重读收窄时发现，非用户报告）
- **真实性**：✅ 真。`packages/fushi_server` 的 `server_backup.dart:641`、`server_layout_step.dart:365` 用 `customStatement('UPDATE media_sources SET root_path = ?')` 改来源根，不声明 updates、不走写入口，根注册表收不到通知，进程内已解析的 StoredPath 仍按旧根解析，直到重开库。根注册表的兜底重读按「改行不改根」的前提只认来源表增删（`packages/fushi_core/lib/src/database/database_prefs_media.part.dart` `watchDefinedRootsChangedUnhandled`）。
- **[ ] ① 未修复** — 按类收口：`root_path` / `transport` 只能经单一写入口写（写入口在事务帧上标记根变化），加守卫禁止对这两列的裸 SQL 更新；上面两处改走写入口。
- **[ ] ② 未加自动化测试** — 守卫 + 「服务端改来源根后注册表即时可解析新根」用例。
- **备注**：第 3 批收口分支 `b3-close`。
