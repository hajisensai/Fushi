## BUG-6478 · AI 助手能悄悄换掉朗读引擎合成时启动的程序
- **报告**：2026-12-25（合并审查 PR #5782 时按同类盘点发现，与 BUG-6457 同一机制）
- **真实性**：✅ 真 bug（沿代码核实）。`settings.voice.add` / `settings.voice.update` 不要求确认，`fushi/lib/src/ops/ctl_settings_wire.dart` `applyCtlTtsParams` 把任何非凭据参数原样写进声音预设；VOICEPEAK 的 `executable`（`packages/fushi_engine/lib/tts/providers/voicepeak_tts_provider.dart`）就是合成时启动的程序，写完之后朗读一句就会跑它。引擎参数没有办法声明「值会被执行」，所以漏了也不会有东西变红。
- **[x] ① 已修复** — `TtsParamSpec` 加 `execTarget` 声明，VOICEPEAK 的程序位置标上；`applyCtlTtsParams` 对 AI 发起的调用拒绝写（含清空）这类参数，用户经命令行 / 设置页照常；引擎清单里标成 `userOnly`。
- **[x] ② 已加自动化测试** — `fushi/test/ops/ctl_settings_routes_test.dart`（AI 写不进、用户照常）、`fushi/test/settings/settings_exec_target_guard_test.dart`（引擎新增自由文本参数必须标 `execTarget` 或逐项核对过）。
