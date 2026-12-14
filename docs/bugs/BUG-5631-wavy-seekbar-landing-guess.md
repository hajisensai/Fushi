## BUG-5631 · 共用进度条 FushiWavySeekBar 松手后按位置差 / 时间寿命猜 seek 落地
- **报告**：2026-11-30（用户：架构重构 H4 第 4 轮返修盘点同类，PR #4676）
- **真实性**：✅ 真问题（与 BUG-5630 同一类：UI 自己记 seek 目标、从位置去猜落地）。
  `fushi/lib/src/utils/components/fushi_m3e_player.dart:644`（`_pendingSeek` / `_pendingAt`）与
  `:752-757`（`_readClock`：`(p - pending).abs() < 2s` 算追上、`DateTime.now().difference(_pendingAt) > 1s` 算过期）。
  松手后在这两个猜测之间显示目标：后端落地慢于 1 秒（暂停态 / 网络遥控 / 远端流缓冲）就先弹回旧位置再跳过去；
  落点离旧位置不到 2 秒时第一帧旧位置就被当成「追上了」。
  同类的另一处——有声书歌词页 Apple 进度条 `lyrics_player_apple.dart` 的 `_LyricsScrubberState`——已在 PR #4676 随 BUG-5630 删掉
  （它的时钟是有声书控制器，seek 在途时报目标）。
- **[ ] ① 未修复** — 这个控件是四种后端共用的（`FushiPlaybackClock` 的实现：有声书 `LyricsPlayerClock`、视频桌面面板
  `_PanelClock`、音乐 `MusicEngineClock` / `_StageLyricClock`、视频遥控 `_RemoteClock`），根本解是把「seek 在途时报目标」
  收进 `FushiPlaybackClock` 的契约，由各后端自己的 seek 记账给出，控件删掉 `_pendingSeek` / `_pendingAt`：
  1. `FushiPlaybackClock.position` 文档改成「按位置的 seek 在途时报目标」；
  2. 有声书：已满足（`AudiobookPlayerController._effectiveFilePosition`，PR #4676）；
  3. 视频桌面面板：`_PanelClock` 读 `VideoPlayerController` 经 `SeekTracker.peek` 调和后的位置；
  4. 音乐：`MusicPlayerEngine` 的音频后端还没有 seek 记账（只有 MV 背景接了 libmpv 落地事件），要先给引擎持有一个
     `SeekTracker` 并接 `NativeSeekEventSource`；
  5. 视频遥控：电脑端快照没有「seek 在途」字段——wire 只增：快照加 `seekTargetMs`（在途时有），手机端 `_RemoteClock` 读它；
     旧电脑不报时退回快照位置（不猜）。
  `fushi_seek_landing_guess` 的作用域已加上 `fushi_m3e_player.dart`，现存的两处猜测按本条记在账本里，只许减。
- **[ ] ② 未加自动化测试** — 计划：控件层用假时钟断言「松手后显示时钟给的位置、不自己保留目标」；各后端时钟各一条
  「seek 在途报目标、落地后报真实位置」的单测；遥控端加 `seekTargetMs` 的 wire golden。
- **备注**：没在 PR #4676 里一并做，是因为第 4、5 两步要改音乐引擎的后端与遥控 wire（跨两个子系统），按规则上拍板台分批；
  这里不交补丁版。真机验证本轮不做。
