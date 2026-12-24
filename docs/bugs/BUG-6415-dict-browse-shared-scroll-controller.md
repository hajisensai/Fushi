## BUG-6415 · 宽屏词典翻阅与查词左栏共用一个滚动控制器，滚动条反复报错
- **报告**：2026-12-23（BUG-6414 的真 app 实测中发现）
- **真实性**：✅ 真 bug。Windows 真 app 打开翻阅时报「ScrollController is attached to more than one ScrollPosition」。宽屏下查词层与翻阅层同时挂着（`home_dictionary_page.dart` 的 `_DictionaryModeLayer`），tab 的主滚动控制器全平台可继承；BUG-6051 只隔开了查词层右栏，翻阅层的候选 / 索引列表（`dict_browse_widgets.dart` 三处 `ListView.builder`）仍会认领它。窄屏走 Navigator，每页自带主控制器，不受影响。
- **[x] ① 已修复** — `_DictBrowseWideViewState.build` 整层包 `PrimaryScrollController.none`。
- **[x] ② 已加自动化测试** — `fushi/test/pages/dict_browse/dict_browse_widgets_test.dart`「宽屏翻阅层不认领 tab 主滚动控制器」，去掉修复即红。
- **备注**：翻阅开关 `kDictBrowseFeatureEnabled` 关闭期间用户碰不到。
