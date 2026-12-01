## BUG-5684 · ai-protocol-cli-literal-copies
- **报告**：2026-12-01（架构审计 ai-wire-protocol-switch-scatter 收尾，PR #4720）
- **真实性**：✅ 真问题（重复真相源，未造成错误结果）。真相源是 `AiWireProtocol.cliName` / `fromCliName`（`packages/fushi_engine/lib/ai/ai_provider_config.dart:25` 的 `enum AiWireProtocol`），app 侧解析 `parseCtlAiProtocol` 已改用它。剩下的字面量副本只有 CLI 一处：`packages/fushi_cli/lib/src/commands/settings_ai_commands.dart:102`（`allowed: ['openai', 'anthropic', 'gemini']`）；新增一种协议时它不会跟着变。
- **[ ] ① 未修复（CLI 侧）** — app 侧操作目录 `fushi/lib/src/ops/op_descriptions_settings_more.dart` 的 `protocol.enumValues` 已改为从 `AiWireProtocol.values` 的 `cliName` 派生（PR #4720 第 1 轮返修）。CLI 侧的根本解：`settings.ai.*` 迁到 OpSpec（`packages/fushi_cli/lib/src/ops/specs/`），取值表由 OpSpec 单点声明、CLI 与 app 都引用它；fushi_cli 不依赖 fushi_engine，所以取值表要落在两边共同依赖的包里（或 OpSpec 层），属 C1 操作目录收编范围，不在 misc-wire 流里做。
- **[ ] ② 未加自动化测试** — 迁 OpSpec 后加「OpSpec 取值 == AiWireProtocol.values.cliName」对齐守卫。
- **备注**：
