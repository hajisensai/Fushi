## BUG-5945 · 单词音频 TTS 兜底念读音栏的转写：中文词条念拼音（qiǎng）而不是汉字（搶）
- **报告**：2026-12-01（与 BUG-5944 同一份反馈：中文配置用 Edge TTS 兜底）
- **真实性**：✅ 真 bug（沿代码路径确认；未实听）。TTS 念什么字由 `wordAudioTtsText` 决定，旧实现 `fushi/lib/src/creator/mining_tts_fallback.dart:289`（旧行）`reading.isNotEmpty ? reading : expression`——不看读音是什么文字。日语词典读音是假名、韩语汉字词读音是谚文，念读音正确；但中文词典的读音是拼音 / 注音 / 粤拼，IPA、罗马字词典同理，TTS 拿到 `qiǎng` 只会照拉丁字母念。查词兜底（`lookup_audio_playback.dart`）、制卡单词音频兜底（`local_audio_enhancement.dart`）共用这一处，制出的卡同样带错音。
- **[x] ① 已修复** — 读音只有含假名 / 谚文时才念，否则念词头。判据收进 `fushi/lib/src/utils/misc/system_tts.dart` 新公开的 `phoneticScriptLanguageOf`（原系统语音选语言用的私有 `_unambiguousScriptLanguage`），系统语音选语言与「念读音还是词头」共用同一个文字判据。
- **[x] ② 已加自动化测试** — `fushi/test/creator/word_audio_tts_text_test.dart` 新增「读音是转写时念词头」组：中文拼音 / 多音节拼音 / 注音 / 粤拼、弹窗把空读音补成词头、日语平假名 / 片假名长音、韩语谚文读音 / 无读音 / romaja、IPA。
- **备注**：日语只念假名读音的固有局限（同音异调词 はし = 橋 / 箸 无从区分）是设计取舍，不属本条。系统语音给「汉字 + 拼音」选语言时仍可能因已装多语言词典而落到引擎默认语言（只影响「系统语音」兜底，不影响固定声音的预设），未在本条处理。
