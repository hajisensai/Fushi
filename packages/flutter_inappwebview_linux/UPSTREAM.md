# flutter_inappwebview_linux（vendored）

- 上游：pub.dev `flutter_inappwebview_linux` **0.1.0-beta.1**（2026-02-04，
  https://github.com/pichillilorenzo/flutter_inappwebview/tree/master/flutter_inappwebview_linux），
  Apache-2.0。`example/` 未带入；`linux/test/` 原样保留。
- 为什么 vendor：上游这版依赖 `flutter_inappwebview_platform_interface ^1.4.0-beta.3`，
  只有把整套 `flutter_inappwebview` 升到 6.2.0-beta.3 才解得开；本仓 Windows / Android
  实现是基于 6.1.5 / 接口 1.3.0 的 fork（`packages/flutter_inappwebview_windows`、
  `third_party/flutter_inappwebview_android`），整体升 beta 会波及五个平台的阅读器与查词。
  所以只把 Linux 实现拿进来降到 1.3.0。
- 注册：6.1.5 的 `flutter_inappwebview` 不 endorse Linux，由 `fushi/pubspec.yaml`
  直接依赖本包完成注册。

## 本仓改动

### Dart 层降到 platform_interface 1.3.0

- 删除 1.4 才有的 `create*Static()` 覆盖里引用不存在类型的那几个
  （`PlatformWebNotificationController`、`DefaultInAppLocalhostServer.static()`），其余
  1.4 新增方法只去掉 `@override`（1.3.0 基类没有它们，保留无害）。
- `toMap({EnumMethod? enumMethod})` → `toMap()`（1.3.0 无 `EnumMethod`）。
- JS handler：1.3.0 只有 `JavaScriptHandlerCallback(List<dynamic> args)`；原生侧仍按 1.4
  形状发 `{args, origin, isMainFrame, ...}`，Dart 侧只取 `args`（`_LinuxJavaScriptHandlerData`），
  禁用名单按 Windows fork 的 `_JAVASCRIPT_HANDLER_FORBIDDEN_NAMES` 本地化。
- 1.4 才有的回调：`onDownloadStarting` 去掉（回落 `onDownloadStartRequest` / `onDownloadStart`）；
  `onShowFileChooser` 无 1.3 对应，直接返回 null（原生侧走默认处理）；
  `useOnAjaxReadyStateChange` / `useOnAjaxProgress` 设置项不存在，删掉推断。
- `requestFocus()` 去掉 1.4 的 `direction` / `previouslyFocusedRect` 参数；
  `getCacheModel()` 删除；`saveWebArchive` 断言去掉 `isSupported()`。

### 原生：薄注册层 + 运行时 dlopen WPE 实现

- 上游把整个插件（连同 libWPEWebKit）直接链进 runner：系统没装 WPE WebKit（Ubuntu 24.04
  官方源就没有）时**整个 app 起不来**。改为：
  - `fushi_wpe_loader.cc` → `flutter_inappwebview_linux_plugin`（runner 链接的就是它，
    不依赖 WPE），注册时从自身所在目录 dlopen `libflutter_inappwebview_linux_wpe.so`
    并调用改名后的 `fushi_inappwebview_wpe_register_with_registrar`；另注册
    `fushi/flutter_inappwebview_linux/runtime` channel 报告加载结果。
  - 上游全部源码编成 `flutter_inappwebview_linux_wpe`（编译期宏把公开注册函数改名，
    避免与薄层同名），作为 bundled library 装进 `bundle/lib/`。
  - CMake 里所有 WPE 侧依赖改为可选：缺失时只编薄层并给出 WARNING，而不是 FATAL_ERROR。
- 不再把系统的 libWPEWebKit / libwpe / libWPEBackend-fdo 拷进 bundle：上游只拷库本体，
  不带 WPEWebProcess / WPENetworkProcess 辅助进程（按编译期 libexec 路径查找）与依赖树，
  在没装 WPE 的机器上本来就跑不起来，只会把 bundle 钉死在构建机的 WPE ABI 上。
  WPE WebKit 改为发行版运行时依赖。
- Dart：`lib/src/fushi_runtime_status.dart`；`LinuxInAppWebViewWidget.build` 在后端不可用时
  显示安装提示，`LinuxHeadlessInAppWebView.run` 抛 `LinuxWebViewUnavailableException`。

