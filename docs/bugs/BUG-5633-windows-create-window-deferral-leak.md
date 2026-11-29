## BUG-5633 · Windows：`onCreateWindow` 答「已处理」却不建窗时，NewWindowRequested 的 deferral 永不完成、窗口表项泄漏
- **报告**：2026-11-29（#4662 卡面加固审查中发现；BUG-5627 让卡面恒答 true 后必经此路）
- **真实性**：✅ 真 bug。`packages/flutter_inappwebview_windows/windows/in_app_webview/in_app_webview.cpp:957-1003`：`NewWindowRequested` 取 deferral、把 `windowWebViews[windowId]` 记进管理器；Dart 答 `true` 时 `nonNullSuccess` 返回 `false`，既不 `put_Handled` 也不 `Complete()`，只等 app 用这个 `windowId` 建新 WebView 来认领。app 只想「拦下不开」（卡面 BUG-5627、以后阅读器同样）时没人认领：deferral 一直挂着、表项随每次 `window.open` 累积。
- **[x] ① 已修复** — 所有权落到表项上：`NewWindowRequestedArgs` 持有 deferral，`complete(newWindow)` 只完成一次（`Handled=TRUE`，给了新窗才设 `NewWindow`），析构时 `complete(nullptr)`，表项被删 / 清空即取消开窗；发起方 `InAppWebView` 记下自己发出的 windowId（`pendingNewWindowIds_`，每次新请求顺手修剪），析构时把还挂着的完成并删除。缺省行为改为 `loadUrl` 后经表项完成；管理器「app 建窗认领」路径改为 `entry->complete(webView)` 后删表项。不用定时器。
- **[x] ② 已加自动化测试** — 源码守卫（`fushi/test/widgets/inappwebview_windows_native_guards_test.dart` 一批照常绿）；没有可跑的 C++ 单测层，本机未编译。
- **备注**：取舍：发起方已销毁后 app 再用该 windowId 建窗，得到的是普通 WebView（请求已被取消）。写进 `PATCHES.md`。
