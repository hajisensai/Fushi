## BUG-6814 · 界面缩放下 Apple 右键菜单伸出窗口
- **报告**：2026-12-24（用户：Cupertino 外观下书架右键菜单右侧、底部被窗口切掉）
- **真实性**：✅ 真 bug。liquid_glass_widgets 的 `glass_menu_internal.dart` `_openMenu` 用 `localToGlobal`（窗口坐标）记触发点，`_computeClampOffsets` 拿它和 `MediaQuery` 尺寸（`FushiAppUiScale` 缩放后的画布坐标）比；界面小于 100% 时以为还放得下，不往回夹。`glass_popover_internal.dart` 与本仓 `fushi_glass_menu.dart` 的 `_pointX` / `_morphTrigger` 同样混用。
- **[x] ① 已修复** — 三处统一换算到 `MediaQuery` 坐标系；库侧经 `ci/patches/hosted/liquid_glass_widgets-1.30.0`（影响范围与删除条件见其 `FUSHI_PATCH.md`）。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/glass/fushi_glass_menu_ui_scale_test.dart`（缩放 0.7 / 1 / 1.4 × 四个位置，菜单整张在窗口内且贴着指针）。
- **备注**：
