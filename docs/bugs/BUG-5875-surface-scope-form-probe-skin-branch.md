## BUG-5875 · surface-scope-form-probe-skin-branch
- **报告**：2026-12-06（架构重构第 6 批 o2-tail 流自查，PR #4922）
- **真实性**：✅ 真（结构遗留，非用户可见错误）。与 BUG-5871 第 2 条同类：`FushiAppleSurfaceScope.maybeFormOf(context)` 只在 Apple 外壳里挂，页面判它非 null 就等于判皮肤，`skin_branch_leak_ratchet_test` 数不到。组件层外的读取：`fushi/lib/src/pages/implementations/gal_attached_lookup_workbench.dart:1198`、`gal_capture_setup_dialog.dart:227`、`gal_lookup_samples_dialog.dart:908`、`games/apple/apple_workbench_pages.part.dart:52`。
- **[ ] ① 未修复** — 根本方案：表面形态（inset grouped / 平铺）由组件层的表面组件自己取，页面不读 `maybeFormOf`；需要按形态换排法的块改走 `FushiSkinSwitch` 或给 Apple 外壳的样式契约行为方法。改完后棘轮把 `FushiAppleSurfaceScope.maybeFormOf` 在组件层外的出现计数。
- **[ ] ② 未加自动化测试** — 修复时在 `fushi/test/widgets/glass/skin_branch_leak_ratchet_test.dart` 加规则 + 自检。
- **备注**：o2-tail 流在给棘轮补 `extension<FushiAppleColors>()` 规则时发现的同类通道，本流范围外，登记待排批。
