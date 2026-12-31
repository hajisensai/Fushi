## BUG-6974 · 换词词块行出现 / 切换时逐帧改同列 WebView 的高度
- **报告**：2026-12-27（amemiya02，PR [#5951](https://github.com/hajisensai/Fushi/pull/5951)）
- **真实性**：✅ 真 bug。根因：`fushi/lib/src/pages/implementations/dictionary_popup_layer.dart` 的 `_buildRefineBar`（空态换词查到后词块行出现）与 `fushi/lib/src/lookup/lookup_refine.dart` 的 `LookupRefinePanel`（结果页点「修改」在词块 / 输入框间切换）各套了一层 `FushiAnimatedSize`，与释义的 `Expanded(WebView)` 同在一列，动画期间每帧都改 WebView 的约束，Android 平台视图因此连发 `setSize`。
- **[x] ① 已修复** — 词块行一次切到终态高度，进场与切换动效只剩透明度 / 位移；空态里的整块面板下方没有 WebView，尺寸动画保留。
- **[x] ② 已加自动化测试** — `fushi/test/lookup/lookup_refine_test.dart` 两条 `BUG-6974` 用例：空态 ⇄ 有结果、词块 ⇄ 输入框各逐帧泵 400ms，断言 WebView 每次交互高度只变一次且不拆建 `State`（修复前分别记录到 10 / 9 个高度）。
- **备注**：应用外查词展开 / 收起句子的同类问题在 [#5878](https://github.com/hajisensai/Fushi/pull/5878) 里修，不在本条范围。Android 真机观感未复测。
