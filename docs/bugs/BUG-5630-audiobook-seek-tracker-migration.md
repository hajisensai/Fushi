## BUG-5630 · 有声书显式 seek 仍按位置猜落地，未收编进 SeekTracker
- **报告**：2026-11-30（用户：架构重构 H4 第 3 轮审查，PR #4676）
- **真实性**：✅ 真问题（结构缺口，不是单个症状）。`fushi/lib/src/media/audiobook/audiobook_controller.dart`
  里显式 seek 有两套私有记账：`_explicitSeekInFlight` + 目标字段（`_beginExplicitSeek` / `_clearExplicitSeekSuppression`）
  与平台在途窗口 `_explicitSeekPlatformOp` / `_explicitSeekPlatformOpSeq`（`_awaitPlatformForExplicitSeek`）；
  `_updateCurrentCue` 再用 `reachedExplicitSeekTargetForTesting`（`posMs >= target - _kExplicitSeekToleranceMs`，单边容差窗）
  与 `classifyActivationTickForTesting`（首次激活恢复点 `_activationRestoreTarget`）从轮询位置猜「到没到」。
  这正是视频侧已删掉的那类写法（BUG-061 / 903 / 3496 / 3798 都出在这里）。
- **[x] ① 已修复**（`a02f80c739`，PR #4676 第 4 轮）：
  - 前置：`ci/patches/hosted/just_audio_media_kit-2.1.0/` 让桌面端 `seek()` / `load(initialPosition:)` 等到 libmpv 报这条 seek 收场才返回，
    收场前位置流报请求位置；Android just_audio 0.9.x 在 `STATE_READY` 才完成 seek future。「平台 seek future 返回」两端都等于「落地」。
  - `audiobook_controller.dart`：每条 seek 经 `SeekTracker.begin` + `awaitCommand`（`_seekTo` 返回这条请求自己落没落地，被顶替的旧请求
    迟返回不写 cue / 进度；`skipToCue` / `playCueOnce` 按它门控）；首次激活恢复点是 `SeekKind.restore`，`load()` 落地后才发唯一一次
    `play()`，激活中暂停撤回这次激活（`_withdrawnActivation`）。删 `_explicitSeekInFlight` 与目标字段、`_explicitSeekPlatformOp*`、
    `reachedExplicitSeekTargetForTesting` / `_kExplicitSeekToleranceMs`、`classifyActivationTickForTesting` / `_activationRestoreTarget`。
  - 同类：`lyrics_player_apple.dart` 的 `_displayed()` 改读控制器的在途 seek；`manga_audio_playback_driver.dart` 走 `awaitCommand`。
  - `fushi_seek_landing_guess` 账本里 audiobook / 歌词页 / 漫画的豁免清零（ratchet 守住，再写回猜测即红）。
- **[x] ② 已加自动化测试**：`fushi/test/media/audiobook/support/gated_just_audio_platform.dart`（假平台，seek future 由测试放行）驱动
  `audiobook_first_activation_restore_guard_test.dart`（恢复点落地前不发 play、只发一次；激活中暂停撤回）、
  `audiobook_manual_seek_explicit_flag_test.dart`、`chapter_transition_seek_guard_test.dart`、`paused_skip_transient_jumpback_test.dart`、
  `skip_to_cue_transient_seek_test.dart`（迟返回 / 抛错 / 被新 seek 顶替 / 暂停态落地）；`fushi/test/media/video/seek_tracker_test.dart`
  覆盖 `awaitCommand` 的顶替 / 落地 / 失败。
- **备注**：真机验证本轮不做（桌面 libmpv / Android 原始失败路径未在真机复测）。
