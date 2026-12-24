## BUG-6432 · 窄屏查词页搜索框太窄，看不到自己输入了什么
- **报告**：2026-12-23（用户：「窄屏搜索栏没法看输入了什么」）
- **真实性**：✅ 真 bug。`home_dictionary_page.dart` 的 `_buildSearchHeader` 在窄屏把「翻阅 ↗」文字钮、词典管理、清空历史与输入框排在同一行，输入框只剩几十 dp。
- **[x] ① 已修复** — 窄屏已输入内容时收起词典管理、清空历史与搜索框自带的输入辅助钮（粘贴 / 屏幕键盘，`FushiSearchField.hideAssistWhenFilled`），清空输入即恢复；「翻阅」改图标钮，文字进 tooltip，移动端软键盘弹出时由「收起键盘」顶替它的位置。
- **[x] ② 已加自动化测试** — `fushi/test/pages/dict_browse/home_dictionary_browse_mode_test.dart`「窄屏：输入了内容后输入框占这一行一半以上，清空后收起的按钮回来」。
- **备注**：
