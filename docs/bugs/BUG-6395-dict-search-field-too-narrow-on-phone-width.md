## BUG-6395 · 窄屏查词页搜索框太窄，看不到自己输入了什么
- **报告**：2026-12-23（用户：「窄屏搜索栏没法看输入了什么」）
- **真实性**：✅ 真 bug。`home_dictionary_page.dart` 的 `_buildSearchHeader` 在窄屏把「翻阅 ↗」文字钮、词典管理、清空历史与输入框排在同一行，输入框只剩几十 dp。
- **[x] ① 已修复** — 窄屏已输入内容时收起词典管理与清空历史（清空输入即恢复）；「翻阅」改图标钮，文字进 tooltip。
- **[x] ② 已加自动化测试** — `fushi/test/pages/dict_browse/home_dictionary_browse_mode_test.dart`「窄屏：输入了内容后输入框至少占半行，清空后收起的按钮回来」。
- **备注**：
