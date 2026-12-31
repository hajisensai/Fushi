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
读够预期长度后先关闭发送方向，避免双方等对面断开。仍读到 EOF，
多收一个字节也拒绝这次检查。
上游只提供下载到文件的接口，会在 `RETR` 前再发 `SIZE` 和 `PASV`，无法保留偏移。

`lib/src/ftp_socket.dart` 的 `connectData` / `protectData` 是开数据连接的唯一出口，
`commands/directory.dart` 的列目录和 `commands/file.dart` 的上传、下载、读尾段都走它：

- 原版连 FTPS 时发了 `PROT P` 却不看应答，数据连接一律明文，照规范要求 TLS 的服务器
  列目录就会失败。现在服务器答应 `PROT P` 就给每条数据连接上 TLS，拒绝才走明文；
  握手失败直接报错，不退回明文。
- 证书策略与控制连接一致（原版对控制连接接受任何证书）。
- 只连配置里的主机，不用 `PASV` 应答里的地址；列目录被拒时也销毁数据连接。

`lib/src/ftp_reply_reader.dart`（新文件）：控制连接的应答按 RFC 959 逐条切分，数据到了就交出，
`ftp_socket.dart` 的 `readResponse` 只从它取（BUG-7009）：

- 原版发完命令先看一眼，没到就睡 300 毫秒再看，每条命令至少 0.3 秒；同步一轮几十上百条命令，
  时间几乎全花在这里。
- 原版把分两次读到的 `150`、`226` 粘成一行，丢掉 `226`，接着干等到超时。
- 连接被对方关掉时立刻报错，原版要等满超时。发命令前丢掉没人要的旧应答，不会错位到下一条命令上。

用例见 `fushi/test/sync/sftp_ftp_staged_upload_test.dart` 的 FTP 组。

**删除条件**：上游修掉断线释放问题、应答的读取方式与 `PROT P` 明文数据通道，并提供可校验的偏移读取后，升级并删除本目录。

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
