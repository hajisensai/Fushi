## BUG-6447 · 设置页切换详情时跳转条弹出又收起
- **报告**：2026-12-24（用户：朗读声音页切换声音，顶部「外部服务 / 在线服务」突然弹出然后又收起）
- **真实性**：✅ 真 bug。右侧详情用 `AnimatedSwitcher` 换（`fushi/lib/src/media/audiobook/tts/tts_voice_list_layout.dart:735`），淡出的旧详情还挂在树上；`SettingsSectionSpy._recomputeOrder`（`fushi/lib/src/utils/components/settings_section_anchor.dart`）只看「已挂载」，新旧两份的分组同时在册、凑满 2 个，跳转条出现，旧详情卸载后又收起。
- **[x] ① 已修复** — 分组登记处自己认出退场中的内容（祖先里有倒放的过渡，到 `SettingsSectionSpyScope` 为止）并不计入，所有设置页的切换过渡一并覆盖，调用点不用配合。
- **[x] ② 已加自动化测试** — `fushi/test/settings/settings_section_jump_bar_switch_test.dart`（逐帧断言不出现；新内容有多组时只列新内容的）。
- **备注**：
