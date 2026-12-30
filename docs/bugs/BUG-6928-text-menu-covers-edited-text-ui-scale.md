## BUG-6928 · 界面缩放不是 100% 时，文字菜单错位、盖住正在编辑的字
- **报告**：2026-12-30（用户：反馈 i9wAZdYMUT 第二张图，Android 363×792，重命名合集时「剪切 / 复制 / 粘贴…」那条菜单压在输入框的字上）
- **真实性**：✅ 真 bug。根因 `fushi/lib/src/utils/components/fushi_text_selection.dart` 的 `FushiTextContextMenu`：SDK `SelectionOverlay.showToolbar` 把菜单包进 `CompositedTransformFollower`，偏移量是负的输入框**窗口坐标**，假定输入框与 Overlay 之间没有缩放。本应用的界面缩放（`FushiAppUiScale`）在 Overlay 之外，偏移量又被乘了一次缩放，整块菜单错开 `输入框位置 × (1 − 缩放)`。截图里菜单高约 39.6dp（= 44 × 0.9，缩放 0.9），输入框约在 428dp 处，算得错位 43dp，与图中量到的约 44dp 相符。以前只换算了锚点（`textContextMenuAnchorsInOverlay`），没管这层跟随位移；所有输入框与可选文字同病，缩放大于 1 时往上 / 往左错。
- **[x] ① 已修复** — `FushiTextContextMenu` 用 `textContextMenuFollowerCompensation` 抵消跟随层的变换，菜单一律按 Overlay 自己的坐标系画，锚点与屏幕边缘避让随之准确；`fieldContext` 是必填参数，新的调用点漏传编不过。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/glass/fushi_context_menu_anchor_test.dart`：缩放 1 / 0.9 / 1.3 及「0.9 且页内还原成 1」四种拓扑下真实长按输入框，菜单紧贴在选中文字上方、不出屏、点得到。
- **备注**：真机未复测。
