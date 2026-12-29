# ftpconnect 2.0.10

`lib/src/commands/file.dart`：传输中途断线时放开本地文件（BUG-6811）。

- 上传：原版把 `File.openRead()` 交给 `Socket.addStream`，连接断开后这条读流没人关，
  句柄一直占着；Windows 上那份文件在应用退出前删不掉、改不了名。改为自己按块读，
  `finally` 里关。
- 下载：原版只在传完时关本地写入流，断线抛错时漏关。
- 两处失败时都销毁数据连接；数据连接被服务器拒绝时同样销毁。

`lib/src/ftpconnect_base.dart` 转发到 `lib/src/commands/file.dart` 的
`downloadTail`（BUG-6477）。用同一条控制连接发 `PASV` → `REST` → `RETR`，
按调用方从 `SIZE` 算出的尾段长度限制接收，读完最终应答才算成功。
FTPS 读够预期长度后先关闭发送方向，避免双方等对面断开。仍读到 EOF，
多收一个字节也拒绝这次检查。
上游只提供下载到文件的接口，会在 `RETR` 前再发 `SIZE` 和 `PASV`，无法保留偏移。

用例见 `fushi/test/sync/sftp_ftp_staged_upload_test.dart` 的 FTP 组。

**删除条件**：上游修掉断线释放问题并提供可校验的偏移读取后，升级并删除本目录。

## Upstream license

MIT License

Copyright (c) 2020 Salim Lachdhaf

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