### 原生：首屏加载事件竞态（上游 bug）

- 上游在 `InAppWebView` 构造函数里就开始初始加载，此时 channel 还没 `AttachChannel`、
  Dart 控制器也还没装 handler；`initialData` 走 `load_bytes`，加上 `loadData()` 自己转一圈
  主循环，几乎同步载完，`onLoadStart` / `onLoadStop` 全被丢掉——Dart 永远等不到页面载完
  （实测 `dict_style_preview_null_reply_crash_itest` 卡死在 `onLoadStop`）。URL 加载只是靠
  网络延迟碰巧赶上。
- 修法：widget 路径（`InAppWebViewManager::CreateInAppWebView`）设
  `deferInitialLoad = true`，构造时只记下初始内容；Dart 在
  `LinuxInAppWebViewWidget._onPlatformViewCreated` 里控制器构造完（handler 已就位）后发
  `fushiLoadInitialContent`，原生 `LoadInitialContent()` 才开载，顺序与其它平台一致
  （`onWebViewCreated` 之前触发、事件在之后到达）。headless / 多窗口 / InAppBrowser 路径
  不变（它们的 handler 在创建前就已装好）。
- `WEBKIT_CHECK_VERSION(2, 50, 0)` 守住 `webkit_web_view_get_theme_color`（Debian trixie 的
  WPE 2.48 没有它，2.48 上返回「无主题色」）。

### 原生：自定义 scheme 按 context 只注册一次、按 web view 分发（上游 bug）

- 上游每个 `InAppWebView` 都以 `this` 为 user_data 在**共享的** `WebKitWebContext` 上
  `webkit_web_context_register_uri_scheme`；WebKit 拒绝同一 context 重复注册同一 scheme，
  于是之后所有 web view 的该 scheme 请求都路由给**第一个** `InAppWebView`——它被 dispose
  之后就是悬空指针。实测：同一会话第二次打开书，`fushi-reader://` 请求打到已关闭的阅读器，
  章节永远载不出（content ready 超时、停在 `about:blank`）；嵌套查词弹窗的
  `image://` / `dictmedia://` 由外层弹窗应答。
- 修法：每个 context 每个 scheme 只注册一次（已注册集合挂在 context 的 GObject data 上，
  随 context 销毁），回调不带 user_data，按 `webkit_uri_scheme_request_get_web_view`
  在 `WebKitWebView* → InAppWebView*` 登记表里找归属；析构时注销。

### Dart：平台视图不再 autofocus

- 上游 `CustomPlatformView` 的 `Focus(autofocus: true)` 让每个 WebView 一挂载就抢走 Flutter
  焦点，而它的 `onKeyEvent` 对所有键返回 `handled`、全部转给 WPE——宿主页快捷键（阅读器里
  Esc 关查词弹窗等）被整个吞掉。改为 `autofocus: false`：与 Windows WebView2 一致，键盘
  默认归 Flutter，用户点进 WebView（`onPointerDown` 里 `requestFocus`）后才进 DOM，由宿主的
  键盘桥交回 Dart。

### 原生：桥锁定（BUG-3762，安全补丁）

契约见 `docs/specs/2026-10-23-dictionary-script-sandbox.md`「JS ↔ 原生契约：桥锁定」。上游的桥
脚本注入所有 frame，`_bridgeSecret` 是脚本字面量（任何 frame 都读得到），`_isMainFrame` 读了不用，
沙箱 iframe 照样能调桥。改动：

- `plugin_scripts_js/javascript_bridge_js.h`：所有 JS→原生调用收进闭包函数 `_fushiPostToNative`，
  自动附 `_fushiBridgeToken`（令牌只在闭包里，不挂 window）。`callHandler('_fushiLockBridge')` 由桥
  脚本拦截：原生回令牌 → 存进闭包，Promise resolve 成 `'fushi-bridge-locked-v1'`；其余一律 `false`。
  插件其它脚本（console / ajax / fetch / 颜色 / 日期 / 打印 / web message 等）本来就都走
  `callHandler` 包装，未改。
