## BUG-6084 · 浏览器弹出页被回收后切回空白
- **报告**：2026-12-12（反馈 3-qm43fabc，HBK-AUDIT-235）
- **真实性**：✅ 真 bug。原 `fushi/lib/src/web_browser/tab_view/web_browser_tab_view.dart:147,1358,1378-1390` 把 windowId 是否已认领记在视图 State，回收后丢失。重建会再次提交旧 ID 并省略 URL，但 `packages/flutter_inappwebview_windows/windows/in_app_webview/in_app_webview_manager.cpp:248-250` 首次已删除对应项。
- **[x] ① 已修复** — 标签页在首次挂上控制器时消费窗口 ID。后续按最后地址重建。外壳和活跃列表共用标签页的视图判据，首个地址回传前保留弹窗。
- **[x] ② 已加自动化测试** — `fushi/test/web_browser/web_browser_tabs_controller_test.dart` 验证首个地址返回前和回收后状态，`fushi/integration_test/web_browser_shell_itest.dart` 在 Windows 以 window.open 弹页、回收、切回并核对新控制器里的地址与正文。
