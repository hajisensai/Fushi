## BUG-6494 · 字幕工作台认不出每句两行的双语字幕、拆日语会把中文一起留下
- **报告**：2026-12-25（做拍板 3g6YdW5W91-rest「双语字幕按上下行拆主副」时沿代码发现，没有用户报告）
- **真实性**：✅ 真 bug。解析层把字幕文件里的换行（ASS `\N`、srt / vtt 换行）折成空格，断点另记在
  `SubtitleMarkup.lineBreakGraphemes`（`native/fushi_compute/src/parse/subtitle/formats.rs` 的 `srt_basic` 测试钉着
  「名前は\nまだない。」→「名前は まだない。」）。`fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart` 的
  `_openSubtitleStudio`（判主字幕语言）与 `_extractJapaneseFromBilingualSubtitle`（拆日语）都直接拿 `cue.text` 当有换行的
  正文用：每句两行的双语字幕在它们眼里是一行「日文 中文」，前者判成日语、不给「拆出双语字幕中的日语」，后者整行算日语、
  中文原样留在拆出的文件里。只有日文、中文各一条事件的写法不受影响。
- **[x] ① 已修复** — 按行读字幕正文收成一个函数 `subtitleCueTextWithLineBreaks`
  （`fushi/lib/src/media/video/bilingual_cue_split.dart`），按断点还原换行；这两处与新的双语拆主副都读它。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/bilingual_cue_split_test.dart`（还原换行、还原后能拆出纯日语）、
  `fushi/test/media/video/video_speech_subtitle_generation_guard_test.dart`（两处调用点的接线）。
- **备注**：
