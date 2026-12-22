## BUG-6312 · 歌词动画 AI 主题：回复字段类型不对或落盘失败时一直停在生成中
- **报告**：2026-12-22（来源：GitHub #5376 / #5421）
- **真实性**：✅ 真 bug。`lyric_visualizer_ai_theme_controller.dart` 只接 `AiChatFailure`（旧 :224），缓存读写（旧 :179 / :238）与回复解析抛的其他异常直接逃出去，状态停在 loading，界面一直转圈且按钮不可用；回复里 `animationIntensity` 不是字符串时 `as String?`（`ai_music_visualizer_theme_assistant.dart` 旧 :433）正好会抛。
- **[x] ① 已修复** — 控制器对读缓存、生成、存盘的任何异常都收口成 failed 并记错误日志；强度字段改由 `LyricVisualizerIntensity.fromWire` 容错解析；界面显示可读文案（`ai_error_unexpected`）。
- **[x] ② 已加自动化测试** — `fushi/test/media/music/visualizer/lyric_visualizer_ai_theme_test.dart`、`fushi/test/ai/ai_music_visualizer_theme_assistant_test.dart`（BUG-6312）。
- **备注**：外部报告 #5376 里编号 6258；修法取自 #5421。其余 AI 面板的忙碌位都在 finally 里复位，没有同样的卡住。未在真实设备上复测。
