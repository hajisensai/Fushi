## BUG-6347 · Apple 外观播放器控制条在亮画面上看不清、按钮不是玻璃组件
- **报告**：2026-12-22（用户「视频播放器都不对劲」）
- **真实性**：✅ 真 bug。根因 `fushi/lib/src/media/video/video_apple_chrome.dart:41` 的 `videoChromeGlassSettings` 取透明液态玻璃，亮画面上白字对比度不足；按钮由 `_chromeIconButton` 自绘，进度条也不是库组件。
- **[x] ① 已修复** — 玻璃改为深色填充（纯白画面上白字 ≥ 4.5:1），不压暗画面；按钮用 `GlassButton`、进度条用 `GlassSlider`。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/glass/fushi_apple_layout_refinement_test.dart`、`fushi/test/media/video/video_apple_chrome_plan_test.dart`
- **备注**：
