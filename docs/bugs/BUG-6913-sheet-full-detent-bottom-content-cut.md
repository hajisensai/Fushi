## BUG-6913 · 底部面板展开到全高后，贴底的输入栏被屏幕底边切掉
- **报告**：2026-12-30（用户：反馈 znCfif_38K 的截图）
- **真实性**：✅ 真 bug。全高档的库弹层下沿按设计沉到屏幕外（底部安全区 + 圆角半径，藏住下圆角），并经 `GlassModalSheetStateProvider` 的 `submergedBottom` 告诉内容要让出多少；`fushi/lib/src/utils/adaptive/adaptive_widgets.dart:538`（修复前的 `_AppleSheetContentState.build`）没读它，贴底内容跟着沉下去。软键盘弹出时弹层自动升到全高，收起后停在全高，所以收键盘后就看到输入栏被切；键盘开着时同样被键盘盖住一截。
- **[x] ① 已修复** — 新增 `_AppleSheetInsets`，底部留白 = 软键盘高度 + 沉到屏幕外的那段。只在展开进度大于 0 时让：半屏档以下 `submergedBottom` 是收起滑出屏幕的行程，跟着让会把内容一路压扁到 0（合并后跑测试查出）。改在公共弹层里，AI 助手、会话列表、遥控布局编辑器一起修好。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/adaptive_modal_sheet_reversed_list_test.dart`「键盘弹出再收起：贴底的输入栏始终整条可见」（两种外观，带底部安全区）。
- **备注**：没有底部安全区的设备（实体键、部分桌面窗口）沉下去的量是 0，不会出现。
