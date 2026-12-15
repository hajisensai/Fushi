## BUG-6192 · WebVTT 字幕把字符引用直接显示为源码
- **报告**：2026-12-14（本地构造 WebVTT 多行字幕复现）
- **真实性**：✅ 真 bug。`native/fushi_compute/src/parse/subtitle/formats.rs:323` 只剥标签、未解码字符引用，R&amp;D 按七个字符进入字幕正文与换行位置。
- **[x] ① 已修复** — 97389765 仅 WebVTT 在解析样式之后、计算字素位置之前复用 HTML 字符引用解码逻辑，已转义的尖括号和反斜杠仍为字面文本。
- **[x] ② 已加自动化测试** — 新增 `vtt_character_references_are_literal_text` 先红后绿，另覆盖溢出引用后继续解码。Rust 字幕与 HTML 定向测试 26 项通过，Dart `subtitle_native_parity_test.dart` 14 项通过。
- **备注**：原有冻结语料摘要未变。未做视频实机播放验证。
