## BUG-6370 · 查词中途用户自己播放又暂停，收起查词仍被续播
- **报告**：2026-12-23（做反馈 3g6YdW5W91「只有因查词而暂停才自动续播」时核出）
- **真实性**：✅ 真 bug。视频页建 `PlaybackHoldSet` 时没有接「用户接管播放」（`fushi/lib/src/pages/implementations/video_fushi_page.dart` 的 `_playbackHolds`）：查词停下在播的视频后那笔续播账一直留着，浮层开着时用户按播放、再按暂停，收起浮层仍按最初那笔账续播。不能直接监听播放态销账——浮层里「重播本句」与制卡试听也会起播，它们停下后仍该续播。
- **[x] ① 已修复** — `VideoPlayerController.onUserPlaybackStart` 只在用户起播时回调（播放键、播放暂停切换、绕过控制器的控制条按钮），页面接到 `PlaybackHoldSet.surrender`；本页续播与试听走 `_startPlayback`，不回调。明确的「暂停」命令（`_pauseByUser`）同样销账。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/video_lookup_hold_takeover_test.dart`：真控制器接真 hold，三种用户起播后再暂停都不续播，「重播本句」后照常续播；去掉回调即红。
- **备注**：真机手感未验。
