## BUG-7074 · 关掉的 Jellyfin / Emby 媒体库，里面的节目还出现在首页「继续」
- **报告**：2027-01-01（应用内反馈 xh0UyoD-A3）
- **真实性**：✅ 真 bug。`fushi/lib/src/sync/jellyfin_video_client.dart` 的 `listResume` / `listNextUp` 不带 ParentId，服务器按整台返回；用户在设置里选的库（`libraryIds`）只管全库枚举，没管这两行。
- **[x] ① 已修复** — 选了库时按库各问一次再合并：继续观看按最近播放排，接下来看各库轮流排；一个库取不到不影响其他库。没选库时照旧只问一次。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/media_server/jellyfin_media_server_test.dart`「只看用户启用的库」。
- **备注**：Plex 没有选库的设置，不受影响。
