## BUG-7034 · 开过词典翻阅后退出 / 换库，抛「词典仓库还没建」未捕获异常
- **报告**：2026-12-30（整理应用内反馈 8juu5pEfns、Y6Gl8ngS7G 的日志时发现；两台 Windows，3.4.2-debug.40390）
- **真实性**：✅ 真 bug，3.4.2 之后引入。`fushi/lib/src/models/dictionary_repository.dart` `dispose()` 清空缓存后调 `_dictionariesChanged()`，把「这一代库关了」当成「词典变了」经进程级 `dictionariesRevision` 广播出去。词典翻阅（12 月加入）的 `DictBrowseSession` 监听它，在微任务里 `refresh()` → `AppModel.lookupSelection` → `dictRepo`，而此刻这一代的仓库已经没有了，抛 `PrefsNotLoadedError` 进 `UncaughtZone`。
- **[x] ① 已修复** — `dispose()` 只作废派生的查词快照，不再报修订号；下一代装载时 `_applyMetadataRows` 会报，监听者在仓库可用之后才重读。
- **[x] ② 已加自动化测试** — `fushi/test/models/dictionary_repository_test.dart`「关库销毁仓库不报词典变更，重开后装载才报」。
- **备注**：只是一条未捕获异常，不会让进程退出；这两条反馈的闪退本身是另外的原因（Y6Gl8ngS7G 见 BUG-6396，8juu5pEfns 见 BUG-4076）。同一份 Y6Gl8ngS7G 日志里还有关库后查词弹窗重建时读 `MediaSource` 偏好抛错（`dictionary_page_mixin.dart` `_buildNestedPopupLayerFor`），触发重建的来源没有定位，本条没有处理。
