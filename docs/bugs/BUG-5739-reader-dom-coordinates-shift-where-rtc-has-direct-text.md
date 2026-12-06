## BUG-5739 · 「rtc 不算正文」是一次性口径变更：含 rtc 直接文字的章节里，存量 DOM 坐标会偏移
- **报告**：2026-12-02（架构重构 G4 char-coordinates 复审：持久化口径的变化没有登记）
- **真实性**：✅ 存量数据口径变更（写法罕见，影响有限）。G4 之前 JS 的正文判据只排除 `rt` / `rp`（`nodeStartOffsets`、`getMatchableOffset`、VN 的 `ignoredTags`），`<rtc>` 里**直接**带的文字（不包在 `rt` 里的那部分，含 `rtc` 内非 `rt` 子元素的文字）算正文；G4 把判据收成一个（`fushi/assets/reader_engine/selection.js` 的 `rubyAnnotationSelector: 'rt, rp, rtc'`，Rust 侧 `native/fushi_compute/src/parse/epub.rs` 的 `is_ruby_annotation`），这部分文字从此不算。按旧口径写进库的坐标在这类章节里、位于该 `rtc` 之后的部分会一次性前移相应字数：
  - 阅读位置 `char_offset`（学习单位）与 `normCharOffset`（章内分数）；
  - 书 / 有声书收藏的 `normCharOffset`、卡片来源 `charOffset`；
  - 有声书 cue 与选区的可匹配偏移（`getMatchableOffset` 口径）。
  `rtc` 里只有 `rt` 的常见写法不受影响（`rt` 本来就排除）。
- **[ ] ① 未修复** — 方案：随第 3 批单次迁移处理——对含 `rtc` 直接文字的章节（导入时可由 Rust 映射表一并标出），按旧口径（`rtc` 直接文字计入）把存量坐标换回文本位置、再按新口径重算；没有可靠锚文本的坐标只做校验并夹到章内范围。G4 不单改一侧、不留旧口径双轨。
- **[ ] ② 未加自动化测试** — 迁移时补：共享夹具 `test/js/fixtures/chapter_text_map_cases.json` 的 `rtc` 用例上，旧口径坐标经迁移后与新口径映射表的同一文本位置一致。
- **备注**：口径盘点见 `packages/fushi_compute/lib/src/parse/chapter_text_map.dart` 文件头。
