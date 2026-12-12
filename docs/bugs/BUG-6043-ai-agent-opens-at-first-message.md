## BUG-6043 · ai-agent-opens-at-first-message
- **报告**：2026-12-11（用户反馈 NFZjAuqxza：快捷键呼出 AI 助手总停在第一条消息，要手动拖到最新）
- **真实性**：✅ 真 bug。根因 `fushi/lib/src/pages/implementations/ai_agent_page.dart` `initState`：只有 `_onChanged` 会滚到末尾，首次构建的 `ListView` 偏移为 0，带着历史打开时停在第一条。
- **[x] ① 已修复** — 首帧后 `_jumpToLatest()` 直接跳到 `maxScrollExtent`（不动画）。同类排查：texthooker、视频获取页已各自在打开时跳到末尾，无同类缺口。
- **[x] ② 已加自动化测试** — `fushi/test/pages/ai_agent_opens_at_latest_test.dart`（40 条历史，打开后最新一条可见、第一条不在；撤掉修复会红）。
- **备注**：
