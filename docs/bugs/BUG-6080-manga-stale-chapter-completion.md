## BUG-6080 · 漫画末页防抖跨章后可能误写整本读完
- **报告**：2026-12-12（反馈 6qdgP5s5li）
- **真实性**：✅ 代码路径确认，未在设备复现。原 `fushi/lib/src/media/manga/reader/page/manga_progress_recorder.dart:181-185,207-223,234-239` 换章保存未结清上一章定时器，章进度被拒后仍判整本读完。`manga_chapter_loader.dart:691-730` 先换章键再异步取页，旧页数和新章键可能混用。
- **[x] ① 已修复** — 切章先结清旧章防抖，开会话撤销旧任务。定时器、提交结果和向外通知均核对会话与章键，只有有效落地才触发读完和追踪。
- **[x] ② 已加自动化测试** — `fushi/test/media/manga/manga_progress_recorder_test.dart` 使用内存库及假时钟，覆盖章键先切、页表未呈现、跨章前末页结算及末话真实完成。执行结果由集成验证记录。
