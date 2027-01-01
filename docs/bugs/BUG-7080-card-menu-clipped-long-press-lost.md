## BUG-7080 · 卡片右键菜单显示不全，长按不再出抽屉 / 面板
- **报告**：2027-01-01（用户，附漫画库截图）
- **真实性**：✅ 真 bug，两处都由 `dafc2cd36b8`（卡片抬起菜单）引入。
  - 显示不全：`fushi/lib/src/utils/components/glass/fushi_menu_placement.dart` 的 `fushiMenuPlacement` 在上下任一侧有 320 以上就留在那一侧限高滚动，不看左右；卡片上方 470 左右时菜单下半截被裁，两侧大片空地没用上。
  - 长按：`media_item_dialog_page.dart` 的 `showMediaItemActions` 只要知道按着哪张卡片就走抬起菜单，窄屏抽屉与宽屏面板两条分支对卡片长按不可达。
- **[x] ① 已修复** — `fushiMenuPlacement` / `FushiMenuPlacementLayout` 加 `preferWhole`：上下摆不全而侧面摆得下时整张放侧面，卡片菜单打开它；抬起卡片只归带指针坐标的右键，长按 / 键盘 / 手柄按宽度走抽屉或面板。
- **[x] ② 已加自动化测试** — `fushi/test/pages/media_item_lifted_menu_test.dart`（整张可见、两种宽度的长按容器）
- **备注**：面板与抽屉的外观重设计另出稿。
