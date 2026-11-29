## BUG-5634 · fushi_server 数据目录锁绑在锁文件上：POSIX 下锁文件被删后第二个进程能同时打开同一个数据库
- **报告**：2026-11-30（agent 自查：arch/storage-usage-snapshot 返修时盘点「判活靠锁文件名在不在盘上」这一类问题时发现）
- **真实性**：✅ 真 bug（代码路径推导，未在 Linux / macOS 上实跑复现）。根因 `packages/fushi_server/lib/src/server_data_lock.dart:140`：`ServerDataLock.acquire` 打开 `<data>/fushi_server.lock`，用 `raf.lock` 锁住其中一个字节（:142），互斥的是**这个 inode**，不是数据目录。POSIX 上第三方（清理脚本、用户手动 `rm`、备份同步工具）`unlink` 掉锁文件后，持有者的锁还挂在已经脱离目录的旧 inode 上；下一个 `serve` / 离线命令 `open(append)` 时建出新文件，锁马上拿到，于是两个进程同时打开同一个数据库，正是这把锁要防的「迁移与 serve 写事务并发」。Windows 不受影响：打开着的文件删不掉。
- **[ ] ① 未修复** — 方案：判据换成锁数据目录本身（fushi_core `ProcessDirectoryLock` 的 POSIX 路径：对目录 fd `flock`），锁文件只留作「谁占着」的提示信息。不在 arch/storage-usage-snapshot 里做的原因有两条。一是跨版本：旧版本只认文件锁，新版本只锁目录的话，升级窗口里新旧两版能同时打开同一个数据库，所以过渡期要两把锁都拿，等旧版本不再支持后再删掉文件锁。二是 Windows 不能照搬目录锁：持有 DELETE 访问的目录句柄会和「cmd 的当前目录就是数据目录」这类句柄冲突，服务就起不来了。所以 Windows 继续用文件锁，这条要单独设计。
- **[ ] ② 未加自动化测试** — 修复时加：子进程持锁，测试里 `unlink` 锁文件，再 `acquire` 必须抛 `ServerDataLockedException`（POSIX，testOn: !windows）。
- **备注**：同一类问题在 app 侧已经修掉（fushi_core 进程会话、Mihon JVM 临时目录、同步混淆槽位都已改成锁目录本身，见 BUG-5046 / BUG-4242 的返修记录）。
