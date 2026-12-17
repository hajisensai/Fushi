## BUG-6104 · 歌词模式快速跳句复用旧句号，反向滚动先前冲再折返
- **报告**：2026-12-12（反馈 j6kL2LSFq0）
- **真实性**：✅ 真 bug（代码路径确认）。packages/fushi_audio/lib/src/audiobook/playback_coordinator.dart:819 原先下一步只读上次落地的句号。在途连续按键会重复定位同一句，立即反向会跳过原句。fushi/lib/src/media/audiobook/lyrics_mode_html.dart:886 还会将背离新目标的速度带入下一次滚动。
- **[x] ① 已修复** — 相对跳句优先按在途目标身份取下标，当前句和高亮仍只在落地时更新。反向改目标时保留视觉位置，只继承指向目标的速度。
- **[x] ② 已加自动化测试** — fushi/test/media/audiobook/skip_to_cue_transient_seek_test.dart 模拟上一跳尚未完成时连按和反向；lyrics_line_scroll_compositor_js_test.dart 覆盖横排和竖排的反向动画。
- **备注**：真机复测待补。
