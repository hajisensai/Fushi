## BUG-6127 · Android WebView 销毁期间遗漏 renderer 死亡接管
- **报告**：2026-12-12（应用内反馈 TrL_IKcpkP，Android Chromium 报共享 renderer 退出未被全部 WebView 接管）
- **真实性**：✅ 确认存在同类缺口。原 `third_party/flutter_inappwebview_android/android/src/main/java/com/pichillilorenzo/flutter_inappwebview_android/webview/in_app_webview/InAppWebView.java:2054-2072,2118` 释放 Dart 通道后换成仅接 `onPageFinished` 的临时客户端，等 about:blank 加载后才销毁。其间 renderer 死亡会回落系统默认处理，且已退出的 renderer 无法完成空页导航。BUG-1386 的 Dart 侧守卫覆盖不到这段。
- **[x] ① 已修复** — 每个视图独立的 `WebViewDisposalClient` 接管收尾。普通和兼容客户端都记录运行期 renderer 退出并按原行为通知 Dart。释放前已退出时不再导航。等待空页期间退出时由原生接管。所有终态只移除、销毁一次，仍经原有无痕配置释放路径。
- **[x] ② 已加自动化测试** — `fushi/test/webview/webview_disposal_client_test.dart` 以 JVM 执行生产客户端，覆盖先退出、释放中退出、空页完成前后退出和重复回调，并检查普通与兼容客户端的接线。
- **备注**：反馈栈无法锁定具体 WebView 和时序，未在原设备复现。
