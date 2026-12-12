## BUG-6098 · CLI 组合与作品结果缺少生效值
- **报告**：2026-12-12（代码审查，反馈 IfsU7uvpdb）
- **真实性**：✅ 真 bug。原 packages/fushi_cli/lib/src/commands/combo_commands.dart:85-116 的组合和作品文本只显示状态或来源，遗漏路由已脱敏的 leaves[].values。同一来源修改生效值后默认文本无变化，只有 --json 能看出差异。
- **[x] ① 已修复** — 组合与作品文本共用生效值渲染，按叶子附上单行 JSON。只读接口返回的值，不二次取值。
- **[x] ② 已加自动化测试** — packages/fushi_cli/test/commands/combo_commands_test.dart 覆盖全部六个子命令，核对来源、同来源改值、空映射、空字符串、换行、脱敏标记和原始响应不变。
