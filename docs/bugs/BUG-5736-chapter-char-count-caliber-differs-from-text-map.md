## BUG-5736 · 章字数 / 目录锚点（章节纯文本口径）与映射表学习单位在跨节点拉丁词处不同
- **报告**：2026-12-02（架构重构 G4 char-coordinates 复审：口径盘点表把「统计字数」写成映射表口径，与实际不符）
- **真实性**：✅ 口径差异（日文等无空格文字不受影响；空格分词文字的一个词被拆进相邻文本节点时才分叉）。
  - 导入时写进 `chaptersJson` 的章字数（`EpubBook.chapterCharacterCount` → Rust `scan_tree` 的 `flags::TEXT`，`native/fushi_compute/src/parse/epub.rs` `plain_text` 之后 `StudyCharState::add_utf16(&pt.text)`）、目录锚点 `charOffsetInChapter`（`anchor_offsets`，`StudyCharState` 跨文本节点连续累加）、插图位置（`scan_images`）都在**章节纯文本**上数：相邻文本节点直接拼接，`hel<b>lo</b>` 算一个词。
  - 章节坐标映射表（`native/fushi_compute/src/parse/text_map.rs`）与 JS `nodeStartOffsets` / `countChars(node.textContent)` **逐文本节点断词**：`hel<b>lo</b>` 算两个词。
  - 两种口径被直接比较 / 相除：`fushi/lib/src/pages/implementations/reader_fushi/audiobook.part.dart` 的 `audiobookSentenceAudioCrossChapterProgress(studyCharOffset: <映射表>, chapterChars: _chapterCharCounts[..])`（开书恢复、跨章进度）、`navigation.part.dart` 同名调用、`fushi/lib/src/reader/reader_audiobook_panel.dart` 的 `StudyOffset(e.charOffsetInChapter)` 与映射表换出的 cue 学习偏移比较（目录锚点 → cue）。拉丁书里这类词越多，进度分数与锚点 cue 偏得越多。
  - ruby 注释（`rt` / `rp` / `rtc`）的排除判据两边已是同一个（`is_ruby_annotation`，G4 复审修复），不在本条范围。
- **[ ] ① 未修复** — 方案：章字数、目录锚点、插图位置改由映射表同一个文本节点序列、逐节点断词数（`scan_tree` 复用 `text_map` 的序列与计数），使持久化口径与 DOM / 映射表一致。这会改变 `chaptersJson` 的字数与目录锚点的存量值，属持久化口径变更：随第 3 批单次迁移做（`charCaliber` 升版、导入数据重算），不在 G4 里单改一侧。
- **[ ] ② 未加自动化测试** — 迁移时补：同一份章节 HTML 上 `chapterCharacterCount == ChapterTextMap.studyUnitCount`、锚点偏移 == 映射表在锚点处的学习偏移（跨语言夹具 `test/js/fixtures/chapter_text_map_cases.json` 的 `adjacent text nodes break words` 用例即反例）。