- `in_app_webview/in_app_webview.cc` `handleScriptMessageWithReply`：拦截 `_fushiLockBridge`（不分发
  到 Dart），已锁或 JS 自报非主 frame → 回 `false`；否则 `getrandom` 取 256 bit 令牌（拿不到 CSPRNG
  就拒绝锁定，不退回 `mt19937`）。锁定后每次调用（含所有内部 handler）先校验令牌（逐字节异或比较）
  且 `_isMainFrame` 为真，不满足的 `g_warning` 后丢弃、不回调。WPE 的 with-reply 信号不带 frame 信息，
  所以权威是令牌，`_isMainFrame` 只是额外过滤。
- `OnLoadChanged`：`WEBKIT_LOAD_COMMITTED`（`load-changed` 只报主 frame）清令牌，放在
  `channel_delegate_` 判空之前。不在 `STARTED` 清：失败 / 转下载的临时加载会留下仍带沙箱 iframe 的
  旧文档，它必须保持锁定。
- 未锁定时行为不变（`_fushiLockBridge` 这个名字除外：它不再分发到 Dart）。
- 守卫：`fushi/test/build/inappwebview_bridge_lock_apple_linux_guard_test.dart`。

### callHandler 闭包安全（2026-11-29）

App 用每个 WebView 各自的秘密 handler 名调敏感 handler，调用方是文档解析时就抓好的
`callHandler` 引用；之后同一 realm 里还会跑不可信脚本（导入的 Anki 卡片模板、EPUB 脚本）。不变式：
桥脚本跑过之后，后来的页面脚本不管 hook 什么，都看不到也改不了这类调用的 handler 名、参数、
桥锁令牌和 `_bridgeSecret`。

- `plugin_scripts_js/javascript_bridge_js.h`：桥 IIFE 改 strict；注入时抓好
  `Function.prototype.call` / `bind`（uncurry，调用期不查 `.call`）、`Object.create`、
  `JSON.stringify`、`Promise.prototype.then`，`callHandler` 这个 message handler 的 `postMessage`
  直接 `bind` 到 handler 上。上游的 `_postMessage.call = Function.prototype.call` 是给捕获的函数挂
  自有属性，页面经 `webkit.messageHandlers.callHandler.postMessage.call` 就能改掉，已删
  （顺带也不再改写页面的 `Array.prototype.slice.call` / `Promise.prototype.then.call`）。
- 消息体是 `Object.create(null)` 逐键赋值（不触发 `Object.prototype` setter），参数由
  `_fushiArgsJson` 逐个序列化（输出与原 `JSON.stringify(slice(arguments, 1))` 相同，不走
  `Array.prototype`、继承下标和内置原型上的 `toJSON`，规则见 Windows fork 的 PATCHES.md）。
- 锁请求的 reply promise 先定义自有 `constructor = undefined` 再用抓好的 `then`：`then` 不再去读
  页面可改的 `Promise.prototype.constructor` / `Symbol.species`。普通调用也经同一个 `_fushiThen`
  解析回包（见下「回包走 JSON 文本」；回包内容本来就不在保密范围内）。令牌经原生 reply promise 直接进闭包，不经页面可达的状态。
- 锁语义不变。`_windowId` 仍在调用时读 `window._flutter_inappwebview_windowId`（上游如此，不是
  调用内容）。未在 WPE 上实机验证 null 原型消息体的序列化（WebKit 的消息序列化只读自有属性）。
- 守卫：`fushi/test/build/inappwebview_bridge_closure_safe_test.dart`（node 里跑真实脚本，假
  `webkit.messageHandlers` + with_reply promise）。

### 回包走 JSON 文本（BUG-6975，2026-12-31）

上游把 handler 的返回值在一个独立 `JSCContext` 里还原成 JS 对象，再交给
`webkit_script_message_reply_return_value`。WebKit 2.52（Flatpak 包自带 2.52.5；在 WebKitGTK 2.52.6 上
用同一 API 实测）送到页面时，对象的键都在、值全是 `undefined`；布尔 / 数字 / 字符串不受影响。于是所有
回对象的桥调用在 Linux 上全坏，例如制卡回包的 `ankiConnect:true` 读成失败。

- `in_app_webview.cc` `ResolveInternalHandlerWithReply`：只回一个字符串，内容就是 JSON 文本；不是合法
  JSON 的按字符串编码，不让页面解析报错。
