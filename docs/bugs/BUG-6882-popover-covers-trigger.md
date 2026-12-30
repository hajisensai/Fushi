## BUG-6882 · 菜单、音量条等弹层盖住触发它的按钮
- **报告**：2026-12-29（用户：「弹窗盖住原按钮了」「全局都不应该挡住的」，附播放条音量条盖住播放键、「⋯」菜单盖住按钮的截图）
- **真实性**：✅ 真 bug（12-22 定的「按钮原位变成菜单」本身就会盖住按钮，用户改了口径）。库的 `GlassMenu` / `GlassPopover` 把终点和形变起点都建在触发器矩形上（`ci/patches/hosted/liquid_glass_widgets-1.30.0/lib/widgets/overlays/shared/glass_menu_internal.dart` 的 `_openMenu`），app 侧没有任何「让开按钮」的约束。墨水屏的菜单布局两侧放不下时也会平移压住按钮，倍速面板和筛选面板又各写了一套定位。
- **[x] ① 已修复** — 位置只由 `fushi/lib/src/utils/components/glass/fushi_menu_placement.dart` 的 `fushiMenuPlacement` 决定：隔 8，先下后上再左右，仍放不下就限高滚动。打开时把库的触发器换成按钮外侧的一条边，整段动画、终点和子菜单都落在按钮外；弹簧过冲由 `keepClear` 收回。播放条、悬浮胶囊用 `FushiMenuClearance` 整条让开。墨水屏的菜单、倍速面板、筛选面板改用同一条规则。
  同时修掉 `FushiApplePopUpButtonFace` 在父级只给高度上限时撑满整块高度的问题：以前菜单盖在按钮上看不出来，让开按钮之后菜单就没有地方放。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/glass/fushi_menu_clear_of_trigger_test.dart`（遍历按钮位置 × 面板大小 × 窗口；真组件在两套外观下开合逐帧量，不许与按钮相交）、`fushi_capsule_menu_clear_test.dart`、`fushi_settings_popup_clear_test.dart`。
- **备注**：遗留：墨水屏的下拉框（`FushiDropdownButton` / `FushiDropdownButtonFormField`）仍是 Material 自带控件，菜单由框架摆位，会盖住按钮；墨水屏的 `MenuAnchor` 在上下都放不下时也可能平移压住。
