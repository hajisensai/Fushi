## BUG-6475 · 导出阅读进度时，按文件名寻址的云端会把刚传的统计文件删掉
- **报告**：2026-12-25（审查 BUG-6447 的修复时发现）
- **真实性**：✅ 真 bug。`sync_manager.dart` 导出进度时总把合并后的统计重传一遍；统计没变时文件名也不变，而 WebDAV / Dropbox / OneDrive / FTP 的 `updateStatsFile` 是「传新的、再删旧 id」，旧 id 就是刚传的那个，远端统计文件被删。
- **[x] ① 已修复** — 合并结果与远端一致就不重写（与 `_sameStatistics` 同一判据）；FTP / SFTP 的「传新删旧」另加同名判断（`_deleteReplaced`）。
- **[x] ② 已加自动化测试** — `fushi/test/sync/sync_gating_test.dart`「远端已经是同一份统计」；`sftp_ftp_staged_upload_test.dart`「同名重写不会删掉刚传的」。
- **备注**：WebDAV / Dropbox / OneDrive 自己的「传新删旧」没有加同名判断：进度文件名含修改时间，只有把完全相同的进度强制再导出一次才会同名；OneDrive 的 id 不是路径，要改上传返回值才判得出。
