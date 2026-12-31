## BUG-6956 · Windows 阅读时钟误把 WebView2 取得焦点当成切窗
- **报告**：2026-12-28。Windows 连续滚动时拖选 EPUB 正文或拖动滚动条，再继续滚轮阅读，阅读进度增加，时长和字数停止增长。
- **真实性**：✅ 真 bug。修复前 `reader_fushi_page.dart:3771`、`reader_pdf_page.dart:335`、`manga_fushi_page.dart:978` 都用 Flutter 的 `inactive` 判定切窗。Windows 的 WebView2 子窗取得键盘焦点时，Flutter 视图也会失焦（`custom_platform_view.dart:769`）。此后主窗真正切走可能不再触发 `inactive`。停表期间账本照常前进，`StudyClock.addChars` 丢弃增量。
- **[x] ① 已修复** — 三个阅读页共用 `watchReadingClockLifecycle`。Windows 独立订阅主窗前台状态，并在隐藏、挂起或分离时停表。切后台继续保存位置，手动暂停、面板遮挡、后台听书由原有判据处理。其他平台沿用原生命周期信号。
- **[x] ② 已加自动化测试** — `fushi/test/stats/reading_clock_lifecycle_test.dart` 覆盖主窗与视图的通知顺序、最小化、后台开书、解绑和其他平台。`fushi/test/reader/reader_study_clock_controller_test.dart` 核对真实时钟两段写入的时长与字数。三个页面的接线由 `statistics_write_convergence_guard_test.dart` 守护。
- **备注**：Windows Debug 实机以同一 EPUB 依次前进至偏移 30、70、290、510、730、850，在 30 处拖选。修复前数据库记 30 字，之后五次均报 `drop ... (not running)`，修复后记 850 字。实测切窗和最小化仍会停表，手动暂停后切回不会自行恢复。
