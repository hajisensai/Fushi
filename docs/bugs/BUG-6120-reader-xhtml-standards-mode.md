## BUG-6120 · 未声明 doctype 的 XHTML 章节进入混杂模式
- **报告**：2026-12-12（GitHub #5146）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/reader_fushi/webview.part.dart:268` 用 text/html 发送 XHTML，`fushi/lib/src/reader/reader_resource_sanitizer.dart:50–60`（修前）未补文档声明。
- **[x] ① 已修复** — 合流采用 BUG-6189 的整章入口，统一在原文与所有注入内容之前写入 HTML5 doctype，保留作者的原始声明。下发与离线建表共用该入口，片段处理不加声明。
- **[x] ② 已加自动化测试** — 见 BUG-6189 的 Rust 解析模式与映射表测试。另由 `fushi/test/build/webview_response_charset_guard_test.dart` 验证 XML 声明前的 doctype 与正文 UTF-8 编码。
- **备注**：原书显式指定的旧式文档声明保留。三模式真机排版待复核。
