## BUG-5637 · 词典仓库「就绪了没有」是没标记的第二个装载状态来源，读成值给默认值
- **报告**：2026-11-30（架构重构 prefs-core 第五轮盘点 `@loadState` 来源时发现）
- **真实性**：✅ 同类形态（未验证生产可达性）。根因：`fushi/lib/src/models/app_model.dart` 的 `_dictionaryRepoReady` / `isDictionaryRepoReady`（`dictRepo` 是 late 字段，本代库会话先于它打开）被读成值约 20 处，其中有「没就绪给空 / 默认」的写法：`app_model.dart` `filters ?? (_dictionaryRepoReady ? dictRepo.lookupFilters : null)`、`installedDictionarySourceLanguages`、`remoteLookupEnabled`（`_dictionaryRepoReady && …`）、`popup_settings_injection.dart` `_resolveDictionaryFontInputs` 的 `isDictionaryRepoReady ? dictionaries : null`、`floating_dict_page.dart` 的 `dictionaryDisplayNames`。它不是偏好缓存，但同属「应用装载状态每被读成一个值就是一个分支点」这一类；`fushi_preferences_via_prefs_core` 的 ready-check 只认带 `@loadState` 的来源，它没标记，所以一处都不计。
- **[ ] ① 未修复** —
- **[ ] ② 未加自动化测试** —
- **备注**：根本方案与 `isDatabaseReady` 同一机制：给 `_dictionaryRepoReady` / `isDictionaryRepoReady` 打 `@loadState`；「没就绪给默认」的读取删掉，改成词典仓库与本代库会话同时建好（或读了就抛、等就绪），真属生命周期门的（关库前 flush、重建期间不发查词）逐处进 lint 账本写生产理由。没放进 prefs-core 这一轮：要逐个确认 20 处在初始化早期 / 换库重建窗口里的时序。
