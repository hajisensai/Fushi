## BUG-1505 · 迁移导入失败被强制重启带走：页面与失败原因一起消失，错误日志 0 条
- **报告**：2026-08-11（用户：）
- **真实性**：（沿真实代码路径验真伪后填：✅ 真 bug / ❌ 未复现，附根因 `file:line`）
- **[x] ① 已修复（2026-12-23 核对 `cdde696a`）** — `migration_import_page.dart:285,293,328,343` 失败时先 `await` 日志落盘（`error_log_service.dart:156`）并停在遮罩上交由用户决定重启；关库前停后台写手见 `app_model.dart:6589`。
- **[x] ② 已加自动化测试** — `fushi/test/migration/bug_1505_import_failure_no_force_restart_test.dart`。
- **备注**：
