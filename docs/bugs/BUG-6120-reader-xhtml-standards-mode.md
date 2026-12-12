## BUG-6120 · 未声明 doctype 的 XHTML 章节进入混杂模式
- **报告**：2026-12-12（GitHub #5146）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/reader_fushi/webview.part.dart:268` 用 text/html 发送 XHTML，`fushi/lib/src/reader/reader_resource_sanitizer.dart:50–60`（修前）未补文档声明。
- **[x] ① 已修复** — 原生清洗给章节补 HTML5 doctype。只检查文档前导区，保留已有声明、XML 头和注释；无 head、body 时的注入也在声明之后。单步字符串工具和已有组合仍保持原字节约定。
- **[x] ② 已加自动化测试** — `native/fushi_compute/src/parse/sanitize.rs` 测 BOM、XML、注释假声明、PUBLIC、缺 head、重复处理与坐标表。`fushi/test/build/webview_response_charset_guard_test.dart` 验真实入口的声明和原有 UTF-8 编码。
- **备注**：原书显式指定的旧式文档声明保留。三模式真机排版待复核。
