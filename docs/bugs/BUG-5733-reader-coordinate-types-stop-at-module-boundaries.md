## BUG-5733 · 阅读器坐标类型止于页面边界：fragment、选区、歌词位置仍是裸 int
- **报告**：2026-12-01（架构重构 G4 char-coordinates 收尾时登记的遗留）
- **真实性**：✅ 结构缺口（当前无已知错误结果）。G4 把阅读器章内坐标收进 `StudyOffset` / `MatchableOffset`（`packages/fushi_compute/lib/src/parse/chapter_text_map.dart`），口径换算只经 `ChapterTextMap`；但类型只覆盖到阅读页内部，下面几个跨模块载体仍是裸 `int`，编译期挡不住口径混用（BUG-2333 那一类）：
  - `packages/fushi_audio/lib/src/matching/subtitle_rematch_codec.dart:130-131` `SubtitleRematchFragment.normCharStart / normCharEnd`（可匹配口径）。消费点在页面里一进来就包成 `MatchableOffset`，但匹配器一侧（`cue_sentence_resegmenter.dart`、`anchor_gap_filler.dart`、`epub_srt_matcher.dart`、`fushi_engine` 的 `asr_cue_post_host.dart` 等约 250 处读写）全是裸 int。
  - `fushi/lib/src/reader/reader_selection_data.dart:98` `ReaderSelectionData.matchableOffset`（JS `getMatchableOffset` 过桥的值）。
  - `fushi/lib/src/media/audiobook/lyrics_player/lyrics_illustrations.dart:223` `LyricsBookPosition.offset`（学习单位口径）。
- **[ ] ① 未修复** — 方案：`SubtitleRematchFragment` 字段改成 `MatchableOffset`（`fushi_audio` 已依赖 `fushi_compute`），匹配器内部的下标运算随之改型；`ReaderSelectionData.matchableOffset` 解码时即包成 `MatchableOffset`；`LyricsBookPosition.offset` 改 `StudyOffset`。wire / 持久化（`fushi-cue://` 片段、选区 JSON）格式不变，只改 Dart 侧类型。
- **[ ] ② 未加自动化测试** — 改型后由编译期保证；另补守卫：`int` 形参名含 `normChar` / `matchable` / `studyOffset` 的公开 API 一律红。
- **备注**：全书搜索文本偏移（`chapterSearchText` → JS `scrollToSearchMatch`）与收藏锚文本是单一实现内部口径，按 `chapter_text_map.dart` 的口径盘点表不设类型。；`MatchableOffset` 曾同时包着匹配器口径（章节纯文本，排除 `rtc`）与 JS `getMatchableOffset` 口径（当时含 `rtc`），G4 复审已把「哪些文本算正文」收成单一判据（Rust `is_ruby_annotation` / JS `isFurigana`，共享夹具钉住），两套口径现在是同一套，本条只剩改型。
