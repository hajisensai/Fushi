## BUG-6227 · android-popup-webview-input-ime-stolen-by-flutter-field
- **报告**：2026-12-16（PR #5330 真机复测：小米 Pad 5，Android WebView 155，debug 包）
- **真实性**：✅ 真 bug，已在真机上复现。复现步骤：
  1. 首页「查词」页搜「足」。
  2. 点释义里的词，开出查词浮卡。
  3. 用卡内「总目录 › 在内容中搜索…」打开内容内搜索（或者直接点搜索输入框）。软键盘会弹出来，浮卡的键盘避让也正常。
  4. 打字（`adb shell input text line`）：字符没有进浮卡 WebView 里的 `.fushi-find-input`，而是进了首页 Flutter 搜索框（变成「足line」）。首页随即按新词重查，浮卡被关掉。

  说明软键盘的输入连接（Android `InputConnection`）始终连在 FlutterView 的 `TextInputPlugin` 上，没有交给浮卡 WebView。
  - **根因待定位（未证实的假设）**：首页搜索框持有 Flutter 焦点。用户点浮卡里的 WebView 时，平台视图的焦点要么没把 Flutter 焦点从 `EditableText` 移走，要么移走后又被 `FushiFocusController.ensureFocus` 的被动修复（`fushi/lib/src/focus/fushi_focus_controller.dart:561`）还给了搜索框（`home_dictionary_page.dart:356` 的注释写到 unfocus 会被修复回去）。搜索框重新持焦就重开 TextInput 连接，把输入连接抢了回去。
  - 同一类问题：浮卡里所有可编辑元素（句子编辑框、内容内搜索框）都受影响；宿主页面上有持焦 Flutter 文本框的地方都会出现（首页查词页可以稳定复现）。阅读器页面没有持焦的文本框，没有验证。
- **[ ] ① 未修复** — 根本方向：按焦点所有权模型（`docs/agent/focus-ownership.md`），把「浮卡 WebView 里的可编辑元素持焦」做成正式的焦点所有者。可编辑元素 focusin 时，经桥告诉 Dart，由弹窗层把 Flutter 焦点交给浮卡平台视图的焦点节点，并关掉宿主的 TextInput 连接，期间被动修复不收回焦点；focusout 或浮卡关闭时再归还。要先在真机上加日志确认是哪一环把焦点拿回去的，再动手。
- **[ ] ② 未加自动化测试** — 真机集成测试：首页搜索框持焦 → 开浮卡 → 聚焦浮卡内搜索框 → 输入字符，断言字符落在 WebView 输入框里、首页查询不变、浮卡仍在。
- **备注**：证据截图在实现机器的 `fushi/build/popup_toc_shots/android/keyboard_avoid_sequence.png`（第 3 格：字符进了首页搜索框）。键盘避让本身（卡片上移、收矮、收起后还原）在同一台设备上验证正常，见 `keyboard_avoid_roundtrip.png`。
