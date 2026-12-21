## BUG-6249 · 歌词模式换句后焦点框停在原屏幕位置
- **报告**：2026-12-21（反馈 L9XJd-HhFO）
- **真实性**：✅ 真 bug。lyrics_mode_html.dart:894 对容器施加弹簧位移，句子同时缩放，reader_lyrics_caret_scripts.dart:208 原先把当帧的字符框画在固定视口上，运动结束后坐标过期。
- **[x] ① 已修复** — 把屏幕矩形逆变换到当前句局部坐标，焦点框跟随同一层的平移与缩放。
- **[x] ② 已加自动化测试** — reader_lyrics_caret_scripts_test.dart 校验行内定位和两轴换算。
- **备注**：未做真机复测。
