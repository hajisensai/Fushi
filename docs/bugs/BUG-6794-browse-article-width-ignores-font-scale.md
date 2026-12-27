## BUG-6794 · 翻阅正文字号不是百分之百时整页被撑宽、右边切掉
- **报告**：2026-12-24（用户：一些词典总索引显示有问题修一下）
- **真实性**：✅ 真 bug。翻阅把字号倍数写在 `#entries-container` 自己的 `zoom` 上，而宿主注入的 `popupViewportScript`（`fushi/lib/src/pages/implementations/dictionary_popup_webview.dart` `__fushiApplyPopupViewport`）按视口宽钉死容器宽度时只除了 `<html>` 的 zoom：字号 175% 时横排正文宽 1.75 倍，整页偏右、右边被切。多列布局（`popup.js` `effectiveDictColumns`）还会把这个宽度再写到卡片上。
- **[x] ① 已修复** — 容器宽度再除以阅读字号倍数；换字号、进出整条阅读都重算（`__fushiArticleSyncWidth`）；整条阅读只有一条内容，恒单列。
- **[x] ② 已加自动化测试** — `fushi/test/pages/popup_viewport_scrollbar_gutter_test.dart` 3b。
- **备注**：真词典（日本語文型辞典 三语版「总索引」）在 Chrome 里走完整渲染，三列设置 + 页面缩放 0.5 + 字号 175%：改前内容宽 2053，改后 1180，等于视口宽。
