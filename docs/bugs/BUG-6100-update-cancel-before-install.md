## BUG-6100 · 校验已缓存的更新包或清理下载目录时取消，仍可能启动安装
- **报告**：2026-12-12（反馈 tSDWHOAi_2，HBK-AUDIT-223）
- **真实性**：✅ 真 bug。修复前 `fushi/lib/src/utils/misc/update_checker_download.dart:481-484` 命中完整包直接返回，`update_checker_release.dart:1277-1281` 清理完同样返回成功。两段本地异步期间关闭 HTTP 不会中断，`update_checker_release.dart:1091-1126` 与 `update_checker_headless.dart:300-312` 均未在安装交接前检查取消。
- **[x] ① 已修复** — 所有下载成功出口检查令牌。界面与互联主机共用同步安装交接，先查取消再撤下取消按钮。CLI 写入可安装回执前也检查同一令牌。
- **[x] ② 已加自动化测试** — `update_checker_download_resume_test.dart` 命中完整缓存时取消，`update_download_session_overlay_test.dart` 取消拒绝交接、交接后隐藏取消，`app_update_cli_test.dart` 等待清理时取消后拒绝安装。
- **备注**：静态路径确认。未调用真机安装器。
