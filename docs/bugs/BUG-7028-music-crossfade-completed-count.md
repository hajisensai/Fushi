## BUG-7028 · 开了交叉淡入，音乐的「听完次数」漏记
- **报告**：2026-12-31（代码审查发现，非用户上报）
- **真实性**：✅ 真 bug（测试复现）。交叉淡入在淡出**起点**就向引擎报推进，`fushi/lib/src/media/music/music_session.dart` 的 `_finishPlayEvent` 却按「位置 + 2 秒 ≥ 曲长」判听完，淡入长过约 2 秒的每一首都记成没听完，收听时长也少一个淡入长度。引擎早已给出「自然推进」（`MusicTrackLeave.completed`），断点续播与服务器上报都用了，唯独播放记录走另一条通道（`listenedBeforeStart`）只拿到位置。
- **[x] ① 已修复** — 播放记录改由 `onTrackLeft` 的 `MusicTrackLeave` 结算，与断点续播、服务器上报同一份事实；「听到哪」收成 `MusicTrackLeave.heard` 一处，服务器上报也改用它。试听片段放完不算听完整首。同源一并修好：引擎直接停止后没再放别的，这一次收听原先记成 0。
- **[x] ② 已加自动化测试** — `fushi/test/media/music/music_resume_session_test.dart`（自然推进记听完、手动切走不记、试听不记、停止即结算；修前均红）。
- **备注**：以前漏记的播放记录不回填：旧行里分不清是自然推进还是用户切走。
