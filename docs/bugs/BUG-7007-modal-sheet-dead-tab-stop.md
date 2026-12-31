## BUG-7007 · 窄屏底部弹层里 Tab 会停在一个看不见的空站上，按确认键没反应
- **报告**：2026-12-31（PR #6088 的安卓模拟器集成测试：高级制卡底部面板里走到 × 与卡组折叠行，按 Enter 不生效）
- **真实性**：读代码得出，待安卓实跑证实。`GlassModalSheet` 用包住整块内容的 `Focus` 监听后代焦点（`ci/patches/hosted/liquid_glass_widgets-1.30.0/lib/widgets/overlays/shared/glass_modal_sheet_state.dart` 的 `focusBridge`），它自己也可聚焦，成了没有焦点环的停靠点。宽屏居中弹层没有这一层，不受影响。
- **[ ] ① 已改，未证实** — 库补丁把这层设为只监听（`canRequestFocus: false`、`skipTraversal: true`），窄屏全部弹层一起生效；等安卓模拟器上 × 关窗与卡组折叠行两处走通再勾。
- **[ ] ② 已写，未跑过** — `fushi/test/widgets/adaptive_modal_sheet_focus_stops_test.dart`；真 app 路径见 `fushi/integration_test/advanced_mining_dismiss_reader_test.dart`。
- **备注**：
