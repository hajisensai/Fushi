## BUG-6372 · Linux 内嵌网页不上报 HTTP 错误（4xx / 5xx）
- **报告**：2026-12-22（修 BUG-6371 时发现）
- **真实性**：✅ 真 bug。`packages/flutter_inappwebview_linux/linux/in_app_webview/webview_channel_delegate.cc:1256` 有 `onReceivedHttpError`，Dart 侧接收分支也齐，但原生没有任何调用点：`in_app_webview.cc` 的 `OnDecidePolicy` 已经读到状态码，只交给了 `onNavigationResponse`。后果：
  - 站点验证页（`cloudflare_challenge_page.dart`）靠它把站点自己的 4xx / 5xx 页排除在「放行」之外，Linux 上错误页会被当成放行而关页，源随后仍报原错误。
  - 「浏览」标签页空响应体的 HTTP 错误在 Linux 上不出失败页，只剩一片空白。
- **[x] ① 已修复** — `OnDecidePolicy` 的响应分支在裁决之前上报状态码 ≥ 400 的响应，主框架与 iframe 都报并带 `isForMainFrame`，判据与时机同 Apple 实现（`InAppWebView.swift` 的 `decidePolicyFor navigationResponse`）。错误页正文照常加载，`onLoadStop` 照常来。Cloudflare 的挑战页本身是 403：它解完会重新导航，`onLoadStart` 复位错误标记，验证照常收尾（真站复测见备注）。
- **[x] ② 已加自动化测试** — `fushi/integration_test/linux_webview_http_error_itest.dart`（本地服务器：主文档 404 / iframe 500 / 正常页 / 验证页遇 500 不关、换成正常页后自己关）；`fushi/test/build/linux_webview_unsent_events_guard_test.dart`（每个声明的事件都要有原生调用点，存量只减不增）。
- **备注**：2026-12-22 在 Linux 桌面 app（Debian trixie 容器 + Xvfb，WPE WebKit 2.48.3）跑过上面的集成测试：修复后两条都过；换回修复前的 `in_app_webview.cc`，两条都红（没有上报；验证页把 500 页当成放行关掉）。同一构建对带 Cloudflare 的真站复测验证页，首次 / 浏览器仍持有放行 / 删掉旧放行重开，三种都自动关页。「浏览」标签页的失败页没有在 Linux 上单独看过。
