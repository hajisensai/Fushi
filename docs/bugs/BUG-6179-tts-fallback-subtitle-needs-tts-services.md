## BUG-6179 · 设置「兜底声音」副标题要等 TtsServices 建好才显示生效值，全新安装英语查词下看不到「系统语音」
- **报告**：2026-12-15（PR #5244 合并前真 app 复测发现）
- **真实性**：✅ 真 bug。全新安装、英语查词语言下查词 ♪ 已经经系统语音出声，打开 设置 › 制卡 ›「兜底声音」副标题却只有静态说明
  「找不到单词音频时用哪个声音合成」，看不到生效值「系统语音」。根因 `fushi/lib/src/settings/settings_schema_models.dart:337`
  （修复前）：`subtitleBuilder` 先读 `TtsServices.existing`，为 null 就整行回落静态说明；而查词的系统语音兜底只用偏好与
  `TtsChannel`，不会建 `TtsServices`（只有选朗读声音预设时才经 `voices()` 建它），所以 PR #5244 新增的「副标题显示生效值」
  在最常见的路径上根本不生效。
- **[x] ① 已修复** — 副标题从 `SettingsContext.prefs`（本页其它行同一入口）读选择与查词语言；只有「朗读声音预设」要从
  `TtsServices` 的预设库取名字，服务没建时仅这一种回落静态说明。
- **[x] ② 已加自动化测试** — `fushi/test/settings/tts_fallback_voice_subtitle_test.dart`（TtsServices 从未创建的进程里求值生产
  设置项副标题：英语没设过 → 系统语音、无补充行；日语没设过 → 系统语音 + 查词不兜底说明；手动「不使用」→ 不使用，且不顺手建服务）。
  真 app：`fushi/integration_test/en_lookup_tts_fallback_verify_itest.dart` 焦点驱动打开该行读文案。
- **备注**：与 BUG-6176 / BUG-6177 同一轮复测发现。修复后真 app 复测（Windows 离屏 runner，`en_lookup_tts_fallback_verify_itest.dart`）退出码 0、`+1: All tests passed!`；证据 `D:\fushi-wt\verify-evidence\pr5244-en-audio-20261215\`（`tts-fallback.json`、`screenshots/`、合成出的 `tts_term_audio.wav`）。
