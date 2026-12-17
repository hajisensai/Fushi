## BUG-6228 · itest-debug-open-popup-never-mounts-android
- **报告**：2026-12-16（PR #5330 真机复测：小米 Pad 5，`flutter build apk --debug -t <itest>` 后用 adb 安装并启动）
- **真实性**：✅ 测试设施的问题。`HomeDictionarySearchDebug.debugOpenPopup`（`fushi/lib/src/pages/implementations/home_dictionary_page.dart:2059`）在真机上返回 matches>0，查词历史也写进去了，但浮卡始终没出现在屏幕上。`debugEvaluateTopPopup` 在 20 秒内一直返回 null（`_popup.lastVisibleIndex < 0`，或者 WebView state 为 null）。
  - 现有的 `integration_test/popup_inplace_navigation_itest.dart:55` 也停在同一步，它的代码这个分支没有动过。新加的 `integration_test/popup_keyboard_avoidance_itest.dart:61` 也一样。
  - 同一台设备、同一份代码的普通 debug 包里，手动点释义里的词，浮卡能正常打开；用户路径没有问题，只是测试钩子这条路不通。
- **根因**：钩子的前提没写也没查。首页浮卡层由结果区 build 的帧后回调 `_syncPopupOverlay`（`fushi/lib/src/pages/implementations/home_dictionary_page.dart:2119`）挂到根 Overlay，`SharedLookupPopupHost.sync` 只在结果区在场时插入浮层。两个 itest 冷启动后没先查词就调 `debugOpenPopup`：查词照跑、`_popup` 状态里有了可见层，但没有结果区，浮层永远挂不上，`debugEvaluateTopPopup` 一直拿不到 WebView。用户路径一定先有结果区（词是从结果里点的），所以只有钩子这条路不通。和热槽翻出无关。
- **[x] ① 已修复** — `debugOpenPopup`（`home_dictionary_page.dart:2060`）开头检查结果区前提（有活跃查询且有结果），不满足就抛 `StateError`，不再静默返回一个永远看不见的浮卡；接口文档写明「先 `debugSearch`」。两个 itest（`popup_inplace_navigation_itest.dart`、`popup_keyboard_avoidance_itest.dart`）在开浮卡前先 `debugSearch('足')` 并等查询结束。
- **[x] ② 已加自动化测试** — 两个 itest 在小米 Pad 5 真机上跑通（`flutter build apk --debug -t <itest>` 后用 adb 安装并启动）：`00:59 +2: All tests passed!`。`test/pages/dictionary_popup_orphan_close_test.dart` 走 `debugSearch` 再 `debugOpenPopup`，覆盖新前提不误伤正常用法。
- **备注**：`popup_keyboard_avoidance_itest.dart` 本身已经修正为忽略 ruby 振假名后再比对词头（以前比对的是「足あし」）。
