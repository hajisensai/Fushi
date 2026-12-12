## BUG-5641 · 有声书主播放器被两套 PlaybackHoldSet 各自按住：插图停留到点续播会顶掉查词弹窗的暂停
- **报告**：2026-11-30（架构重构 playback-kernels 第五轮修复中发现，PR #4676）
- **真实性**：✅ 真 bug（存量，代码路径推出，未在设备上复现）。同一个有声书主播放器由两套 hold set 各管一半：
  阅读页的 `_lookupHolds`（`fushi/lib/src/pages/implementations/reader_fushi_page.dart:2932`，查词 / 对话框等）与
  控制器的 `_mainHolds`（`fushi/lib/src/media/audiobook/audiobook_controller.dart:262`，插图停留 / 片段试听）。
  插图停留先按住（播放器已停）→ 用户点词弹出查词：`_lookupHolds.acquire` 看到播放器没在播，不欠续播 →
  停留计时器到点 `_endIllustrationStay()` 只看 `_mainHolds`，原因全放手就续播，查词弹窗还开着时声音就起来了。
  重构前计时器直接 `_player.play()`，行为相同（不是本轮引入）。
- **[ ] ① 未修复** — 根本方案：一个播放器只有一套 hold set（控制器持有，阅读页的查词 / 对话框原因改为在控制器的
  hold set 上 acquire / release），「全部原因放手才续播」由一处判定。要动阅读页查词按住、`PlaybackHoldTarget` 适配与
  `lookup.part.dart` 的续播债务追踪，跨模块，单开一程做。
- **[ ] ② 未加自动化测试** — 计划：控制器级行为测试「插图停留中 acquire 查词原因 → 停留到点不续播 → 查词放手才续播」。
- **备注**：同类检查：视频 / 音乐 / 漫画朗读各自只有一套 hold set（`video_fushi_page` / `web_video_fushi_page`、`music_session`、`manga_lookup_pause`、`video_remote_host`），
  只有有声书是两套。
