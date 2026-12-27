## BUG-6501 · Fushi 外观的确认框与弹层用了 Apple 系统灰，不跟主题色
- **报告**：2026-12-25（用户：「标记已完成这个组件颜色不对在 fushi 设计主题下」）
- **真实性**：✅ 真 bug。Fushi 外观的对话框 / 弹层 / 提示条借用 Apple 外壳后，面取自 `fushi/lib/src/utils/components/glass/fushi_glass_scope.dart` `fushiGlassPlatformViewFallback`，那里写死 Apple 系统材质色（深 `#1C1C1E` / 浅 `#F9F9F9`）；`fushi_glass_overlays.dart` `_FushiGlassAlert` 的主操作用的是 Apple 专用的中性洗色，和「取消」分不出主次。
- **[x] ① 已修复** — 该函数在非 Apple 设计下取主题的浮层面 `fushiOverlaySurface`（菜单同一份），所有借用外壳的弹层一起跟主题；Fushi 的主操作铺主题色 + onPrimary 字。Apple 外观不变。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/glass/fushi_glass_overlays_test.dart`「Fushi 外观的确认框跟主题色」（深浅各一）
- **备注**：
