// tool/disk/file_lock.dart：「别人占着」只认系统说的那几个错误码，别的锁不上照抛。
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/disk/file_lock.dart';
import '../../tool/sched/sched_launch.dart' show schedDartExecutable;

void main() {
  test('只有锁冲突算别人占着（BUG-7117）', () {
    bool held(int code) => fileLockHeld(
      FileSystemException('lock failed', 'x', OSError('', code)),
    );
    final List<int> taken = Platform.isWindows
        ? <int>[33, 997]
        : <int>[11, 13, 35];
    for (final int code in taken) {
      expect(held(code), isTrue, reason: '$code');
    }
    // No locks there, a bad handle, an I/O error; ERROR_INVALID_FUNCTION,
    // ERROR_NOT_SUPPORTED.
    for (final int code in <int>[1, 5, 9, 22, 37, 50, 95]) {
      expect(held(code), isFalse, reason: '$code');
    }
    expect(fileLockHeld(const FileSystemException('lock failed')), isFalse);
  });

  test('另一进程占着是 null，放了就拿得到；打不开照抛（BUG-7117）', () async {
    final Directory tmp = Directory.systemTemp.createTempSync('file_lock_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final File f = File('${tmp.path}/a.lock');
    final File script = File('${tmp.path}/hold.dart')
      ..writeAsStringSync('''
import 'dart:io';
void main(List<String> args) {
  final RandomAccessFile f = File(args[0]).openSync(mode: FileMode.append)
    ..lockSync(FileLock.exclusive);
  print('locked');
  stdin.listen((_) {}, onDone: () => f.closeSync());
}
''');
    final Process holder = await Process.start(schedDartExecutable(), <String>[
      script.path,
      f.path,
    ]);
    addTearDown(holder.kill);
    expect(
      await holder.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first,
      'locked',
    );
    expect(tryLockFile(f), isNull);
    await holder.stdin.close();
    await holder.exitCode;
    tryLockFile(f)!.closeSync();
    expect(
      () => tryLockFile(File(tmp.path)),
      throwsA(isA<FileSystemException>()),
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
