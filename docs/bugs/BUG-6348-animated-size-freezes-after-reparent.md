## BUG-6348 · 尺寸动画途中换父节点后停在半截
- **报告**：2026-12-22（替换自绘控件时发现）
- **真实性**：✅ 真 bug。根因 `fushi/lib/src/utils/components/fushi_animated_size.dart:47` 直接用 `AnimatedSize`：框架在 detach 时停掉控制器，重新 attach 只在 changed / unstable 状态下重排，stable 状态走不到续播分支，尺寸永远停在中间值。
- **[x] ① 已修复** — 改用自带续播的渲染对象（`_RenderResumingAnimatedSize`），重新挂上时继续走完。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/fushi_animated_size_test.dart` 的「moving to another parent mid-animation still reaches the size」
- **备注**：
