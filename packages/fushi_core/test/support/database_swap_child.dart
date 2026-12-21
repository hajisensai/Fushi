// database_swap_test 的子进程：在另一个进程里持开库共享锁 / 试开库，验证换库协议真的跨进程。
//
// 用法：`dart test/support/database_swap_child.dart <库目录> <模式>`
// - `hold-open`：拿开库共享锁，打印 `held`，等 stdin 关掉后放锁退出（模拟开着库的 `:popup`）；
// - `try-open`：试拿开库共享锁，打印 `opened` 或 `busy:<segmentId>`，退出。
import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show V183UpgradeBusyException, databaseRestorePendingMarkerFileName;
import 'package:fushi_core/src/database/database_swap.dart';

Future<void> main(List<String> args) async {
  final String dbDirectory = args[0];
  switch (args[1]) {
    case 'crash-restore':
      await runDatabaseSwap<void>(dbDirectory, (_) async {
        await File(
          '$dbDirectory/$databaseRestorePendingMarkerFileName',
        ).writeAsString('{}', flush: true);
        stdout.writeln('marked');
        await stdout.flush();
        // 故意跳过 finally，模拟进程在换库过程中退出。
        exit(42);
      });
    case 'hold-open':
      final DatabaseOpenLock lock = DatabaseOpenLock.acquireShared(dbDirectory);
      stdout.writeln('held');
      await stdout.flush();
      await stdin.transform(utf8.decoder).drain<void>();
      lock.release();
    case 'try-open':
      try {
        DatabaseOpenLock.acquireShared(dbDirectory).release();
        stdout.writeln('opened');
      } on V183UpgradeBusyException catch (e) {
        stdout.writeln('busy:${e.segmentId}');
      }
      await stdout.flush();
    default:
      stderr.writeln('unknown mode ${args[1]}');
      exitCode = 2;
  }
}
