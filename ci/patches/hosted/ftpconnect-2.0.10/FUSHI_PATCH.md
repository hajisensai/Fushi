# ftpconnect 2.0.10

`lib/src/commands/file.dart`：传输中途断线时放开本地文件（BUG-6811）。

- 上传：原版把 `File.openRead()` 交给 `Socket.addStream`，连接断开后这条读流没人关，
  句柄一直占着；Windows 上那份文件在应用退出前删不掉、改不了名。改为自己按块读，
  `finally` 里关。
- 下载：原版只在传完时关本地写入流，断线抛错时漏关。
- 两处失败时都销毁数据连接；数据连接被服务器拒绝时同样销毁。

用例：`fushi/test/sync/sftp_ftp_staged_upload_test.dart`（FTP 组的收尾要能删掉源文件）。

**删除条件**：上游修掉这两处后，升级并删除本目录。
