## BUG-7050 · 切到音量上限更低的配置，用户存的音量被压低且不恢复
- **报告**：2027-01-01（开发者复核登记，反馈 9R-7CzDThe）
- **真实性**：✅ 真 bug（根因 `fushi/lib/src/media/video/video_player_controller.dart` 的 `applyMpvConfig` 与 `fushi/lib/src/pages/implementations/video_fushi_page.dart` 的 `_applyPlayerRenderPrefs`：音量目标只有一个字段，既是「用户想要的」又是「收进上限之后的」，上限一低就改写前者并存盘；上限低时开片也会这样收）
- **[x] ① 已修复** — 播放器只存想要的音量 `wantedVolume`，实际音量由它和当前上限派生；读取、存盘都用想要的音量，上限调回来自动恢复。上限压着时在顶上再按音量加不算改动，用户自己调低才算
- **[x] ② 已加自动化测试** — `fushi/test/media/video/video_player_controller_test.dart`、`fushi/test/pages/video_playback_choice_persist_test.dart`
- **备注**：
