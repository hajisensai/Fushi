## BUG-6911 · 底部面板里翻看 AI 长回复，面板被收起
- **报告**：2026-12-30（用户：反馈 lst0PzQjgG）
- **真实性**：✅ 真 bug。对话列表是倒序的（`fushi/lib/src/utils/components/fushi_latest_list.dart:109`，BUG-6486 引入），停在最新一条时像素为 0；窄屏弹层所用的 liquid_glass_widgets 1.30.0 只看像素轴判断「内容到顶」（`lib/widgets/overlays/shared/glass_modal_sheet_state.dart:638-644` `_canScrollListUp`、同文件 `_onScrollNotification` 的 `overscroll < 0`、`glass_modal_sheet_internal.dart` 两套滚动物理），倒序时全反，往下拖着看前文被当成下拉关闭。半屏档（面板打开时的那一档）更早一步：`glass_modal_sheet_mechanics.dart` 的 `evaluateMove` 在没到最高档时不问内容，竖向拖动一律归弹层。Fushi（默认）与 Apple 两种外观窄屏都走这个弹层，不限于 Apple。
- **[x] ① 已修复** — 在 `ci/patches/hosted/liquid_glass_widgets-1.30.0` 里按 `axisDirection` 判「视觉上的顶」，到顶、越界、滚动物理四处共用一个判据；半屏档下拉也先让内容滚完；手势从内容交还弹层时从当前手指位置起算，不跳。归谁只看手指按下点所在、会接这次竖拖的最内层滚动体（`glass_modal_sheet_state.dart` 的 `_scrollableUnder`），不看弹层里最近一次上报的度量：标题行、输入栏不在滚动体里，在那里下拉始终收起弹层；消息里的可选文本、输入框自带的滚动体没有可滚内容时让给外面的列表。弹层里的任何倒序列表都一并修好，调用方不用各自处理。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/adaptive_modal_sheet_reversed_list_test.dart`：两种外观 × 半屏拖 / 中途改向 / 甩动 / 全高拖 / 翻到最早一条后收起；从标题行、输入栏下拉在半屏与全高档都能收起；列表项换成真实的 `FushiSelectableText` / `AiAgentMarkdown` 后按在文字上往下拖仍是看前文；正序列表行为不变。
- **备注**：墨水屏外观的弹层只有拖动条接手势，不受影响。
- **同类补修**：从输入栏起手下拉全高档，抬手会弹出键盘并弹回全高。库用裸 `Listener` 拖弹层、不进手势竞技场，同一次竖拖又被输入框当成拖选（`onDragSelectionEnd` 请求键盘）。`_AppleSheetContent` 改为替弹层参赛竖拖，里层列表照旧优先；用例「从输入栏下拉」。
