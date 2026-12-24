## BUG-6447 · SFTP / FTP 传书中途断线，残缺文件一直被当成已上传
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5721 ，代码审查发现）
- **真实性**：✅ 真 bug。`sftp_sync_backend.dart` 的 `uploadContentFile` / `_writeBytes` 与 `ftp_sync_backend.dart` 的 `uploadContentFile` / `_uploadBytesImpl` / 封面上传都直接往最终名写，断线就在最终名下留半个文件；`sync_manager.dart` 的 `_exportContentIfMissing` 只按文件名判「已上传」，同一轮的自动重试和之后每一轮都跳过它。JSON（如 `videos.json`）走同一写法，写坏后对端读不出。
- **[x] ① 已修复** — 两个后端的写入各收成一个出口（`_writeStaged` / `_storeStaged`，约定在 `sync_staged_upload.dart`）：先写临时名、核对远端大小，再改名；服务器不许覆盖式改名时先把旧文件挪开再换上，换不上挪回来。临时名按设备 + 目标名固定，重传覆盖同一个文件；列举时略过。FTP 连上后切到二进制模式（协议默认 ASCII，`SIZE` 不是真实字节数）。已有的残缺书文件：列举带上大小，小于本地「原样存进包的图片等文件总和」九成时照缺失重传。
- **[x] ② 已加自动化测试** — `fushi/test/sync/sftp_ftp_staged_upload_test.dart`（真实后端对内存 SFTP 会话 / 本机 FTP 服务端）。
- **备注**：真实包大小要重新打包才知道，所以几乎没有图片的 EPUB、只缺末尾一小截的包认不出来，需在「本地 vs 远端」里删掉远端再同步。旧版本留下的残缺有声书包 / 视频 / 词典不自愈（没有可廉价比较的本地大小）。
