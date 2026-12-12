## BUG-6009 · 在线源自动对轴与波形截音频不认外挂音轨
- **报告**：2026-12-09（修 BUG-6008 时盘点同类调用点发现；无用户报告）
- **真实性**：读码确认（未真机复现）。旧 `_streamAlignAudioSource`（`fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart:5873`，已删）只取 `controller.miningSource`（视频主流），`_fetchStreamAlignAudio` 按 `controller.currentAudioStreamIndex` 裁；而选中外挂音轨时 `currentAudioStreamIndex` 返回 null（`video_player_controller.dart` 「选中的是外挂可选音轨」分支）。结果：在线源选了外挂音轨时，自动对轴 / 波形视图截的是主流的默认音轨（另一种语言），DASH 纯视频主流则没有音轨可截。制卡、人声检测、整集音频现取都已经认 `miningAudioSource`（BUG-6008 把它们收到同一中继口径），只剩这一处。
- **[x] ① 已修复** — 对轴 / 波形的流音频经 `resolveStreamAlignAudioInput`（`media/video/subtitle/video_stream_subtitle_audio.dart`，内部走与整集音频同一个选源函数 `currentVideoStreamSubtitleAudio`）：外挂音轨优先、不带 `-map`，缓存键 `StreamAlignAudioInput.cacheKey` 带 `ext`/`a` 与轨号；`subtitle.part.dart` 的 `_streamAlignAudio` 是唯一入口，`_fetchStreamAlignAudio` 收这个输入，主流与外挂音轨不再各自读地址。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/subtitle/stream_align_audio_input_test.dart`（选源 / 不 `-map` / 缓存键分离）+ `fushi/test/pages/video_disc_menu_and_stream_align_wiring_guard_test.dart`（入口经同一选源函数且读 `miningAudioSource`，旧名不得回流）。
- **备注**：
