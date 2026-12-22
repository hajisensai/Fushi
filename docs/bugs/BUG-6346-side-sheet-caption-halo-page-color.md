## BUG-6346 · 右侧面板盖住标题行时窗口按钮仍按底下页面取色
- **报告**：2026-12-22（核对漫画设置面板截图时发现）
- **真实性**：✅ 真 bug。根因 `fushi/lib/src/reader/reader_desktop_chrome.dart:1101`：贴右的侧板盖住了标题行右端，却没有向顶栏上报自己的底色；顶栏继续按底下的页面（漫画黑底）画柔光与浅色按钮，白面板右上角出现一团灰影、按钮看不清。
- **[x] ① 已修复** — `_ReaderSidePanel` 贴右时用 `FushiTitleBarColorScope` 上报面板底色，贴左不表态；阅读器四类侧板共用这一处。
- **[x] ② 已加自动化测试** — `fushi/test/reader/reader_side_sheet_test.dart`
- **备注**：
