## BUG-6225 · popup-find-webview-focus-non-windows
- **报告**：2026-12-16（PR #5330 自查：查词弹窗内容内搜索）
- **真实性**：✅ 真缺口。焦点在 Flutter 时按 Ctrl+F / ⌘F 或点弹窗顶栏搜索按钮，`DictionaryPopupWebViewState.openFind()`（`fushi/lib/src/pages/implementations/dictionary_popup_webview.dart`）会转发进 WebView 打开搜索条，接着用 `moveKeyboardFocusIntoWebView`（`fushi/lib/src/webview/webview_keyboard_focus.dart:21`）把系统键盘焦点交给 WebView。只有 Windows 有实现（fork 的 `moveFocusIntoWebView` → WebView2 `MoveFocus`，见 `packages/flutter_inappwebview_windows/PATCHES.md`）。Android / iOS / macOS / Linux 在 `webview_keyboard_focus.dart:32-37` 返回 false：flutter_inappwebview 6.1.x 没有对应 API，搜索条开了，但要先点一下输入框才能打字。
- **[ ] ① 未修复** — 根本方案：在各平台 inappwebview fork（或 Fushi 自有平台通道）里各加一条同名同语义的「把原生焦点交给这个 WebView」，与 Windows 补丁对齐：Android `View.requestFocus()`、iOS / macOS `becomeFirstResponder` / `makeFirstResponder`、Linux `gtk_widget_grab_focus`。然后去掉 `webview_keyboard_focus.dart` 里的平台分支，改成统一调用。
- **[ ] ② 未加自动化测试** — 各平台补丁落地后，在对应平台的集成测试里断言：Flutter 侧触发 openFind 后，`document.activeElement` 就是搜索输入框。
- **备注**：搜索条打开后网页侧已经调了 `input.focus()`；缺的只是系统层焦点。
