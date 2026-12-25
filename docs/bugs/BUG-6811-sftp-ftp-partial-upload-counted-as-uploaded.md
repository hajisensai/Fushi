## BUG-6811 · SFTP / FTP 传书中途断线，残缺文件一直被当成已上传
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5721 ，代码审查发现）
- **真实性**：✅ 真 bug。`sftp_sync_backend.dart` 的 `uploadContentFile` / `_writeBytes` 与 `ftp_sync_backend.dart` 的 `uploadContentFile` / `_uploadBytesImpl` / 封面上传都直接往最终名写，断线就在最终名下留半个文件；`sync_manager.dart` 的 `_exportContentIfMissing` 只按文件名判「已上传」，同一轮的自动重试和之后每一轮都跳过它。JSON（如 `videos.json`）走同一写法，写坏后对端读不出。
- **[x] ① 已修复** — 两个后端的写入各收成一个出口（`_writeStaged` / `_storeStaged`，约定在 `sync_staged_upload.dart`）：先写临时名、核对远端大小，再改名；服务器不许覆盖式改名时先把旧文件挪开再换上，换不上挪回来。临时名按设备 + 目标名固定，重传覆盖同一个文件；列举时略过。FTP 连上后切到二进制模式（协议默认 ASCII，`SIZE` 不是真实字节数）。已有的残缺书文件：列举带上大小，小于本地「原样存进包的图片等文件总和」九成时照缺失重传。
  审查后补齐：SFTP 的进度 / 统计 / 有声书位置文件原来先删旧的再传新的，改成传好再删；媒体来源库的 FTP 连接也走 ASCII 模式，与同步后端收成一个连接入口 `ftp_connection.dart`；换文件时断线留下的 `.old` 在下次传成功后清掉（支持 posix-rename 的服务器由 dartssh2 4.5 原子覆盖，不再有这个窗口）；旧版本留下的残缺有声书包 / 本地音频库 / 词典包由 `sync_truncated_package.dart` 认出来按原名重传——SFTP 读包尾有没有 zip 目录，FTP 只能与本机原样存进包的文件总和比大小。
  FTP 断线后 `ftpconnect` 不关读源文件的流，Windows 上那份文件在应用退出前删不掉、改不了名；下载漏关本地写入流同类。在包里修：`ci/patches/hosted/ftpconnect-2.0.10`。
- **[x] ② 已加自动化测试** — `fushi/test/sync/sftp_ftp_staged_upload_test.dart`（真实后端对内存 SFTP 会话 / 本机 FTP 服务端，按协议默认 ASCII 收发）。
- **备注**：真实包大小要重新打包才知道，所以几乎没有图片的 EPUB、只缺末尾一小截的包认不出来，需在「本地 vs 远端」里删掉远端再同步。视频不需要自愈：清单只在传成功后才登记，没登记的会重传。FTP 上的残缺词典包仍认不出来（BUG-6477）。开着书级变更筛选时，跳过的书没有大小信息，残缺有声书包要等下一次全量核对才重传。
