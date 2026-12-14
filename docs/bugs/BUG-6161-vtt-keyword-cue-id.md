## BUG-6161 · WebVTT 把标识符以块关键字开头的字幕整条丢弃
- **报告**：2026-12-14（本地 WebVTT 样例复现）
- **真实性**：✅ 真 bug。`native/fushi_compute/src/parse/subtitle/formats.rs:309` 用前缀匹配来跳过元数据和注释。给一条有效时间轴和正文 Hello 加上标识符 NOTE-1 后，解析结果从一条变为零条。
- **[x] ① 已修复** — 71b3976c NOTE 和 WEBVTT 按空格或制表符分隔的首词识别，STYLE 和 REGION 按整行识别。
- **[x] ② 已加自动化测试** — `native/fushi_compute/src/parse/subtitle/formats.rs` 中的 `vtt_block_keywords_do_not_hide_cue_identifiers` 验证五种标识符的时间与正文，并检查六种仍需跳过的块。
- **备注**：`cargo test --profile quick --locked --lib parse::subtitle` 通过 21 项。未在客户端播放媒体。
- **同类收口**：歌词解析器 `native/fushi_music/src/lyrics/subtitle.rs` 的 `parse_vtt` 同样用 `starts_with("WEBVTT"/"NOTE")`，已改成同一套整词规则，并加 `vtt_block_keywords_do_not_hide_cue_identifiers`（`cargo test --profile quick --lib lyrics::subtitle` 4 项通过）；`fushi_compute` 补 `NOTE:` 作标识符的用例。
