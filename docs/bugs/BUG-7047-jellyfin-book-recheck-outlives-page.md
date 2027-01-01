## BUG-7047 · 打开过书或漫画页后每次切回窗口都会问一遍 Jellyfin
- **报告**：2027-01-01（开发者复核登记，反馈 7NYTZy3U6B）
- **真实性**：✅ 真 bug（根因 `fushi/lib/src/pages/implementations/media_server/user_media_servers_view.dart` 的两个 provider 不是 autoDispose，离开页面后仍在监听回到前台，且没有最短间隔）
- **[x] ① 已修复** — 两个 provider 改 autoDispose；`JellyfinBookServers.recheckOnResume` 一分钟内不重问
- **[x] ② 已加自动化测试** — `fushi/test/media/discovery/sources/jellyfin_book_discovery_source_test.dart`、`fushi/test/pages/media_server/user_media_servers_view_test.dart`
- **备注**：
