## BUG-5679 · OnlineSourceSession 未收编详情 / 章节取数（ops getWork/addWork/downloadWork 仍按 kind switch）
- **报告**：2026-12-01（架构重构 M3 内部发现，非用户报告）
- **真实性**：✅ 真 · 收编未完：M3 ops-reimplements-catalog 已把列表 / 搜索 / 筛选收进 `OnlineSourceSession`（`fushi/lib/src/media/online/host/online_source_session.dart`，Mihon / LNReader 各一实现，守卫 `online_source_session_guard_test.dart`），但审计方案里的 detail / chapters 两个入口未收：`fushi/lib/src/ops/ctl_online_routes.dart` 的 getWork / addWork / downloadWork 仍按 kind 三路 switch（~:860-1150），`updates/video_library_update_probe.dart`、`media/video/online/anime_source_launch.dart` 仍直接调 `animeRuntime.getEpisodes`。
- **[ ] ① 未修复** — 方案：Session 加 `detail(key)` / `chapters(key)`（宿主无关 DTO），ops 三个 switch 收成按 kind 取 session；守卫扩到 getMangaDetails / getChapterList / getEpisodes / runtime.novel。
- **[ ] ② 未加自动化测试** — 计划：扩 `online_source_session_guard_test.dart` 的入口清单；ctl_online_routes_test 覆盖三种 kind 的 getWork。
- **备注**：
