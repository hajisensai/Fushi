## BUG-6441 · 歌词动画「群唱」字号拖到约 144% 就不再变大
- **报告**：2026-12-24（QQ 群：哈吉千歳，「字号范围太小了」）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/music/lyrics/visualizer/modes/cappella/cappella_layout.dart` 的 `CappellaViewport.of` 把基准字号写死 `(18 * fontScale).clamp(15, 26)`（照搬 folia），滑条约 83% 以下、144% 以上都拖了没变化；头像、名字、时间戳是固定常量，从不跟字号走。
- **[x] ① 已修复** — 去掉夹取，头像 / 名字 / 时间戳随字号一起缩放；滑条与副字幕共用 `kLyricVisualizerMinFontScale` / `kLyricVisualizerMaxFontScale`，范围从 60–200% 放到 50–300%。
- **[x] ② 已加自动化测试** — `cappella_visualizer_test.dart`「字号倍数不封顶」「放大到放不下两条时只留当前句」；`lyric_visualizer_settings_effect_test.dart`「字号范围两头：每种样式都画得出来」。
- **备注**：其余样式的字号没有这种绝对值夹取。
