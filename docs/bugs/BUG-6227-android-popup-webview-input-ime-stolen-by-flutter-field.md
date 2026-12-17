## BUG-6227 · android-popup-webview-input-ime-stolen-by-flutter-field
- **报告**：2026-12-16（PR #5330 真机复测：小米 Pad 5，Android WebView 155，debug 包）
- **真实性**：✅ 真 bug，已在真机上复现。复现步骤：
  1. 首页「查词」页搜「足」。
  2. 点释义里的词，开出查词浮卡。
  3. 用卡内「总目录 › 在内容中搜索…」打开内容内搜索（或者直接点搜索输入框）。软键盘会弹出来，浮卡的键盘避让也正常。
  4. 打字（`adb shell input text line`）：字符没有进浮卡 WebView 里的 `.fushi-find-input`，而是进了首页 Flutter 搜索框（变成「足line」）。首页随即按新词重查，浮卡被关掉。

  说明软键盘的输入连接（Android `InputConnection`）始终连在 FlutterView 的 `TextInputPlugin` 上，没有交给浮卡 WebView。
  - **根因**：`flutter_inappwebview_android` 建平台视图时没把 `onFocus` 传给 `PlatformViewsService.initExpensiveAndroidView` / `initSurfaceAndroidView`（`third_party/flutter_inappwebview_android/lib/src/in_app_webview/in_app_webview.dart:348`，上游如此）。WebView 拿到原生焦点时引擎照常发 `viewFocused`，但框架里没有登记回调，`PlatformViewLink` 的焦点节点永远不请求焦点：Flutter 焦点一直停在首页搜索框上，它保有 TextInput client，软键盘的输入连接也就一直连在 FlutterView 上，网页里虽然显示了光标，打的字却进了 Flutter 搜索框。真机证据：打字时 CDP 读到浮卡文档 `hasFocus()=true`、`activeElement=.fushi-find-input`，而 `dumpsys input_method` 的输入连接属于 Flutter 的编辑器；硬件键（`input keyevent`）同样落进首页搜索框。之前怀疑的「被动修复把焦点还给搜索框」不成立：Flutter 焦点根本没离开过搜索框。
  - 这是一类问题：所有 Android 上的 inappwebview（浮卡、查词结果区、浏览器、阅读器等）都受影响，只要宿主有持焦的 Flutter 文本框，点进网页输入框打字就会落到那个文本框。
- **[x] ① 已修复** — fork 把 `onFocus: () => params.onFocusChanged(true)` 传给两种合成模式（`PATCHES.md`「Platform view focus」），走的就是 Flutter 自带 `AndroidView` 的那条路：平台视图拿到 Flutter 焦点，原先的文本框失焦，`PlatformViewLink` 调 `TextInput.setPlatformViewClient` 把输入法交给 WebView。修在 fork 这一层，所有 WebView 一起修好，不在浮卡里另做焦点交接。被动修复不会收回：平台视图节点可聚焦、不跳过遍历、在当前路由里，`FushiFocusController._isUsablePrimary` 认它是合法焦点。
  - 行为变化：首页查词页搜索框持焦时点结果区 / 浮卡里的网页，搜索框会失焦（软键盘不再停在 Flutter 搜索框上），这是 Android 上点进网页的正常行为。
- **[x] ② 已加自动化测试** —
  - `fushi/test/webview/android_webview_platform_view_focus_test.dart`：用真实的 `AndroidInAppWebViewWidget` 建平台视图（HC 和 TLHC 各一遍），先让 Flutter 文本框持焦，再模拟引擎发 `viewFocused`，断言文本框失焦、平台视图拿到焦点、框架发了 `TextInput.setPlatformViewClient`。
  - 真机复测原路径（小米 Pad 5，debug 包）：首页搜索框持焦（有光标和软键盘）→ 点释义里的词开浮卡 → 总目录 ›「在内容中搜索」→ 用软键盘打 l-i-n、再用 `input text` / `input keyevent` 打字：字全部进了浮卡搜索框（CDP 读到 `value="Line1"`），首页搜索框仍是「足」，浮卡没被关掉。截图 `fushi/build/popup_toc_shots/android/bug6227_typing_into_popup_find.png`（左：搜索框持焦；中：搜索条打开、键盘弹起；右：打字后）。
  - `popup_keyboard_avoidance_itest.dart` 断言 Flutter 主焦点在浮卡平台视图上（见 BUG-6225），真机通过。
- **备注**：证据截图在实现机器的 `fushi/build/popup_toc_shots/android/keyboard_avoid_sequence.png`（第 3 格：字符进了首页搜索框）。键盘避让本身（卡片上移、收矮、收起后还原）在同一台设备上验证正常，见 `keyboard_avoid_roundtrip.png`。
