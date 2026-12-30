## BUG-6917 · 设置行松手时整行闪一下深灰
- **报告**：2026-12-30（做组件重设计时渲染逐帧图发现）
- **真实性**：✅ 真 bug。`fushi/lib/src/utils/components/glass/fushi_glass_lists.dart` 的 `FushiAppleRow`：Fushi 设计的按下色是不透明的 `surfaceContainerHighest`，没有底色时松手渐变到 `Colors.transparent`（透明的黑），RGB 与透明度分开插值，半路变成半透明的深灰。浅色下所有设置行都会闪；Apple 的按下色本来就是低透明度，看不出来。
- **[x] ① 已修复** — 没有底色时停在高亮色的全透明（同一个 RGB、alpha 0），不再经过黑。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/glass/fushi_glass_lists_test.dart`「松手淡出途中不比按下时更暗」。
- **备注**：
