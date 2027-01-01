## BUG-7045 · 主题卡名称的首尾字被圆角切掉一角
- **报告**：2027-01-01（用户，附外观设置截图「跟随系统取色」）
- **真实性**：✅ 真 bug。`fushi/lib/src/settings/theme_preset_card.dart` 的 `_previewCard` 把名称放在 `FushiCard` 里，卡片用预览框的 22 圆角裁切内容；名称与卡同宽时首尾字落在圆角外被切。
- **[x] ① 已修复** — 这张卡不裁内容（预览框自己裁圆角，悬停 / 水波仍按圆角走）。
- **[x] ② 已加自动化测试** — `fushi/test/settings/theme_preset_card_label_clip_test.dart`
- **备注**：
