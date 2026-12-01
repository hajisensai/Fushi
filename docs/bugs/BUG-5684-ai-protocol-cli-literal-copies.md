## BUG-5684 · ai-protocol-cli-literal-copies
- **报告**：2026-12-01（架构审计 ai-wire-protocol-switch-scatter 收尾，PR #4720）
- **真实性**：✅ 真问题（重复真相源，未造成错误结果）。AI 协议名的 CLI / 操作目录取值仍是字面量副本：`packages/fushi_cli/lib/src/commands/settings_ai_commands.dart:102`（`allowed: ['openai', 'anthropic', 'gemini']`）、`fushi/lib/src/ops/op_descriptions_settings_more.dart:977`（`enumValues`）。真相源已收成 `AiWireProtocol.cliName` / `fromCliName`（`packages/fushi_engine/lib/ai/ai_wire_protocol.dart`），app 侧解析 `parseCtlAiProtocol` 已改用它；新增一种协议时这两处不会跟着变。
- **[ ] ① 未修复** — 根本解：`settings.ai.*` 迁到 OpSpec（`packages/fushi_cli/lib/src/ops/specs/`），取值表由 OpSpec 单点声明、CLI 与 app 都引用它；fushi_cli 不依赖 fushi_engine，所以取值表要落在两边共同依赖的包里（或 OpSpec 层），属 C1 操作目录收编范围，不在 misc-wire 流里做。
- **[ ] ② 未加自动化测试** — 迁 OpSpec 后加「OpSpec 取值 == AiWireProtocol.values.cliName」对齐守卫。
- **备注**：
