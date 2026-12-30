## BUG-6931 · 弹窗设置面板里的短名按钮块触屏命中区不足 44
- **报告**：2026-12-30（develop 全量 52789239245：`popup_settings_panel_test.dart` 的 touch-targets 红，`fushi-settings-chip 38x44`）
- **真实性**：✅ 真 bug（根因 `fushi/assets/popup/popup.css` 的 `.fushi-settings-chip`：只有 `min-height: var(--fushi-set-control)`，宽度全靠文字撑；两个窄字的名字在触屏下只有 38 px 宽）
- **[x] ① 已修复** — 补 `min-width: var(--fushi-set-control)`（触屏 44、其余 36），两份扩展样式同步
- **[x] ② 已加自动化测试** — `fushi/test/dictionary/popup_settings_panel_harness.mjs` 的 touch-targets；弹窗脚本改用自带的定宽测试字体（`popup_harness_font.mjs`），结果不再随机器装没装中日文字体变
