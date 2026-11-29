## BUG-5625 · 卡面键盘桥 / 手势脚本把页面脚本合成的事件当成用户输入（可替用户评分、撤销）
- **报告**：2026-11-28（#4662 审查中发现）
- **真实性**：✅ 真 bug。卡片模板脚本 `window.dispatchEvent(new KeyboardEvent('keydown', {code: 'Digit1'}))` 就会被键盘桥当成按键交给复习页（评分 / 撤销 / 翻面）；合成 touch / pointer 事件同样能被手势脚本识别成横滑评分、点按翻面。根因（都没看 `isTrusted`）：
  - `fushi/lib/src/focus/webview_key_bridge.dart:246`（keydown）、`:209`（mousedown）——所有 WebView 共用的桥生成器；
  - `fushi/lib/src/pages/implementations/srs/srs_card_lookup.dart:940` 起的 touch / pointer / mousemove 监听（卡面手势与取词）；
  - `fushi/lib/src/pages/implementations/srs/srs_card_face.dart:1311`（打字答案回车交卷）、`:937`（按键取证）、`:511` / `:521`（滚轮 / 缩放转交）。
- **[x] ① 已修复** — 在源头只认可信事件：`webViewKeyBridgeScript` 的 keydown / mousedown 监听 `e.isTrusted !== true` 直接放行（不回传、不 `preventDefault`），一处改动覆盖卡面、阅读器、漫画、词典弹窗、内置浏览器所有桥；卡面手势脚本、打字答案、按键取证、滚轮转交同样只认可信事件。焦点在 WebView 里时真实按键 / 点按本来就是可信事件，行为不变。
- **[x] ② 已加自动化测试** — `fushi/test/focus/webview_key_bridge_behavior_test.js`（1b：合成按键 / 鼠标键不回传、不被吞，真实按键照常）；`fushi/test/srs/srs_card_gesture_script_test.dart`（合成横滑 / 点按 / 悬停不报手势、不取词）；`fushi/test/srs/srs_card_face_shell_test.dart`（打字答案 / 按键取证 / 滚轮：合成事件不交宿主）。
- **备注**：局限——卡片脚本与桥在同一个 JS 世界，`window.flutter_inappwebview.callHandler(...)` 对页面里任何脚本都开放，执意的脚本可以不经事件直接调 handler；这里堵的是「合成事件被当成用户输入」。直接调桥那一半需要宿主侧拿到页面伪造不了的信号（或不把评分类动作暴露成 handler），另行处理。
