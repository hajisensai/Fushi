## BUG-6352 · Apple 外观分类栏切换时选中玻璃变成黑块
- **报告**：2026-12-22（用户截图：阅读设置分类栏切换时出现黑块）
- **真实性**：✅ 真 bug。根因 `fushi/lib/src/utils/components/fushi_horizontal_edge_fade.dart:76`（修复前）恒定套 `ShaderMask`，两端都不用渐隐时也把子树画进离屏图层；离屏图层里没有背后的画面，分段控件的选中透镜取背景取到空，折射成一块黑。凡放进这个渐隐组件的玻璃控件都会中招（分段控件、导入对话框、设置列表等）。
- **[x] ① 已修复** — 遮罩改成自己的渲染对象，两端都不淡时不建图层；正在淡时用 `FushiGlassNoBackdropScope` 让子树里的玻璃走库的嵌套形态（不取背景）。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/fushi_horizontal_edge_fade_test.dart`
- **备注**：
