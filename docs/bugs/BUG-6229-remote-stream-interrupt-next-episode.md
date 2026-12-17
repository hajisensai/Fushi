## BUG-6229 · remote-stream-interrupt-next-episode
- **报告**：2026-12-16（用户：群反馈截图，Emby 剧集《怪奇物语》S02E01 共 48:53，播到 27:29 突然弹「下一集」倒计时；反馈人猜是按动漫时长写死）
- **真实性**：✅ 真 bug，与动漫时长无关。根因 `fushi/lib/src/pages/implementations/video_fushi/episode.part.dart` `_recoverInterruptedStream`：播放途中 HTTP 流断了，libmpv 把读到的末尾当 EOF；页面已用 `isInterruptedStreamEnd` 判出「远早于片尾 = 流断了」，但只去问线路故障转移器，服务器只有一条线路（或当前线路其实还通）时 `switched == false` 就走 `_finishPlaybackCompleted`——按「播完」上报停止并启动自动连播倒计时。
- **[x] ① 已修复** — 流断了一律不当播完：远端一程（`session.remotePlayback != null`）断流时，媒体服务器先问故障转移器，换不了 / 没有线路概念就在当前线路按断点重新取流续播（OSD「连接中断，已从断点继续播放」）；同一集上次续播后没往前播出 15 秒就又断（`shouldReconnectInterruptedStream`，`media_server_route_failover.dart`），上报停止并停在失败态（可重试 / 返回），不弹下一集。
- **[x] ② 已加自动化测试** — `fushi/test/pages/video_stream_interrupted_reroute_test.dart`（换不了线路→同线路续播且无倒计时；续播后原地又断→失败态；往前播一段后又断→再续一次），`fushi/test/sync/media_server_route_failover_test.dart`（判据单测）。
- **备注**：修前「换不了线路按播完处理」是 PR #4007 的保守兜底，非拍板要求。
