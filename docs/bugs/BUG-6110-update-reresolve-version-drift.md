## BUG-6110 · 更新包 404 重选后回执与安装交接仍使用旧版本号
- **报告**：2026-12-12（反馈 -Ae1R_Ms7_，HBK-AUDIT-224）
- **真实性**：✅ 真 bug。修复前 `fushi/lib/src/utils/misc/update_checker_release.dart:1343-1354` 重取清单只带回资产，`:1224-1226` 仍传原版本，`:1114-1126` 用原版本交接新文件。控制通道 `fushi/lib/src/updates/app_update_cli.dart:234-243` 同样用初次检查的版本记录新包。
- **[x] ① 已修复** — 重选后携带选包器返回的有效版本及对应资产。下载元数据、清理、安装、CLI 回执和主机状态使用实际目标，重选的新版本也纳入在途互斥。
- **[x] ② 已加自动化测试** — `update_checker_404_reresolve_test.dart`、`app_update_cli_test.dart` 覆盖 debug.6421 换到 debug.6425 后的下载、回执与安装参数。另以 `update_download_session_overlay_test.dart` 验两版互斥，`host_self_update_service_test.dart` 验主机状态。
- **备注**：静态路径确认。未在线制造滚动发布竞态。
