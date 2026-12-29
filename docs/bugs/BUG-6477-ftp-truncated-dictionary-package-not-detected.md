## BUG-6477 · FTP 上旧版本留下的残缺词典包认不出来，一直不重传
- **报告**：2026-12-25（BUG-6811 的遗留）
- **修复前复核（#5564，`2b7ee37dac36`）** 旧残包仍漏判。`sync_orchestrator/dictionaries.part.dart:271–275` 只传远端大小。`FtpSyncBackend` 支持暂存上传，不能按区间读。`isTruncatedRemotePackage` 缺少 `storedBytes` 时在 `sync_truncated_package.dart:40–42` 返回 false。本机跑过 `sftp_ftp_staged_upload_test.dart` 的两种协议。第 660–673 行的断言明确将词典包排除在 FTP 首轮修复列表之外，第二轮也未重传。用同一夹具临时增加字节断言，FTP 两轮后都仍为原来 3000 个 `0x50` 字节，SFTP 两轮均能解开替换后的 ZIP。后续要验证 FTP 首轮修复旧残包、第二轮不重传，并覆盖服务器不支持偏移时如何保护完整包。
- **真实性**：✅ 真 bug。旧版本往 FTP 传词典包中途断线，最终名下留了半个包；`sync_truncated_package.dart` 在 FTP 上只能比大小，而词典包是压缩的，本机给不出可比的下限。SFTP 能读包尾，不受影响。
- **[ ] ① 未修复** — 根本做法是让 FTP 后端支持按偏移读（`REST` + `RETR`），实现 `SyncAssetRangeReader` 后与 SFTP 走同一条包尾检查；`ftpconnect` 没有 `REST`，要给它加。
- **[ ] ② 未加自动化测试**
- **备注**：新版本的上传不会再留下残缺包。受影响的用户删掉远端那份再同步即可。
