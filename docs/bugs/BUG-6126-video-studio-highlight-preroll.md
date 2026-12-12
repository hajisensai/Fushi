## BUG-6126 · 字幕工作台点击跳句时高亮上一行
- **报告**：2026-12-12（Windows 反馈 gc3BEZ_Dgz）
- **真实性**：✅ 真 bug（截图、日志确认页面，代码路径确认原因，未实机复现）。旧 `fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart:3716–3723` 工作台主副轨都读原始位置。`fushi/lib/src/media/video/video_player_controller.dart:6867–6890` 点击跳句保留 180 ms 前导音频，连续对白的实际落点还在上句。表格按实际落点反推高亮和滚动，绕过 BUG-322 的目标快照。
- **[x] ① 已修复** — 两轨一起读控制器 subtitleClockMs，再各自扣调轴偏移，同时跟随位置与控制器通知。保留原有音频前导，主副轨相对偏移不变。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/video_subtitle_seek_clock_test.dart` 以相邻字幕、暂停和 300 ms 调轴验证前导落点、目标高亮和跟随行；`video_subtitle_clock_wiring_guard_test.dart` 扫描工作台两条位置回调，禁止回读原始位置。
- **备注**：日志记录页面打开，无逐次点击时间，测试时间轴取自反馈截图可见行。
