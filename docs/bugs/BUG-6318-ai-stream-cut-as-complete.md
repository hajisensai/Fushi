## BUG-6318 · AI 流式应答没写完就结束，被当成完整结果
- **报告**：2026-12-22（#5376 审查报告第 6247 条；修复思路取自 #5421）
- **真实性**：✅ 代码缺口属实。`packages/fushi_engine/lib/ai/ai_chat_client.dart` 的 `_readStreamed` 在流干净结束时直接交出 `accumulator.finish()`，不看有没有收到结束标记。代理或网关在上游掉线后照常收尾时，半截正文被当成完整答案；Anthropic 的 `tool_use` 没等到 `content_block_stop` 时，参数停在起始块自带的空 `{}`，会当成无参调用执行。没有拿到线上断流的实录。
- **[x] ① 已修复** — 各家拼装器如实报告收尾状态（`AiWireStreamEnd`）。工具参数停在半截、内容块没关或最后一个事件断在中间，一律按传输失败重试。只是缺结束标记时，看这个来源（协议 + 地址 + 模型）以前发没发过：发过的才判断流；从来不发 `finish_reason` / `[DONE]` 的服务商照旧正常返回。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/ai/ai_chat_streaming_wire_test.dart` 的「BUG-6318」组。
- **备注**：进程内第一次请求某个来源、正文又恰好断在两个事件之间时，没有依据区分「断了」与「它不发标记」，仍按完整返回，停止原因为空。`ai_text_completer` 对「没有停止原因」的保守处理因此保留。整份 JSON（非 SSE）断在中间时解不开，照旧报 `bad_response`。
