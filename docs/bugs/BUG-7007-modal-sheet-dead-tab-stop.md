## BUG-7007 · 窄屏底部弹层里 Tab 会停在一个看不见的空站上，按确认键没反应
- **报告**：2026-12-31（PR #6088 的安卓模拟器集成测试：高级制卡底部面板里走到 × 与卡组折叠行，按 Enter 不生效）
- **真实性**：真 bug。去掉补丁后单测两条都红：Tab 停在外壳上时 Enter 没有反应。`GlassModalSheet` 用包住整块内容的 `Focus` 监听后代焦点（`ci/patches/hosted/liquid_glass_widgets-1.30.0/lib/widgets/overlays/shared/glass_modal_sheet_state.dart` 的 `focusBridge`），它自己也可聚焦，成了没有焦点环的停靠点。宽屏居中弹层没有这一层，不受影响。
- **[x] ① 根因修复** — 库补丁把这层设为只监听（`canRequestFocus: false`、`skipTraversal: true`），窄屏全部弹层一起生效。安卓模拟器（API 35）上 × 关窗由红转绿，这一步的测试代码两轮之间没有改过：修前 run 52945448626，修后 run 52990731707。
- **[x] ② 自动化测试** — `fushi/test/widgets/adaptive_modal_sheet_focus_stops_test.dart`（去掉补丁即红）；真 app 路径见 `fushi/integration_test/advanced_mining_dismiss_reader_test.dart`。
- **备注**：
