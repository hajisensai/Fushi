## BUG-5866 · skin-ratchet-misses-contract-enum-compare
- **报告**：2026-12-05（用户：架构第 5 批 O2「home* / 设置页皮肤分支收进组件」流自查）
- **真实性**：✅ 真漏洞（守卫盲区，非用户可见 bug）。`fushi/test/widgets/glass/skin_branch_leak_ratchet_test.dart` 只数种子判据（`isGlassDesign` / `glassMaterialOf` …）及返回 `bool` / `FushiGlassMaterial` 的顶层 / 扩展函数的传递闭包；**枚举 / 类契约的成员比较**（如 `fushi/lib/src/settings/settings_kit_core.dart:591` 等 8 处 `final bool apple = SettingsKitStyle.of(context) == SettingsKitStyle.apple;`）在组件层外照样能当皮肤判据用，棘轮不数。页面级契约（`fushiSkinContractOf` 的枚举实现）同理：功能页写 `skin == _XSkin.apple` 就绕过了。
- **[ ] ① 未修复** — 根本方案：棘轮把「实现 `FushiSkinContract` 的枚举值比较（`== X.apple` / `== X.material`、`switch` 到皮肤值）」也计为判据读取，只放过契约类型自身成员体内的比较；`settings_kit_core.dart` 的 8 处局部 `apple` 改成 `SettingsKitStyle` 按设计决策命名的成员。涉及棘轮语义与基线重算，交 integration owner 排批。
- **[ ] ② 未加自动化测试** — 修复时在棘轮自检组加「契约枚举值比较按出现处计数，契约自身成员体内不计」两例。
- **备注**：第 5 批 O2 的「契约不转手皮肤布尔」守卫只管契约**成员**声明（两格缩进），方法体局部变量不归它管，所以这处盲区仍在。
