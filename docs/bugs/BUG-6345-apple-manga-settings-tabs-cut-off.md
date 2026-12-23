## BUG-6345 · Apple 外观的漫画设置分类栏被折碎、最右一项截断
- **报告**：2026-12-22（用户「漫画最后边截断」）
- **真实性**：✅ 真 bug。根因 `fushi/lib/src/media/manga/reader/manga_reader_settings_sheet.dart:1544` 给分类栏固定 384 最小宽并套横向滚动，窄于它的侧板里 Apple 分段控件右端被切掉；同时图标与文字叠成两行，超出 lgw 分段的高度，按住时的玻璃透镜把两行一起折射碎。
- **[x] ① 已修复** — 横滑外层只留给 M3E；Apple 分段按 HIG 只画文字、单行高，按可用宽度均分。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/glass/fushi_apple_layout_refinement_test.dart`
- **备注**：
