## BUG-5630 · 有声书显式 seek 仍按位置猜落地，未收编进 SeekTracker
- **报告**：2026-11-30（用户：架构重构 H4 第 3 轮审查，PR #4676）
- **真实性**：✅ 真问题（结构缺口，不是单个症状）。`fushi/lib/src/media/audiobook/audiobook_controller.dart`
  里显式 seek 有两套私有记账：`_explicitSeekInFlight` + 目标字段（`_beginExplicitSeek` / `_clearExplicitSeekSuppression`）
  与平台在途窗口 `_explicitSeekPlatformOp` / `_explicitSeekPlatformOpSeq`（`_awaitPlatformForExplicitSeek`）；
  `_updateCurrentCue` 再用 `reachedExplicitSeekTargetForTesting`（`posMs >= target - _kExplicitSeekToleranceMs`，单边容差窗）
  与 `classifyActivationTickForTesting`（首次激活恢复点 `_activationRestoreTarget`）从轮询位置猜「到没到」。
  这正是视频侧已删掉的那类写法（BUG-061 / 903 / 3496 / 3798 都出在这里）。
- **[ ] ① 未修复** — 前置已在 PR #4676 落地：
  - `ci/patches/hosted/just_audio_media_kit-2.1.0/` 让桌面端 `seek()` / `load(initialPosition:)` 等到 libmpv 报这条 seek 收场才返回（含媒体还没 duration 时的延迟 seek）；
  - Android 的 just_audio 0.9.x 本来就在 `STATE_READY`（`completeSeek`）时才完成 seek future。
  - 于是「平台 seek future 返回」在两端都等于「落地」。`fushi_seek_landing_guess` 的作用域已覆盖 `fushi/lib/src/media/audiobook/`，
    现存的猜测写法按 kind 记在 `packages/fushi_lints/lib/src/ledger/seek_landing_guess.dart` 里（理由指向本条），只许减不许加。

  根本方案（一次做完，不分半套）：
  1. 控制器持有一个 `SeekTracker`；`_beginExplicitSeek` → `tracker.begin(kind: cue / plain / restore, targetMs:, fromMs:)`，
     目标文件下标与目标 cue 挂在一份 `({SeekRequest request, int fileIndex, AudioCue? cue})` 记录上，删 `_explicitSeekInFlight` 与三个目标字段。
  2. `_awaitPlatformForExplicitSeek` 返回 → `tracker.onBackendEvent(SeekBackendEvent.landed(tag: request))`，抛错 → `tracker.abandon(request)`；
     删 `_explicitSeekPlatformOp` / `_explicitSeekPlatformOpSeq` / `_explicitSeekPlatformPending`。
  3. `_abandonUnansweredExplicitSeek`（completed / 播放出错 / stop）→ `tracker.clear()`；换书 / dispose 同。
  4. 首次激活恢复点：`load(initialPosition:)` 的 future 就是落地事件，`_activationRestoreTarget` 换成一条 `SeekKind.restore` 记录，删 `classifyActivationTickForTesting`。
  5. `_updateCurrentCue`：在途时按 `tracker.isInFlight` 抑制（不再看 `posMs`），删 `reachedExplicitSeekTargetForTesting` 与 `_kExplicitSeekToleranceMs`。
  6. 同类第二处：`fushi/lib/src/media/audiobook/lyrics_player/lyrics_player_apple.dart` 的 `_displayed()` 用
     `(position - pending).inMilliseconds.abs() < 1500` + `_pendingSince` 超时 1200ms 猜「进度条该不该还显示 seek 目标」，
     改成读控制器的 `SeekTracker.inFlight`（在途显示目标、收场后显示真实位置）。
  7. 账本里 audiobook 的 seek 豁免清零；测试改成驱动假平台的 seek future（迟返回 / 抛错 / 被新 seek 顶替 / 暂停态落地）。
- **[ ] ② 未加自动化测试** — 计划：`fushi/test/media/audiobook/` 下按上面四种平台回报驱动假 `AudioPlayer`，断言 cue / 跨章 / 进度落库只在落地后发生；
  `packages/fushi_lints` 的账本豁免归零后由 ratchet 守住。
- **备注**：没在 PR #4676 里一并做，是因为它要改写有声书控制器的 seek 状态机与约 60 处引用及相关测试，第 3 轮还没做到；
  这里不交补丁版。真机验证本轮不做。
