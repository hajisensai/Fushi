## BUG-6816 · 选声音的列表划动卡、没法筛选
- **报告**：2026-12-24（用户：打开声音面板后划动很卡，很多声音没法筛选，不知道选哪个，也找不到语言）
- **真实性**：✅ 真 bug。`tts_voice_settings_page.dart` `_pickVoice` 把服务返回的全部声音（微软翻译实测 1043 个、82 种语言）交给 `showFushiChoiceDialog`，后者一次性建出所有行（`fushi_m3e_overlays.dart` `_rows` 是 `Column`），也没传搜索；同一个人的每个模型版本各占一行。
- **[x] ① 已修复** — 新的 `tts_voice_picker.dart`：先选语言、再按人挑、点一下试听、按「使用」才选定；搜索认语言名 / 地区 / 人名 / 模型，列表按需建行。声音不足 8 个仍用普通单选框。
- **[x] ② 已加自动化测试** — `fushi/test/media/audiobook/tts/tts_voice_picker_test.dart`。
- **备注**：语言 / 地区名由 `fushi/tool/gen_language_names.mjs` 从 CLDR 生成。
