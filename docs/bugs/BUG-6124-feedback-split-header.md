## BUG-6124 · 反馈双栏详情置顶把列表页头展开，遮盖已滚动的工单文字
- **报告**：2026-12-12（反馈 zScpGyq8ml）
- **真实性**：✅ 真 bug。修复前 `fushi/lib/src/pages/implementations/feedback/feedback_common.dart:671` 直接返回两栏 Row，`fushi/lib/src/utils/components/fushi_masthead_scaffold.dart:774-790` 只对声明为并排独立滚动的区域合并偏移。列表已滚动时，右侧详情的零偏移让共用标题重新展开。
- **[x] ① 已修复** — 反馈中心和开发者处理台共用的双栏布局声明统一滚动归属，折叠进度取各栏最大值。单栏仍用页面原来的滚动策略。
- **[x] ② 已加自动化测试** — `fushi/test/feedback/feedback_pages_test.dart` 校验反馈列表和打开的详情在同一作用域，`fushi/test/utils/components/fushi_masthead_scaffold_test.dart` 验证两栏滚动位置不同仍收起标题。
- **备注**：用户 Windows 截图已核对，原设备的显示缩放仍需复测。
