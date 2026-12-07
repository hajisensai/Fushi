## BUG-5972 · 覆盖窗制卡用例夹具没装载偏好 + 卡还在判据守卫查旧写法（mine_failure_exactly_once 既有红）
- **报告**：2026-12-08（集成 PR 的 local_gate 被 develop 既有红挡住：`fushi/test/anki/mine_failure_exactly_once_test.dart`）
- **真实性**：✅ 真红，但是测试侧缺陷，产品无时序缺陷（见下「分型」）
- **[x] ① 已修复** — 夹具 `fushi/test/helpers/mining_app_model.dart` 的 `appModelMiningTo` 按生产时序接好偏好；守卫改用 `test/helpers/dart_decl_ast.dart` 按语法树认单一判据 `mineOriginOnScreen`
- **[x] ② 已加自动化测试** — 就是这条用例本身（覆盖窗组 3 条 + 接线守卫 1 条恢复为绿）
- **备注**：与产品代码无关，不改 `lib/`。

### 两处红与引入提交

1. 「app 外覆盖窗」组 3 条（mineEntry ×2、updateEntry ×1）在
   `lib/src/lookup/overlay_bridge_handlers.dart` `_handleMineBridge` / `_handleUpdateBridge`
   读 `model?.prefsRepo.miningAudioFormat` 时抛 `PrefsNotLoadedError`（偏好还没装载）。
   - 26f8933717（句子音频格式）起 `_mineEntry` / `_updateEntry` 无条件读偏好：那时在 try 里，
     夹具没装载偏好 → 被 catch 成 `card_export_failed`，期望的 `anki_error_all_fields_empty` 对不上；
   - 09707225aa 把这次读挪到 try 之前（ready-check），于是直接抛出、桥不回包。
2. 接线守卫还在 `contains('() => origin == _activeRoute && …')`，51113bf81c（gal 台词浮窗
   后台写卡失败提示）已把判据收成 `GlobalLookupController.mineOriginOnScreen`，`_mineOriginProbe`
   只委托它。

### 分型：夹具问题，不是产品时序缺陷

- `AppModel._prefsRepo` 只在 `_adoptLoadedPrefs` 赋值、从不清空（换库窗口里读到的是上一代
  已装载的值），所以「偏好未装载」只可能发生在首次 `initialise()` 完成之前；
- 覆盖窗桥唯一的生产入口是 `GlobalLookupController`（`global_lookup_controller.dart` 里转交
  `maybeHandleOverlayDeferredBridge`），它在 `startDesktopLookupSurfaces` 里 `start`；
  `main.dart` 先 `await appModel.initialise()`，首帧后才调 `startDesktopLookupSurfaces`
  （同一函数里 `restoreDesktopCrossAppAudio` 也直接读 `prefsRepo`）。覆盖窗起来之前收不到
  任何桥消息，handler 读到的偏好必已装载；
- 夹具 `appModelMiningTo` 只注入了制卡仓库，没接偏好，与它注释里「接线与 main.dart 同形」不符。

### 修复

- `appModelMiningTo` 接只读出厂值偏好 `fixedTestPrefs()`（三个使用它的覆盖窗用例共用）；
- 守卫按语法树取：控制器里那一处 `maybeHandleOverlayDeferredBridge(...)` 的
  `isOriginOnScreen:` 是 `_mineOriginProbe(GlobalLookupChannel.currentRoute)`，`_mineOriginProbe`
  的箭头体是 `() => mineOriginOnScreen(origin)`，`mineOriginOnScreen` 的箭头体是
  `origin == _activeRoute && GlobalLookupChannel.isRouteValid(origin)`。注释里的同名文本不算。
