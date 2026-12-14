## BUG-6105 · 章节式条漫续读丢失页内滚动偏移
- **报告**：2026-12-12（反馈 u6-zA2Je6A）
- **真实性**：✅ 代码路径确认，未在设备复现。原 `fushi/lib/src/media/manga/library/manga_resume_point.dart:160-171` 只恢复整数页码，`reader/page/manga_chapter_loader.dart:528-558,747-755` 遇到章级起始页跳过书级分数，导致长图恢复到页首并可能把上一位置写成零。
- **[x] ① 已修复** — 章级落点携带页码和分数，下载章与直读章共用落点处理。指定页、重读、翻页模式与越界钳位不继承旧页偏移。
- **[x] ② 已加自动化测试** — `fushi/test/media/manga/manga_resume_point_test.dart` 覆盖首图及后续图片 650 千分比恢复、重读、翻页与越界；`online_manga_chapter_switch_guard_test.dart`、`manga_chapter_crossing_test.dart` 检查两条装载路径。执行结果由集成验证记录。
