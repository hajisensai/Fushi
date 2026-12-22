## BUG-6288 · AI 回复被输出上限截断时，参数残缺的工具调用照样执行
- **报告**：2026-12-22（harness-audit 审计 AI 助手代码时发现）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/ai/ai_chat_client.dart` 的 `aiChatReplyFailure` 只在「正文为空且没有工具调用」时看截断，带工具调用的截断应答直接放行；工具参数断在半截时 OpenAI 协议解析成 `{'_raw': …}`，Anthropic 在一个参数片都没到时是 `{}`，`AgentSession._runTurn` 照着执行（可撤销的写操作不经确认）。Anthropic 流里参数断在半截则在 `content_block_stop` 解析失败，报成 `bad_response`，用户看不出是输出额度用尽。
- **[x] ① 已修复** — `aiChatReplyFailure` 对「带工具调用 + 截断」返回 `output_limit`，直连三家协议与互联转发同一判据；Anthropic 流的参数改到流末解析，此时停止原因已知，截断报 `output_limit`，没截断却解不开仍报 `bad_response`。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/ai/ai_chat_output_limit_test.dart`：三家协议、Anthropic 流与互联转发，修复前 5 条红。
- **备注**：没有用真实 API 验证。截断应答里排在前面、参数完整的调用也一并不执行；这一轮停下并提示输出额度用尽。
