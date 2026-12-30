## BUG-6880 · Emby 合集已有分集封面，播放时选集缺图
- **报告**：2026-12-27（用户：emby 播放时选集没封面，合集内其实已经有了）
- **真实性**：✅ 真 bug。入库规格为避免保存令牌会移除封面地址（`media_server_book_spec.dart:46`）。重开合集时 `media_server_library.dart:714` 只保留规格快照，仅起播集重取详情。`video_fushi_page.dart:5848` 只把远端地址交给选集，丢失了本地封面路径和查剧照的书身份。另外 `jellyfin_video_client.dart:2915` 只取 Primary，遗漏详情页可显示的 Thumb。
- **[x] ① 代码修复** — 016c3783d69。连播保留同一服务器、同一作品的库行，按本机书身份批量读取剧照和封面来源。直接播放与入库统一按详情页的图种取图，不持久化带令牌的 URL。
- **[x] ② 自动化测试** — `media_server_library_test.dart` 覆盖重开后的兄弟集，`jellyfin_media_server_test.dart` 覆盖仅有 Thumb 的分集，`video_episode_rail_stills_test.dart` 覆盖手动封面和本地、服务器剧照顺序。
- **备注**：2026-12-30 在 Windows 真 app 上用真实 Emby 合集复测通过：重开后 42 集全部有封面且互不相同。Android 未复测。
