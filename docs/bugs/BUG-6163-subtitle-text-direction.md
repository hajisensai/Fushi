## BUG-6163 · 切换为阿拉伯语界面后英文视频字幕顺序颠倒
- **报告**：2026-12-14（GitHub #5187）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/video/video_subtitle_overlay.dart:2648` 原先 Wrap 与词内 Row 都继承界面方向。RTL 界面下 AB CD 中 A 的横坐标 472.5 大于 B 的 436.25，词序与字序均反向。
- **[x] ① 已修复** — 9ba7684b 按每行和每个多字素分组的首个强方向字符分别决定布局方向，缺省从左向右。保留逐字构建顺序与查词下标。
- **[x] ② 已加自动化测试** — `video_subtitle_overlay_test.dart` 新用例先红后绿，两种界面方向都检查英文、希伯来文与英文混排、点击 C 回传原文下标 3。连同 `video_subtitle_word_wrap_test.dart` 共 14 项通过。
- **备注**：macOS 上运行 Flutter 组件测试。未在 Windows 11 播放视频。逐字渲染仍非完整的双向文本排版与连字塑形。
