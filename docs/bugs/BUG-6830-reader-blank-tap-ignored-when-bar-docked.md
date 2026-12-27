## BUG-6830 · 阅读器控制栏占位时点正文空白不收栏，只有底部能点
- **报告**：2026-12-25（用户：「这本书在 ios 只能点底部收起或者展开工具栏」）
- **真实性**：✅ 真 bug，不限 iOS。iPhone 17 模拟器用真触摸复现：关掉「悬浮控制栏」后，点段尾空白与行间空白，JS 都正确报了空白，栏不动。根因在 `reader_fushi/chrome.part.dart:1512`（修前）：`_handleReaderBlankTap` 先判 `_anyChromeFloating`，否则再判 `tapEmptyToHideChrome` 才 `_toggleChrome()`；而 `_bottomBarFloating` 就是 `tapEmptyToHideChrome`，所以占位时两条都不成立，点击被丢掉。状态行 / 页眉 / 顶部进度 / 双页模式各自写了一份「悬浮走这边、占位走那边」，没带这个条件，所以只有它们能收。
- **[x] ① 已修复** — 收放收成一个入口 `_toggleControlBar`：正文空白、双页空白、状态行、页眉、顶部进度、快捷键、自绘排版视图（`FushiLayoutReaderView`）都走它，只看底栏是哪种形态。「悬浮控制栏」的说明改为先讲它做什么（浮在正文上、不占位置），点空白收放两种形态都有。
- **[x] ② 已加自动化测试** — `fushi/test/reader/reader_control_bar_toggle_entry_guard_test.dart`（不许再分叉出第二份）；`fushi/integration_test/ios_reader_blank_tap_itest.dart`（真触摸，分页 / 连续 / VN × 占位 / 浮动）。
- **备注**：点在字上仍是查词，不收栏。命中字的范围比字形大 6 px（TODO-916，为了好点），排得很满的页空白不多。
