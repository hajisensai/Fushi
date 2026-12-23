## BUG-6349 · 焦点归外层管的列表行仍留一个取不到焦点的节点
- **报告**：2026-12-22（替换自绘控件时发现）
- **真实性**：✅ 真 bug。根因 `fushi/lib/src/utils/components/glass/fushi_glass_lists.dart:418`：`focusable: false` 只是把 `FocusableActionDetector` 设成 disabled，树里仍有它的 Focus 节点，挡在外层真正的焦点目标前面；disabled 状态也不上报悬停。
- **[x] ① 已修复** — `focusable: false` 时不挂 `FocusableActionDetector`，只用 `MouseRegion` 跟踪悬停。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/glass/fushi_glass_lists_test.dart`
- **备注**：
