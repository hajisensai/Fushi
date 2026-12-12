## BUG-5632 · galgame 台词浮窗控制器未启动时偏好读写退回默认值 / 静默丢弃
- **报告**：2026-11-30（架构重构 prefs-core 第四轮复审盘点「宿主缺席退回默认值」同类时发现）
- **真实性**：✅ 同类形态（未验证生产可达性）。根因：`fushi/lib/src/lookup/gal_hook_text_overlay_controller.dart` 的 `_readPreference`（`_appModel?.prefsRepo.getPref(...) ?? fallback`）、`_writeAttachedPreference`（`await _appModel?.prefsRepo.setPref(...)`）、`_readFontSizePreference`（`model?.prefsRepo.getPref(...)`）——控制器没 `start()`（`_appModel` 为 null）时读给出厂默认值、写静默丢弃，与 BUG-207 同一类（拿默认值冒充用户设置）。`_appModel` 是控制器自己的「启动了没有」状态，不是 `AppModel` 的装载状态，`fushi_preferences_via_prefs_core` 的 ready-check 管不到（规则文档写明了边界）。
- **[ ] ① 未修复** —
- **[ ] ② 未加自动化测试** —
- **备注**：根本方案：偏好来源与浮窗启动解耦——控制器构造时就拿到偏好入口（与台词 TTS 设置的 `_ttsPrefs` 同一做法：设置页 / 启动链在初始化完成后接上），`_readPreference` / `_writeAttachedPreference` 直接读写它（没接就抛），删掉 `?.` / `??` 退回；测试经 `_preferenceReader` / `_preferenceWriter` 注入。要逐个确认 `preferenceReader` 闭包（第 318 行）与 `_readPreference` 的 20 余处调用在生产上的时序。
