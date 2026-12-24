## BUG-6411 · lyrics-selection-clip-first-sentence-only
- **报告**：2026-12-23（用户：歌词模式选中两句后导出片段视频，应当导出这两句）
- **真实性**：✅ 真 bug（沿代码确认）。歌词页是独立文档，没有 `window.fushiReader`，`selection.js` 的 `nativeSelectionSentenceRange` 给出的章内坐标与 `audioCuePayload` 全为 null；`reader_fushi/audiobook.part.dart` 的 `_buildAudiobookClipPlan` 于是退回 `currentSentence`（只有选区起点那一句）并按文本在歌词窗口里反查：选两句只导出第一句，台词重复时还会认到更早的同文句。同一缺口让移动端操作条「从此句播放」在 EPUB 书的歌词页认不出句子。
- **[x] ① 已修复** — 歌词文档经 `window.__lyricsSelectionRows` 直接报选区盖住的行，宿主 `resolveLyricsCueSelection`（`fushi/lib/src/reader/lyrics_cue_selection.dart`）按 fragment id 复核后得到 cue，片段导出与「从此句播放」都只认它，不再走坐标 / 文本反查；只选中跳读灰显行时如实拒绝。
- **[x] ② 已加自动化测试** — `fushi/test/reader/lyrics_selection_clip_test.dart`（真 Chrome 装载生产歌词文档拖选两句，断言 cue 与音频窗；另测部分选中、灰显行、窗口错位、跨章、跨文件）；`audiobook_clip_span_anchor_guard_test.dart` 钉住导出侧接线。
- **备注**：未在真实 app 里导出成片复测。
