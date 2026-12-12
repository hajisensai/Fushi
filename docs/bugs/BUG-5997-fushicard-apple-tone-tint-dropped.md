## BUG-5997 · Apple 设计下 FushiCard 的配色变体（tone）不画淡染底，所有带色调的卡都是灰底
- **报告**：2026-12-09（外部 PR #4478 夹带的修复，拍板台 pr4478 要求拆成独立 bug 登记）
- **真实性**：✅ 真 bug。`fushiCardToneColors`（`fushi/lib/src/utils/components/fushi_m3e_list_card.dart:124`）在 Apple 下给出 15% 淡染底，但 `FushiCard` 的玻璃分支 `_buildGlassCard`（`fushi/lib/src/utils/components/fushi_material_components.dart` 原 `isGlassDesign(context) ? _buildGlassCard(context, content)`）只把调用点显式 `color` 交给 `FushiAppleGroupSurface`，算好的 tone 底色被丢掉；进度卡、当前章、错误卡等一切 `tone != neutral` 的卡在 Apple 下与中性卡同一灰底，MD3 正常。
- **[x] ① 已修复** — 原作者提交 `2479dcc2c3`（经 PR #4478 合入，接手 PR 保留原提交）：`_buildGlassCard` 收 `toneColors`，tone 淡染叠在实色组底 `secondaryGroupedBackground` 上（不透到页面背景），调用点显式 `color` 仍优先，neutral 仍交回组底默认色。根因在组件层一处，所有带 tone 的卡同时修好，调用点不用改。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/fushi_m3e_list_card_test.dart`「Apple：配色变体淡染底叠在组底上，中性卡仍用组底默认色」（Apple 下 `FushiAppleGroupSurface.color` 等于 destructive 15% 叠组底，中性卡为 null）。
- **备注**：同一原提交里「字段 AI 错误卡在 MD3 改柔和错误色」的部分在接手时改写为经 `FushiRoleColors` 取色（原写法在页面里读 `isGlassDesign`，`skin_branch_leak_ratchet_test` 判红），与本 bug 无关。
