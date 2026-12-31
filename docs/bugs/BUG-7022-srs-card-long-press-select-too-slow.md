## BUG-7022 · 复习卡里的词典释义长按选不了字（安卓要按住近一秒）
- **报告**：2026-12-27（应用内反馈 NOHiAfmVUx，Android 3.4.2-debug.40343，OnePlus CPH2747；拍板台补充：同一个词在查词弹窗里能选）
- **真实性**：✅ 代码里确认的缺陷；与现场是同一件事属推断，没有真机复现。
  - 复习卡面的 `InAppWebView` 认领长按用的是裸 `LongPressGestureRecognizer()`（修前 `fushi/lib/src/pages/implementations/srs/srs_card_face.dart:469`），时限是 Flutter 默认的 500ms。Android 平台视图赢下手势竞技场之前，按下事件只缓存在 Flutter 里（`_PlatformViewGestureRecognizer._cacheEvent`），网页一个事件也收不到；认领后才补发，网页自己的长按计时从那时才开始。所以要按住 500ms + 系统长按时限（约 400～500ms），将近一秒。中途松手被网页当成点按（弹查词），中途挪动手指被当成拖动。
  - 查词弹窗是同一条链路、只是时限 250ms：BUG-536 当时只改了弹窗那一处，后来 BUG-3982 给复习卡补识别器时又写了一份裸的。弹窗能选、复习卡不能选，两边触摸链路上的差别就是这一处。
  - 反馈日志里提交前几秒有一次按住 1191ms、只移动 38 像素的操作，与「按住再拖着选、没选上」相符。
  - 已排除：卡面样式没有对释义设 `user-select:none`（只有模糊的例句翻译有）；页内脚本的触摸监听全是 passive、不拦 `contextmenu`；页内长按手势落在字上时不触发（`srs_card_lookup.dart` `hitsText`）。
- **[x] ① 已修复** — 正文 WebView 的手势认领收成一份 `fushi/lib/src/webview/webview_content_gestures.dart` `webViewContentGestureRecognizers`，弹窗与复习卡面都从它取，时限统一 250ms，不再各写各的。
- **[x] ② 已加自动化测试** — `fushi/test/webview/webview_content_gestures_test.dart`：在真实的平台视图渲染对象上，按住到时限网页就收到按下、祖先的长按与滚动不抢；一按下就划仍归外层滚动；守卫 `lib/` 里不许再有别处自己拼识别器。
- **备注**：没有 Android 真机，选区手柄与系统菜单没看过。代价：在释义上停住 250ms（原 500ms）以上再划，外层不会跟着滚。
