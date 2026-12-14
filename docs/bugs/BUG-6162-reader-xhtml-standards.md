## BUG-6162 · 无 DOCTYPE 的 XHTML 章节在 WebView 中进入怪异模式
- **报告**：2026-12-14（GitHub #5146）
- **真实性**：✅ 真 bug。`native/fushi_compute/src/parse/sanitize.rs:520` 原先直接拼接章节。仅有 XML 声明的 XHTML 以 text/html 下发后进入怪异模式，Chrome 中正文 28px 时表格文字只有 16px。
- **[x] ① 已修复** — 6b5d2794 整章下发与预建文本映射共用文档标志。缺声明时补 HTML5 DOCTYPE，已有声明保留在注入内容之前，单步片段处理不变。
- **[x] ② 已加自动化测试** — `parse::sanitize` 8 项、`packages/fushi_compute/test/sanitize_test.dart` 9 项通过。新用例先失败后通过，覆盖 XML、注释、已有声明、缺 head/body 与映射一致性。
- **备注**：macOS Chrome 加载清洗结果与阅读器引擎，分页、连续、VN 的 document.compatMode 均从 BackCompat 变为 CSS1Compat，前两种模式的表格文字恢复 28px。未做移动端实机验证。
