## BUG-6058 · 疑似：compactAgentHistory 剥掉工具循环最后一条 assistant 消息的思考块
- **报告**：2026-12-12（post-merge 汇总，集成 PR #5136 合并后登记）
- **真实性**：❓ 疑似（未做 API 实测）。packages/fushi_engine/lib/ai/agent/agent_session.dart:682-689：超预算时对 history 里全部 assistant 消息调 withoutProviderContent()（ai_chat_wire_types.dart:272），包括最后一条带 tool_use、其 tool_result 刚追加的那条；调用点 :1324 在 _runTurn 每次发请求前。Anthropic 扩展思考 + 工具调用的要求是：工具循环中最后一条 assistant 回合的 thinking / redacted_thinking 块必须原样回传，否则可能 400（Expected thinking or redacted_thinking）。类注释（:677-681）认为「整段不回放是协议允许的形状」，只对较早回合成立。修法方向：保留最后一条 assistant 回合（及其之后）的块，只对其之前的回合去块 / 压缩；若被压缩改写的是其前缀导致签名失效，则该轮应关闭思考档位而不是发无块的请求。需要 Anthropic 实测确认。
- **[ ] ① 未修复** — 根因修法见备注
- **[ ] ② 未加自动化测试** — 见备注
- **备注**：测试：agent_session 层加「超预算 + 末条 assistant 带思考块」用例，断言该条 providerContent 保留。
