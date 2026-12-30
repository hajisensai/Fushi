## BUG-6930 · 全屏歌词动画按墙钟推进，与出帧时间对不上
- **报告**：2026-12-30（develop 全量 52789239245：`cappella_visualizer_test.dart`「点头像看大图、点字查词」红）
- **真实性**：✅ 真 bug（根因 `fushi/lib/src/media/music/lyrics/visualizer/lyric_visualizer_frame.dart` 的 `_LyricVisualizerFrameState`：Ticker 每帧给的时间被丢掉，另起一个 `Stopwatch` 读墙钟当 `elapsed` / `dt`。同一帧里 `didUpdateWidget` 与 Ticker 各读一次就把 `dt` 拆成两段；帧与帧之间主线程忙了多久，弹簧就按多久跳一步，与真正出帧的时刻不一致。测试里表现为推了 20 帧、弹簧却只走了几毫秒，字的命中位置在两次点按之间还在挪）
- **[x] ① 已修复** — 只用 Ticker 的帧时间累计（重新启动时接上此前走过的），不再读墙钟
- **[x] ② 已加自动化测试** — `fushi/test/media/music/visualizer/lyric_visualizer_host_test.dart`「dt 与只跟歌词时间的监听口」钉住 16 ms 一帧时 `dt` = 0.016、三帧后 `elapsed` = 0.048；`cappella_visualizer_test.dart` 覆盖点字命中
