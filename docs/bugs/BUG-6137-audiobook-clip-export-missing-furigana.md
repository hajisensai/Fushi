## BUG-6137 · 有声书导出片段视频缺振假名
- **报告**：2026-12-11（用户：阅读器竖排选区「花巻桔梗です」→「导出片段视频」，画面没有振假名）
- **真实性**：✅ 真 bug。画面文本不是取阅读器正文，而是逐句取 `AudioCue.text`（对齐用的听写稿，没有 ruby、标点也常与原书不同）：`fushi/lib/src/media/audiobook/audiobook_clip_export.dart` `clipCueSpansWithDelay`（修前 :219）只带 `text/startMs/endMs`；竖排 HTML 渲染 `audiobook_clip_webview_render.dart` `buildAudiobookClipVerticalHtml`（修前 :28）把整句 `_escapeHtml` 成纯文本；横排走 Flutter 离屏栅格化（`audiobook_clip_text_render.dart`），Flutter 文本根本排不了 ruby。导出链从数据到渲染都没有读音这一维。
  同类问题一并处理：①选区跨两个音频文件时 `miningSentenceCueSpan` 静默只留第一个文件的 cue（后半段声音丢了）；②有原生选区但多句计划解析失败时回落「当前句」，导出「选了几句、只有一句声音」；③cue 之间没被认领的正文、超出 cue 的选区首尾字不进画面。都违背「选区的字和音频至少都要包含」。
- **[x] ① 已修复** — 本 PR（`claude/video-export-furigana-missing-8a8d7d`）：画面文本改取 EPUB 正文（`LyricsCueTextResolver.resolveClipSegments`，与歌词模式同一套 cue→正文映射），带 ruby，首尾补到选区边界、cue 间缝隙并入前一句、切点不切开 ruby；`AudiobookClipCueSpan` / `AudiobookClipTextSegment` 带 `rubies`；横竖排收成一条 HTML 渲染路径（`buildAudiobookClipHtml`，删 Flutter 栅格化），振假名显示跟随阅读器 `furiganaMode`（`toggle` 视频点不了按显示）；跨音频文件选区如实拒绝；有原生选区时不再回落当前句。
- **[x] ② 已加自动化测试** — `fushi/test/media/audiobook/audiobook_clip_book_text_test.dart`（正文/ruby 取法、覆盖契约、HTML ruby 与写排方向、furigana 模式、管线接线守卫）；`mining_audio_clip_test.dart` 跨文件用例改为期望空 span。
- **备注**：未在真机 / 模拟器复测导出画面（headless WebView 截图），只验到 HTML 产物与管线接线。
