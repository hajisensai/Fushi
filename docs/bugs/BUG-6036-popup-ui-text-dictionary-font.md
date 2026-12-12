## BUG-6036 · 查词弹窗里的界面文案（「未找到搜索结果」等）用了词典字体而不是软件界面字体
- **报告**：2026-12-10（用户：应用内反馈 0UA6WZpiYn，拍板台答复「查词弹窗里面的未找到搜索结果这几个字」应走 UI 字体）
- **真实性**：✅ 真 bug。`fushi/assets/popup/popup.js` 空态 `.no-results-title` / `.no-results-hint`（innerHTML 拼串）没有任何界面文案标记，落在 `dictionaryLanguageFontCss`（`fushi/lib/src/reader/dictionary_language_css.dart`）的根兜底链里，该链首位是用户给词典配的自定义字体；弹窗里没有「软件界面字体（appUi 目标）」这个字体域，`popup_settings_injection.dart` 只注入词典字体。同类：`.audio-hint` / `.inline-hint` / `.fushi-btn-tip` 三条提示条同样漏标。
- **[x] ① 已修复** — popup.js `uiText()` 打 `data-fushi-ui`（innerHTML 拼串用 `uiTextAttrs()`）并补标上述节点；Dart 侧 `dictionaryUiFontCss` 把 `appUiFontChain` 注入成 `[data-fushi-ui]` 规则（排在 `:lang()` 之后），appUi 的 `@font-face` 与 `/dictfonts/` 白名单一并补上。
- **[x] ② 已加自动化测试** — `fushi/test/reader/dictionary_language_css_test.dart`（dictionaryUiFontCss）、`tools/browser-extension/popup-ui-text-lang.test.js`（uiText / uiTextAttrs / 源码守卫）
- **备注**：浏览器扩展弹窗不注入界面字体规则（没有 appUi 字体通道），`data-fushi-ui` 在那里无副作用。未在真机肉眼复测。
