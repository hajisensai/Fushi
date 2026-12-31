## BUG-6975 · Linux 查词弹窗制卡成功却提示导出失败
- **报告**：2026-12-31（应用内反馈 gp19dPrGYw：Linux 上从书籍 / 漫画弹窗制卡，卡已写进 AnkiConnect，弹窗却立刻显示 Failed to export card；视频里看不到）
- **真实性**：✅ 真 bug。`packages/flutter_inappwebview_linux/linux/in_app_webview/in_app_webview.cc:5749`（`ResolveInternalHandlerWithReply`）把 Dart 的返回值求成 JS 对象再回给页面。随包的 WebKit 2.52 里，脚本消息的对象回包到页面时键都在、值全是 `undefined`（用同一接口在 WebKitGTK 2.52.6 上实测：`{ankiConnect:true}` 收到 `undefined`，布尔与字符串完好）。弹窗读不到 `ankiConnect` 就按失败显示。凡是返回对象的桥调用在 Linux 上都受影响，不只制卡；视频里弹窗随后就关，所以看不到。
- **[x] ① 已修复** — 回包一律以 JSON 文本（字符串）过桥，页面桥脚本用启动时捕获的 `JSON.parse` 还原（`javascript_bridge_js.h` 的 `_fushiReply`），不再依赖 WebKit 传对象。
- **[x] ② 已加自动化测试** — `fushi/test/build/inappwebview_bridge_closure_safe_test.dart`（在 node 里执行真实桥脚本，对象 / 布尔 / null / 字符串回包都要还原）；`fushi/test/build/inappwebview_bridge_lock_apple_linux_guard_test.dart`。
- **备注**：C++ 侧未在本机编译（缺 WPE 开发头文件），也未在 Linux 实机跑过 app；由 PR CI 的 Linux 构建与反馈人复测确认。
