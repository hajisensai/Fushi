## BUG-5713 · mihon-uninstall-clear-data-host-store
- **报告**：2026-12-01（第 3 批 M2a 实现时发现，代码路径推出，未真机复现）
- **真实性**：✅ 真 bug（代码路径）。`fushi/lib/src/media/manga/mihon/mihon_manager.dart` `uninstallExtension(clearData: true)`（约 1210–1235 行）只删 Drift `manga_source_preferences`（经 `clearMangaSourcePreferences` / `deleteMangaExtension`），不调 `runtime.clearSourceData`：扩展宿主那份 `source_<id>` SharedPreferences（Android 是 app 私有偏好，桌面是 sidecar `<appDir>/settings/`）、台账 `source_<id>_fushi_host_snapshot` 与源站 cookie 都留着。重装同一扩展后库里快照为空、不写任何值，扩展读到的是卸载前自己存的 token / 设置——用户勾了「同时清除数据」，宿主侧数据却没清。对照 `clearSourceData(source)`（约 1418 行）是先清宿主再清库的完整路径。
- **[x] ① 已修复** — 卸载明确选择清数据时，先从数据库取完整来源清单并检查跨包 ID 冲突，逐源走与单源相同的宿主清理。Android 和桌面共用 `HostPreferenceSnapshot.clearById`，等待在途调用结束，按来源 ID 清 store 和台账，不执行待卸载的 APK。按站点清 Cookie，清理失败保留安装记录供重试。未选择清数据时连 Drift 偏好也保留（修前 `database_library.part.dart:498` 无条件清掉）。
- **[x] ② 已加自动化测试** — `mihon_manager_install_test.dart` 覆盖多源、禁用源、保留、冲突及失败重试，`mihon_database_test.dart` 覆盖偏好快照保留与失效，`mihon_cookie_jar_test.dart` 覆盖落盘失败后再次清除。Android `MihonPreferenceSnapshotTest` 与桌面 `HostPreferenceSnapshotTest` 验证按 ID 清理，不加载扩展、不清其他来源。
- **备注**：多个来源逐个清理，不同宿主存储之间没有原子回滚，后续源失败时已完成的清理不会撤销。
