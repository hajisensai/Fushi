## BUG-5713 · mihon-uninstall-clear-data-host-store
- **报告**：2026-12-01（第 3 批 M2a 实现时发现，代码路径推出，未真机复现）
- **真实性**：✅ 真 bug（代码路径）。`fushi/lib/src/media/manga/mihon/mihon_manager.dart` `uninstallExtension(clearData: true)`（约 1210–1235 行）只删 Drift `manga_source_preferences`（经 `clearMangaSourcePreferences` / `deleteMangaExtension`），不调 `runtime.clearSourceData`：扩展宿主那份 `source_<id>` SharedPreferences（Android 是 app 私有偏好，桌面是 sidecar `<appDir>/settings/`）、台账 `source_<id>_fushi_host_snapshot` 与源站 cookie 都留着。重装同一扩展后库里快照为空、不写任何值，扩展读到的是卸载前自己存的 token / 设置——用户勾了「同时清除数据」，宿主侧数据却没清。对照 `clearSourceData(source)`（约 1418 行）是先清宿主再清库的完整路径。
- **[ ] ① 未修复** — 根本方案：卸载且 `clearData` 时，对该扩展的每个源先走与「清除来源数据」同一条宿主清理（store + 台账 + cookie），再删库行；需要决定扩展已损坏、宿主加载不了它时的语义（宿主清理只按 `sourceId` 命名的存储做，不依赖加载扩展，Android `MihonChannelHandler.clearSourceData` 与桌面 `SourceDataHandler` 都要改成不经 `loader.load` / `invokeExclusively` 的版本）。跨 Dart / Android / 桌面 sidecar 三处，不在 M2a 范围内。
- **[ ] ② 未加自动化测试** — 修复时加：`MihonManager.uninstallExtension(clearData: true)` 用 fake runtime 断言宿主清理被调到每个源；Android / sidecar 侧按 `sourceId` 清理的 JVM 单测。
- **备注**：M2a 已让 `clearSourceData` 的 Android 路径连台账一起清（`MihonPreferenceBridge.clear`），与桌面 `SourceDataHandler` 一致。
