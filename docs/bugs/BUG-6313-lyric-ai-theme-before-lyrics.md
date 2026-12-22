## BUG-6313 · 歌词动画 AI 主题在歌词加载完之前自动生成，有歌词的歌被当成纯音乐缓存
- **报告**：2026-12-22（来源：GitHub #5376 / #5421）
- **真实性**：✅ 真 bug。换歌时歌词还在加载，`timeline` 为 null 与「纯音乐」同形；`attach`（`lyric_visualizer_ai_theme_controller.dart` 旧 :192）立即自动生成，有歌词的歌按歌名生成并缓存下来，之后歌词到了也不再重做。
- **[x] ① 已修复** — `LyricVisualizerAiThemeTrack.lyricsResolved` 区分「还没定论」与「没有歌词」，自动生成等定论；歌词页只在 `_load` 跑完且没有查询失败时才算定论，断网 / 歌词库出错不算没有歌词。
- **[x] ② 已加自动化测试** — `fushi/test/media/music/visualizer/lyric_visualizer_ai_theme_test.dart`（BUG-6313：控制器两条、宿主一条）。
- **备注**：外部报告 #5376 里编号 6259；修法取自 #5421，补上「查询失败不等于没有歌词」。歌词页自己的定论判据没有页面级用例。未在真实设备上复测。
