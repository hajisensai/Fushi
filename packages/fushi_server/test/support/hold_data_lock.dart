/// 测试辅助进程：拿住 `<dataDir>` 的数据目录锁，打印 `locked <pid>` 后等 stdin 关闭再放锁退出。
///
/// pid 由本进程自己报：Windows 上 SDK 的 `dart.exe` 是启动器，真正跑脚本（并写进锁文件）
/// 的是它派生的子进程，`Process.start` 拿到的 pid 与锁文件里的不是同一个。
///
/// 用法：`dart test/support/hold_data_lock.dart <dataDir> <serve|offline> [command]`
///
/// 必须是独立进程：POSIX fcntl 锁按进程计，同一进程里再拿一次不会冲突，测不出互斥。
library;

import 'dart:io';

import 'package:fushi_server/src/server_data_lock.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  if (args[1] == 'legacy' || args[1] == 'legacy-probe') {
    // 冻结旧版本协议，故意不用新锁的常量和实现。
    await Directory(args[0]).create(recursive: true);
    final RandomAccessFile file = await File(
      p.join(args[0], 'fushi_server.lock'),
    ).open(mode: FileMode.append);
    try {
      try {
        await file.lock(FileLock.exclusive, 1 << 20, (1 << 20) + 1);
      } on FileSystemException {
        exitCode = 75;
        return;
      }
      if (args[1] == 'legacy-probe') return;
      await file.truncate(0);
      await file.writeString('{"pid":$pid,"mode":"offline"}');
      await file.flush();
      stdout.writeln('locked $pid');
      await stdout.flush();
      await stdin.drain<void>();
    } finally {
      await file.close();
    }
    return;
  }
  final ServerDataLock lock = await ServerDataLock.acquire(
    args[0],
    mode: args[1],
    command: args.length > 2 ? args[2] : null,
  );
  if (args[1] == 'serve') await lock.update(admin: 'http://127.0.0.1:38766');
  stdout.writeln('locked $pid');
  await stdout.flush();
  await stdin.drain<void>();
  await lock.release();
}
