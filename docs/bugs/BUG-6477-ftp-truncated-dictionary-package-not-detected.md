## BUG-6477 · FTP 上旧版本留下的残缺词典包认不出来，一直不重传
- **报告**：2026-12-25（BUG-6811 的遗留）
- **真实性**：✅ 真 bug。旧版本往 FTP 传词典包中途断线，最终名下留了半个包；`sync_truncated_package.dart` 在 FTP 上只能比大小，而词典包是压缩的，本机给不出可比的下限。SFTP 能读包尾，不受影响。
- **[x] ① 已修复** — 原因见修复前 `sync_orchestrator/dictionaries.part.dart:271–275` 与 `sync_truncated_package.dart:37–42`。FTP 缺少按偏移读取的能力，压缩包又没有可比的本地大小。现在 `ftp_sync_backend.dart` 通过 `ftpconnect` 的 `REST` 与 `RETR` 最多读末尾 1024 字节，核实 `SIZE`、实收长度和传输结束应答。FTP 和 SFTP 通过 `SyncAssetTailReader` 共用明文与混淆 ZIP 的目录结尾检查，残包沿用原名暂存上传。FTP 只提供尾段检查，云视频流播和旧漫画探测保持原状。
- **[x] ② 已加自动化测试** — `fushi/test/sync/sftp_ftp_staged_upload_test.dart` 在回环 FTP 服务和内存 SFTP 上跑真实同步。首轮替换原来 3000 个 `0x50` 的 `JMdict.hibikidict`，解压核对 CRC 和资源内容，第二轮不重传。另测拒绝与忽略偏移、读短、传输中断或停滞、同一控制连接连续读、目录大小变化和换账号后的缓存。
- **备注**：服务器不支持 `REST` 时，大于尾段上限的压缩包保持原样，不会退回整包下载。读到的字节数或传输状态有异常时只报告检查失败，不用本地包覆盖远端。
