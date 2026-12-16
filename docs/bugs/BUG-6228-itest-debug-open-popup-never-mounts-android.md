## BUG-6228 · itest-debug-open-popup-never-mounts-android
- **报告**：2026-12-16（PR #5330 真机复测：小米 Pad 5，`flutter build apk --debug -t <itest>` 后用 adb 安装并启动）
- **真实性**：✅ 测试设施的问题。`HomeDictionarySearchDebug.debugOpenPopup`（`fushi/lib/src/pages/implementations/home_dictionary_page.dart:2059`）在真机上返回 matches>0，查词历史也写进去了，但浮卡始终没出现在屏幕上。`debugEvaluateTopPopup` 在 20 秒内一直返回 null（`_popup.lastVisibleIndex < 0`，或者 WebView state 为 null）。
  - 现有的 `integration_test/popup_inplace_navigation_itest.dart:55` 也停在同一步，它的代码这个分支没有动过。新加的 `integration_test/popup_keyboard_avoidance_itest.dart:61` 也一样。
  - 同一台设备、同一份代码的普通 debug 包里，手动点释义里的词，浮卡能正常打开；用户路径没有问题，只是测试钩子这条路不通。
- **[ ] ① 未修复** — 待查：测试绑定下 `_pushNestedPopup(reuseWarmSlot: true)` 的热槽翻出（`markPendingReveal` / `revealRendered` / failsafe）为什么没把热槽层挂上、也没翻出可见。
- **[ ] ② 未加自动化测试** — 修好后让上面两个 itest 在真机上跑通即可。
- **备注**：`popup_keyboard_avoidance_itest.dart` 本身已经修正为忽略 ruby 振假名后再比对词头（以前比对的是「足あし」）。
