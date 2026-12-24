## BUG-1510 · 导入完成标志写已关闭的 drift 连接：合并其实成功却谎报『校验未通过已保留待重传』，而批次文件已被删
- **报告**：2026-08-11（用户：）
- **真实性**：（沿真实代码路径验真伪后填：✅ 真 bug / ❌ 未复现，附根因 `file:line`）
- **[x] ① 已修复（2026-12-23 核对 `cdde696a`）** — `migration_importer.dart:210` 已改为将导入完成标志直写落地库文件，且在 `migration_import_page.dart:299` 置于删中转文件之前。
- **[x] ② 已加自动化测试** — `fushi/test/migration/bug_1510_completion_pref_direct_write_test.dart`。
- **备注**：
