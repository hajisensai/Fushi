## BUG-6488 · 上锁 / 临时授权的歌自动发给 AI 生成歌词动画主题，并在本机留缓存与学习统计
- **报告**：2026-12-24（PR #5376 月度审查，拍板 `review5376-aitheme`：上锁的不自动发送，手动点才发，和其他外部服务一个口径）
- **真实性**：✅ 真 bug。根因：「能不能自动交给外部服务 / 能不能在本机留痕」没有单一判据，各消费端自己拼「专辑锁 + 插件锁 + 临时授权」，新消费端漏拼就漏。
  - `fushi/lib/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_controller.dart:216` `_autoGenerateFor` 只看开关、提供商和有没有缓存，上锁专辑、上锁插件、互联临时授权的歌照样把歌名 / 歌手 / 歌词发给 AI；同文件 `:292/305/321` 给临时授权的歌落盘。
  - 同类：`fushi/lib/src/media/music/music_study_tracker.dart:227` `_sync` 给临时授权的歌写学习统计。
- **[x] ① 已修复** — 新增唯一判据 `fushi/lib/src/media/privacy/music_track_privacy.dart`（`mayAutoShare` / `mayLeaveTrace`，说不清按受保护算）。AI 主题、在线歌词、MusicBrainz / DLsite 识别、动态、系统媒体卡、窗口外界面、播放历史、断点、学习统计、加入本机歌单都改经它判。AI 主题对受保护的歌只在点「生成」时发，面板写明；临时授权的歌主题只留在内存里。
- **[x] ② 已加自动化测试** — `fushi/test/media/privacy/music_track_privacy_test.dart`（判据 + 守卫：判据以外不许自己拼锁）、`fushi/test/media/music/visualizer/lyric_visualizer_ai_theme_test.dart`、`fushi/test/media/music/music_study_tracker_test.dart` 里带 BUG-6488 的用例。