- `javascript_bridge_js.h`：`_fushiPostToNative` 用注入时抓好的 `JSON.parse` 解析，再把结果给调用方。
- `evaluateJavascript` / `callAsyncJavaScript` 的对象结果（页面 → 原生）实测正常，未改。
- 守卫：`fushi/test/build/inappwebview_bridge_closure_safe_test.dart` 的 Linux 场景。

### 程序化键盘焦点（BUG-6225，2026-12-16）

WPE 的按键经 Flutter 转发：只有 `CustomPlatformView` 的 `_focusNode` 持有 Flutter 焦点时才进网页，
它的 `onFocusChange` 同时设置 WPE 的 focused 状态。宿主在 Flutter 持焦时用脚本聚焦了网页里的输入框
（查词弹窗按 Ctrl+F 打开内容内搜索），需要一条路把这个焦点交进去：

- `custom_platform_view.dart`：新参数 `onKeyboardFocusRequester`，`initState` 交出
  `_focusNode.requestFocus`，`dispose` 交 `null`。
- `in_app_webview.dart`：`LinuxInAppWebViewWidget` 记下这个回调，控制器建好后转给控制器（两边谁先到都行）。
- `in_app_webview_controller.dart`：`fushiKeyboardFocusRequester` 与 `moveFocusIntoWebView()`
  （无视图返回 false）。Windows / Android / macOS 在 method channel 上答同名方法；app 只经
  `fushi/lib/src/webview/webview_keyboard_focus.dart` 调用。

### 指针事件自带键盘修饰键（BUG-6385，2026-12-22）

WebKit 填 `MouseEvent.shiftKey` / `TouchEvent.shiftKey` 等字段只看指针事件自己的 modifiers。上游只在按键事件里同步修饰键，
而平台视图不再 autofocus（见上），没焦点时收不到按键，按住 Shift 悬停的 `mousemove` 恒为
`shiftKey=false`，阅读器 / 漫画的悬停查词失效。

- `SetCursorPos` / `SetPointerButton` / `SetScrollDelta` / `SendTouchEvent` 必传 `keyboardModifiers`；Dart 侧由
  `wpeKeyboardModifiersOf` 读 `HardwareKeyboard`（按键路径同一函数），InAppBrowser 窗口取 GDK 事件的 `state`。
- 测试：`test/pointer_keyboard_modifiers_test.dart`、`fushi/integration_test/linux_reader_shift_hover_itest.dart`。

### HTTP 错误上报（BUG-6387，2026-12-22）

- `in_app_webview.cc` `OnDecidePolicy`：响应状态码 ≥ 400 时发 `onReceivedHttpError`（主框架与 iframe，
  带 `isForMainFrame`、响应头），在 `onNavigationResponse` 之前，与 Apple 实现同一时机。上游只声明了
  这个事件，没有调用点。
- 仍没有调用点的事件列在守卫 `fushi/test/build/linux_webview_unsent_events_guard_test.dart`，只减不增。
- 实机测试：`fushi/integration_test/linux_webview_http_error_itest.dart`。

### 滚动停下后回到整像素（BUG-7111，2027-01-02）

WebKit 2.52 起合成层按小数位置摆放已画好的图块，页面只读得到整数位置，滚动停在小数上整页文字就发虚。

- `plugin_scripts_js/scroll_rest_alignment_js.h`（只依赖标准库，`fushi/linux/lookup_card` 也用它）：`scrollend`
  时把整数位置重新交给合成层。
- `in_app_webview.cc` `PrepareAndAddUserScripts`：在「关掉 JS 桥就提前返回」之前装，所有 frame。
- 清理条件：随包与发行版的 WebKit 停下时重新取整，用 `tool/reader_pitch_headless/webkitgtk_scroll_rest_probe.py`
  判断（退出码 77 = 不带脚本也不糊）。
- 测试：`fushi/test/build/linux_webview_scroll_rest_alignment_test.dart`。

## 升级

上游发正式版且本仓整体升到 `flutter_inappwebview` 6.2+ / 接口 1.4 时，删掉本目录，改回
pub.dev 依赖，但**保留薄注册层的做法**（或确认上游已改成可选加载），否则 Ubuntu 用户
又会回到「缺 WPE 就整个 app 起不来」。
