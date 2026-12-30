## BUG-6912 · 没开推理却提示「请把推理改为默认」
- **报告**：2026-12-30（用户：反馈 znCfif_38K）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/ai/ai_chat_client.dart:1557`（修复前的 `classifyAiHttpFailure`）只要 400 / 422 的正文提到 `reasoning_effort` / `output_config` 就归成「不支持推理档位」，不知道这次请求发没发过这个字段；推理为「默认」时根本不发。服务端点名它可以是别的原因，例如模型自带推理、在该接口上不能与工具同用。
- **[x] ① 已修复** — 归类时必须传入这次请求带没带推理设置（`classifyAiHttpFailure` 的必填参数 `sentReasoning`，与载荷构造同一判据 `effectiveReasoningEffort`）：带了才报 `reasoning_unsupported`，没带报新短码 `reasoning_conflict`，文案说明改推理设置没用、换模型。推理「关闭」在 DeepSeek 官方端点上发的是 `thinking: disabled`，也算带了。流式、流内错误、非流式三个调用点都接上。
  同类机制：失败短码改由 `packages/fushi_engine/lib/ai/ai_failure_code.dart` 的 `AiFailureCode` 统一登记，停不停批（`stopsBatch`）是必填参数，界面文案 `aiFailureText` 对它穷举；漏了任一项编译不过。`reasoning_conflict` 登记为停批，批量整理不再对每个条目重发注定被拒的请求。顺带补上原先没有通用文案的 `cancelled` 与 `reply_incomplete`（有声书转录校对失败时会把后者原样显示）。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/ai/ai_reasoning_effort_test.dart`「没发推理字段却被点名 → reasoning_conflict」：HTTP 400 与流内错误 × 推理默认 / 低、推理「关闭」、两种拒绝都停批；`packages/fushi_engine/test/ai/ai_failure_code_registry_test.dart`：扫源码，抛出没登记的短码即红；`fushi/test/settings/ai_provider_settings_test.dart`「短码→界面文案的映射不漏项」改为遍历整个登记表。
- **备注**：反馈没说是哪家提供商、哪个模型，这里只改对了提示；要让那个模型真正可用，得等用户补充后在请求适配层处理。短码不带服务端原文是既有约定，未改。
