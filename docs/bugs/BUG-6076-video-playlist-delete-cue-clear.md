## BUG-6076 · 合集删除当前字幕后重开仍显示已删台词
- **报告**：2026-12-12（应用内反馈 kIabHj8awK）
- **真实性**：✅ 真 bug（代码路径确证）。`fushi/lib/src/pages/implementations/subtitle_collection_panel.dart:1435–1454` 批量指派写缓存，旧 `fushi/lib/src/media/video/backend/video_subtitle_store.dart:120–127` 合集仅改指针，重开时 `video_fushi_page.dart:6935–6937` 读到旧缓存，跳过默认探测。
- **[x] ① 已修复** — 本机字幕选择统一走 saveSubtitleSelection 事务，合集删除、关闭或换轨时同步清旧缓存。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/backend/video_subtitle_store_test.dart` 用真实内存库模拟批量指派，分别删除、关闭及换轨，重新打开仓库断言指针正确且旧台词消失。
- **备注**：没有做播放器设备复现。
