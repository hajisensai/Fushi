## BUG-7046 · 音乐播放条的音量滑杆顶到弹层右边缘
- **报告**：2027-01-01（用户，附截图）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/music/music_now_playing_bar.dart` 的音量弹层只给了左边 12 的间距，右边靠 Material 滑杆自带的内距；滑杆换成实色件后轨道画满宽度，右边就没有边距了。
- **[x] ① 已修复** — 抽出 `MusicVolumePanel`，左右边距都由它给。
- **[x] ② 已加自动化测试** — `fushi/test/pages/music/music_volume_panel_inset_test.dart`
- **备注**：
