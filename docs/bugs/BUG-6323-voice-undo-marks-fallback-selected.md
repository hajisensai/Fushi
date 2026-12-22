## BUG-6323 · 撤销默认声音后，自动回落的声音变成用户手选
- **报告**：2026-12-22（#5376 审查报告第 6260 条；修复取自 #5421）
- **真实性**：✅ 真 bug。`fushi/lib/src/ops/op_descriptions_settings_more.dart` 里 `settings.voice.activate` 与 `settings.voice.add` 的撤销都用 `setActivePresetId` 的默认参数 `selected: true` 写回原声音。原来是自动回落的声音，撤销后就成了手选，此后不再按作品语言换默认声音。
- **[x] ① 已修复** — `setActivePresetId` 的 `selected` 改为必填，写错在编译期就能看到；撤销记录同时存「是否手选」，经 `restoreActiveSelection` 成对还原。
- **[x] ② 已加自动化测试** — `fushi/test/ops/op_undo_data_settings_test.dart`、`packages/fushi_engine/test/tts/tts_voice_preset_test.dart`。
- **备注**：升级前留下的撤销记录没有这一项，判断不了原来是不是手选，撤销时会拒绝并保留现值。
