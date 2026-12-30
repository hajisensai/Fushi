## BUG-6925 · 阅读器工具栏选「贴边」时，栏盖住正文底部几行
- **报告**：2026-12-30（用户：应用内反馈 Iyvz3SsMzv）
- **真实性**：✅ 真 bug。栏要不要给正文留位置只看「悬浮控制栏」偏好（默认开），没看栏本身是什么样式：`fushi/lib/src/pages/implementations/reader_fushi_page.dart` 的 `_bottomBarFloating` 直接返回 `tapEmptyToHideChrome`。贴边栏整宽不透明，照样被当成悬浮的胶囊处理，正文预留恒为 0。
- **[x] ① 已修复** — 「栏是否浮在正文上」收成一个判据 `readerBarsFloatOverText`（`reader_chrome_floating.dart`）：样式是悬浮且偏好开着才算。顶栏 / 底栏预留、状态行、底色、收放都读它；设置页里「悬浮控制栏」及名下两行只在悬浮样式下显示，样式说明补一句「贴边栏给正文让位」。
- **[x] ② 已加自动化测试** — `fushi/test/reader/reader_docked_bar_reserve_bug6925_test.dart`（挂真阅读器页读下发的 `setChromeInsets`：三种阅读模式、两种样式、开关两态、收起再展开）、`reader_toolbar_style_setting_effect_test.dart`（设置行随样式显隐）。
- **备注**：收起 / 展开时位置由引擎的 `setChromeInsets` 自己重锚，三种模式都有，不另做。
