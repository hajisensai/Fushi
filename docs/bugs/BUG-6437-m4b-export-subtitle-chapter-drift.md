## BUG-6437 · m4b-export-subtitle-chapter-drift
- **报告**：2026-12-24（做有声书按句存储时实测发现，不是用户报告）
- **真实性**：✅ 真 bug，随包 FFmpeg 实测：整章 AAC 12 章直接相接，每章多出约 28.5 ms，第 12 章起点晚 337 ms。根因在 `fushi/lib/src/media/audiobook/tts/studio/tts_audiobook_export.dart` 的 `buildAudiobookExportArgs`：`-f concat … -c copy` 把每个文件的编码器前导与末帧补齐都留在声音里，时间轴却按扣掉它们的呈现时长（`mvhd`）累加，字幕与章节逐文件越来越早。
- **[x] ① 已修复** — `joinAudiobookTracks` 按编码帧自己接成一个文件，前导只在开头扣一次；时间轴按各文件真实占的帧数算。制作的、导入的 MP4 / M4A 与重新编码的中间文件都走它。
- **[x] ② 已加自动化测试** — `tts_chapter_build_test.dart` 的 ffmpeg 冒烟（AAC / Opus，12 章相接后逐句起点误差 ≤ 5 ms）、`audiobook_export_audio_plan_test.dart` 的重新编码往返。两者都要本机设 `FUSHI_FFMPEG` / `FUSHI_FFMPEG_FULL` 才执行。
- **备注**：多个 MP3 / FLAC 等文件参数一致、直接拷贝时仍走 ffmpeg concat，MP3 每个文件自带的编码延迟仍可能累积，没有实测。
