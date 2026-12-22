## BUG-6228 · vertical-baseline-font-patch-all-platforms
- **报告**：2026-12-16（审查发现）
- **真实性**：✅ 真 bug。阅读器的字体请求（`fushi/lib/src/pages/implementations/reader_fushi/webview.part.dart:191` 自定义字体、`:319` 书内字体）无条件走 `readerVerticalBaselineFontCache.resolve`（`fushi/lib/src/reader/font_vertical_baseline_flag.dart:50`）。它清 `head.flags` 第 5 位，按自己的文档只有 Apple CoreText 认这一位；Android / Windows / Linux（FreeType / DirectWrite）上是白做，且每个 WOFF2 都会被整包解码、改成 sfnt 再下发（多占内存与带宽，下发的也不再是原字体文件）。
- **[x] ① 已修复** — 唯一决策点收进 `VerticalBaselineFontCache.resolve`：`fontEngineHonoursVerticalBaselineFlag(defaultTargetPlatform)`（只有 iOS / macOS）不成立时原样返回调用方字节，不解析、不缓存。判据不是 `webViewUsesCustomSchemeTransport`（Linux 也走自定义 scheme，但栅格化是 FreeType）。查词弹窗 / SRS 卡面的字体下发不调这个补丁，无同类调用点。
- **[x] ② 已加自动化测试** — `fushi/test/reader/font_vertical_baseline_flag_test.dart`：Android / Windows / Linux / Fuchsia 带这一位的 sfnt 与 WOFF2 都原样返回、不调补丁、不进缓存；iOS / macOS 照常清位；判据只含 iOS / macOS。
- **备注**：
