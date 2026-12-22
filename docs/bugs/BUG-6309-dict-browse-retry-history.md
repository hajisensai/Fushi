## BUG-6309 · 词典浏览打开词条失败后重试丢了后退历史
- **报告**：2026-12-22（来源：GitHub #5376 / #5421）
- **真实性**：✅ 真 bug。`dict_browse_controller.dart` 打开失败时只记 `_failedLocation`（旧 :1004），不记这次打开原本要怎么动历史；`retryArticle` 固定用 `_History.none`（旧 :892），重试成功后被离开的那条不进后退栈。
- **[x] ① 已修复** — 失败时连同历史动作一起记（`_failedOpen`），重试沿用同一动作。
- **[x] ② 已加自动化测试** — `fushi/test/pages/dict_browse/dict_browse_controller_test.dart`（BUG-6309 两条）。
- **备注**：外部报告 #5376 里编号 6265；修法取自 #5421。未在真实设备上复测。
