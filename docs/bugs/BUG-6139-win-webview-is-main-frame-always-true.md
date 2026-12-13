## BUG-6139 · Windows WebView：shouldInterceptRequest 的每个请求都自称主框架，逐请求广告拦截空转
- **报告**：2026-12-12（BUG-6132 审查读码发现，拍板台事项 win-webview-is-main-frame-always-true 已批准）
- **真实性**：✅ 真 bug（读码确认，未上真机打印）。`packages/flutter_inappwebview_windows/windows/types/web_resource_request.cpp` 原第 47 行，由 `ICoreWebView2WebResourceRequest` 构造 `WebResourceRequest` 时无条件 `isForMainFrame = true`；该构造只在 `in_app_webview.cpp` 的 `add_WebResourceRequested` 处理器里用，产物经 `shouldInterceptRequest` / `onLoadResourceWithCustomScheme` 送到 Dart。消费端：
  - `fushi/lib/src/web_adblock/web_adblock_wiring.dart` `interceptForAdblock` 首行 `if (request.isForMainFrame ?? false) return null` → Windows 上所有子资源、iframe 文档全部放行，逐请求拦截一条也不进引擎；`inferAdblockRequestType` 首行同条件 → 永远判成 `document`。
  - 同一处理器里 `rememberMainFrameInjectedOk`（fushi.local 假失败纠正）用 `ResourceContext == DOCUMENT` 当「主框架」判据，iframe 文档也会被记进去（同类错误）。
  - `hasGesture` / `isRedirect` 原先根本不填（Dart 侧恒 null），也没有资源类型可用（平台接口的 `WebResourceRequest` 没这个字段）。
  - 其余 `isForMainFrame` 的 Dart 消费点（阅读器、查词弹窗、漫画、歌词、卡面、浏览器标签页等）读的都是 `onReceivedError` / `onReceivedHttpError` 的请求，那个由 `NavigationStarting` 的主框架导航构造（`in_app_webview.cpp` NavigationCompleted 分支），本来就是真值，不受影响。
- **为什么不能直接从 WebView2 读**：`ICoreWebView2WebResourceRequestedEventArgs` 只有 `ResourceContext`（主框架文档与 iframe 文档都是 `DOCUMENT`）；`ICoreWebView2WebResourceRequestedEventArgs2::get_RequestedSourceKind`（SDK 1.0.2365.46 起）的 `DOCUMENT` 是「主页面及其 dedicated worker 与 iframe」，也分不出主框架。请求对象上没有 frame id。`CoreWebView2.NavigationStarting` 只为主框架触发（iframe 走 FrameNavigationStarting），且先于该导航的网络请求。
- **[x] ① 已修复** —
  1. 新增 `windows/in_app_webview/main_frame_request_tracker.h`（纯 std C++，无 COM）：`NavigationStarting`（含每次重定向重新触发）登记「等文档请求的主框架导航」（导航 id → 去 fragment 的 URL、IsRedirected、IsUserInitiated），`NavigationCompleted` 清掉；`WebResourceRequested` 里非 `DOCUMENT` 一律非主框架，`DOCUMENT` 与在途主框架导航 URL 配上才是主框架，配上即消费（同页之后同 URL 的 iframe 不会再被认成主框架）。请求带 `Sec-Fetch-Dest` 时以它为准（`document` 才可能是主框架，`iframe` / `frame` 等一律不是）。在途登记上限 16 条。
  2. `WebResourceRequest` 从 WebView2 构造的唯一入口改为 `(request, ResourceContext, MainFrameRequestTracker&)`，原「只给 request」的构造删除，写不出不经判定的版本；同时填真实的 `isRedirect` / `hasGesture`（只有主框架文档可知，取自它对应的那次导航；子资源与 iframe 文档 WebView2 不给，明确为 null），并新增 `resourceContext`（WebView2 资源类型，16 个枚举值全映射）。
  3. `rememberMainFrameInjectedOk` 改用真实的 `isForMainFrame`。
  4. Dart：插件新增 `WindowsWebResourceRequest`（`WebResourceRequest` 子类，多 `resourceContext`）与 `WindowsWebResourceContext`，控制器对原生送来的请求一律用它解码；`inferAdblockRequestType` 对 Windows 请求先用 WebView2 资源类型（iframe 文档 → `subdocument`），`other` / `manifest` 等无对应项的再回退请求头 / 扩展名推断。
- **[x] ② 已加自动化测试** —
  - C++：`packages/flutter_inappwebview_windows/windows/test/main_frame_request_tracker_test.cpp`（`tool/run_webview_main_frame_request_test.ps1`，cl 直编；27 项：子资源非主框架、主文档配对与消费、iframe 文档、重定向重登记、导航完成后清除、Sec-Fetch-Dest 优先、上限）。
  - 插件 Dart：`packages/flutter_inappwebview_windows/test/windows_web_resource_request_test.dart`（解码、与 C++ `webResourceContextName` 的线名一一对应、原生构造不再写死 `isForMainFrame = true` 且必须经 tracker、控制器 `shouldInterceptRequest` 交出 `WindowsWebResourceRequest`）。
  - App：`fushi/test/web_adblock/web_adblock_wiring_test.dart`「Windows (WebView2) requests, BUG-6139」组（子资源按 WebView2 类型进引擎、广告 iframe 文档按 `subdocument` 判定被拦、主框架文档仍不判定、资源类型映射表）。
- **备注**：
  - **未实测**：Windows 真机上打开含跨站 iframe 的页面、确认主框架文档请求确实被配上（`NavigationStarting` URI 与请求 URI 一致）、iframe 与子资源判为非主框架、广告实际被拦，本轮没做。若配对在某种导航上漏掉，表现是主框架文档被当成 iframe 交给 adblock 引擎判定（`$document` 之外的规则一般不命中顶层页）以及 fushi.local 主框架假失败纠正失效——真机验证时重点看阅读器 / 漫画（fushi.local）加载与浏览模块。
  - WebView2 请求头里是否带 `Sec-Fetch-Dest` 未在真机确认；不带时完全靠导航配对，带时以头为准。
  - Linux fork（`packages/flutter_inappwebview_linux`）`in_app_webview.cc` 的 `isForMainFrame` 是按 WebKit 真值算的（4117 行），load-failed 恒 true 是因为 WPE 的 load-failed 只报主资源，不属同类问题；Linux 网络层不做逐请求 adblock。
