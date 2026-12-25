## BUG-6831 · iOS 与 macOS 上语音试听和按文件播放的合成音频全部打不开
- **报告**：2026-12-25（应用内反馈 Eb7p8qT7TM「iOS 系统语音 TTS 无法使用」；kZ_MFXOgMg 是同一提示，iOS 27.2.1，系统语音与 Microsoft Edge 都失败，很可能同因）
- **真实性**：✅ 真 bug。根因在 `packages/fushi_engine/lib/tts/tts_audio_cache.dart` 的 `audioPathFor`：合成音频一律存成 `<key>.audio`，前提是「播放器按内容识别容器」。Apple 的 AVPlayer（just_audio 在 iOS / macOS 上的后端）打开本地文件先看扩展名，不认识就报 `AVFoundationErrorDomain -11828 Cannot Open`，不看内容。
  - 取证（iOS 27.0 模拟器与 macOS 27.2 结果一致）：同一份字节只改扩展名，`.wav` / `.mp3` 为 readyToPlay，`.audio` / `.part` / `.bin` / 无扩展名一律 -11828。合成本身没有问题：同款 `AVSpeechSynthesizer.write` 代码产出的 WAV 正常。
  - 受影响的是把缓存路径直接交给播放器的地方：声音试听（`tts_voice_preview.dart`）、制作台试听（`tts_studio_page.dart`）、漫画朗读（`manga_read_aloud_controller.dart`）、朗读会话里的片段试听（`audiobook_controller.dart` `playRange`）。整本朗读走 `StreamAudioSource`、带 Content-Type，不受影响，所以一直没暴露。
  - 误导项：试听把一切未知异常都显示成「语音服务返回的音频无效」，也不写日志（`tts_voice_preview.dart` 的 `on Object`），排查因此被引向合成引擎。
- **[x] ① 已修复** — 缓存发布成 `<key>.<真实容器扩展名>`（`.wav` / `.mp3`）；旧的 `<key>.audio` 命中时改名沿用，不重新合成（改不了名时先照旧用）；朗读会话的文件列表改成取哪句现算哪句（`TtsSentenceFiles`），不再合成前预先拼路径。试听、制卡兜底语音、台词朗读里的未知异常不再说成服务返回坏音频，试听失败写错误日志。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/tts/tts_audio_cache_test.dart`「文件名带真实容器的扩展名」组（命名、按内容定名、旧缓存迁移、并发命中、文件被占用、换容器清残留）；`tts_sentence_audio_source_test.dart`、`tts_voice_preview_test.dart`。
- **备注**：没有在真 iPhone 上用修好的 app 复测（要在用户的设备上装包，未经同意不做）；上面的 AVPlayer 取证用独立探针在模拟器与 Mac 上做。
