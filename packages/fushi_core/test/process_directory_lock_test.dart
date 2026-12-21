import 'dart:ffi';
import 'dart:io';

import 'package:fushi_core/scratch_root.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('BUG-5634：fork 到 exec 之间仍保留 fd 副本，主动 release 后应可立即重新独占', () {
    final Directory root = Directory.systemTemp.createTempSync('fork_lock_');
    addTearDown(() => root.deleteSync());
    final String path = root.resolveSymbolicLinksSync();
    final ProcessDirectoryLock lock = tryLockProcessDirectory(path)!;
    addTearDown(lock.release);
    // dup 与 fork 出来的 fd 引用同一 open file description。模拟未完成 exec 的
    // 子进程，不在多线程 Dart VM 中调用 fork，也不靠进程调度时序碰运气。
    final int fd = Directory('/proc/self/fd')
        .listSync(followLinks: false)
        .whereType<Link>()
        .where((Link link) {
          try {
            return link.targetSync() == path;
          } on FileSystemException catch (e) {
            // 枚举 /proc/self/fd 本身也打开了一个短命 fd。
            if (e.osError?.errorCode == 2) return false;
            rethrow;
          }
        })
        .map((Link link) => int.parse(p.basename(link.path)))
        .single;
    final DynamicLibrary libc = DynamicLibrary.process();
    final int Function(int) dup = libc
        .lookupFunction<Int32 Function(Int32), int Function(int)>('dup');
    final int Function(int) close = libc
        .lookupFunction<Int32 Function(Int32), int Function(int)>('close');
    final int inherited = dup(fd);
    expect(inherited, greaterThanOrEqualTo(0));
    try {
      expect(tryLockProcessDirectory(path), isNull);
      lock.release();
      final ProcessDirectoryLock? next = tryLockProcessDirectory(path);
      expect(next, isNotNull, reason: 'release 不应依赖子进程关闭副本');
      next!.release();
    } finally {
      close(inherited);
    }
  }, testOn: 'linux');
}
