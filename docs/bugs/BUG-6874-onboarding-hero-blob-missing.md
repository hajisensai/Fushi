## BUG-6874 · 新手引导头图的花形底板不见了，只剩小图标和两枚孤立的点缀
- **报告**：2026-12-25（用户：引导页截图两张，「修一下」「弹框颜色也不对」）
- **真实性**：✅ 真 bug。`fushi/lib/src/utils/components/fushi_m3e_overlays.dart` 的 `FushiDialogHeroIcon` 按 `usesAppleControls` 换皮；对话框改用 Cupertino 外壳后 Fushi 外观也走这一支，只画 28px 裸图标。引导页外层却按 `isGlassDesign` 判皮肤，继续画两枚点缀。数据迁移（两处）与备份导入的全屏页同样借用了这个对话框组件。
- **[x] ① 已修复** — 拆出整页头图 `FushiPageHeroIcon`（按 `isGlassDesign` 分设计系统），四处整页用法全部换过去；`FushiDialogHeroIcon` 断言尺寸不超过 64，不能再当整页头图用。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/fushi_m3e_overlays_test.dart`：Fushi / 墨水屏有 104 见方底板、Apple 没有；对话框图标超尺寸即断言失败。
- **备注**：Apple 外观不变。
