// Windows 专属，多进程：替换锁文件（系统临时目录里固定的一个，整机共用）在别的
// 进程正要打开它的那一刻被删，打开会以「拒绝访问」（errno 5，删除尚未完成）或
// 「共享冲突」（errno 32，删除方的句柄还开着）失败（BUG-5620）。锁文件在删除途中
// 是会自己结束的状态，打开方要等它过去，写入与读取都不该因此失败。
//
// 子进程的 TMP / TEMP 指到本测试私有的目录：它们用的锁文件只属于这一次测试，
// 这里怎么删都碰不到整机共用的那一份（别的 worktree 的测试、正在跑的 app 都在
// 用它）。
@TestOn('windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show kScratchRootDirectoryName;
import 'package:fushi_engine/foundation/storage_area.dart'
    show EngineStorageArea;
import 'package:fushi_engine/utils/misc/atomic_text_file.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const String _kWorkerScript =
    'test/utils/atomic_text_file_lock_contention_worker.dart';

/// 跑子进程用的 Dart VM。`dart test` 下就是 [Platform.resolvedExecutable]；包测试
/// 走 `flutter test` 时它是 `flutter_tester`，配套的 VM 在同一份 Flutter SDK 的
/// `bin/cache/dart-sdk/bin/` 下，沿祖先目录找。找不到就让测试失败，不静默跳过。
String _dartExecutable() {
  final File self = File(Platform.resolvedExecutable);
  final String name = p.basename(self.path).toLowerCase();
  if (name == 'dart' || name == 'dart.exe') return self.path;
  for (
    Directory dir = self.parent;
    dir.parent.path != dir.path;
    dir = dir.parent
  ) {
    final File candidate = File(
      p.join(dir.path, 'dart-sdk', 'bin', 'dart.exe'),
    );
    if (candidate.existsSync()) return candidate.path;
  }
  throw StateError('找不到 Dart VM：${self.path} 不是 dart，祖先目录下也没有 dart-sdk');
}

/// 子进程最后一行 `done <次数>` 里的次数。
int _doneCount(ProcessResult result) {
  final String last = LineSplitter.split((result.stdout as String).trim()).last;
  expect(last, startsWith('done '), reason: 'stdout: ${result.stdout}');
  return int.parse(last.substring('done '.length));
}

void main() {
  late Directory temporary;

  setUp(() {
    temporary = Directory.systemTemp.createTempSync('atomic_text_file_lock_');
  });

  tearDown(() {
    if (temporary.existsSync()) temporary.deleteSync(recursive: true);
  });

  test('多个进程读写同一个目标，同时有进程不停地删锁文件：读写全部成功', () async {
    const int writers = 4;
    const int writesEach = 1000;
    // 子进程的系统临时目录：锁文件落在这里。
    final Directory privateTemp = Directory(p.join(temporary.path, 'temp'))
      ..createSync();
    final Directory data = Directory(p.join(temporary.path, 'data'))
      ..createSync();
    final File target = File(p.join(data.path, 'page.json'))
      ..writeAsStringSync(jsonEncode(List<int>.filled(2000, 0)));
    final File stop = File(p.join(temporary.path, 'stop'));
    final String dart = _dartExecutable();

    Future<ProcessResult> spawn(String role, [int? count]) => Process.run(
      dart,
      <String>[
        _kWorkerScript,
        role,
        privateTemp.path,
        target.path,
        stop.path,
        if (count != null) '$count',
      ],
      environment: <String, String>{
        'TMP': privateTemp.path,
        'TEMP': privateTemp.path,
      },
    );

    final List<Future<ProcessResult>> background = <Future<ProcessResult>>[
      spawn('delete'),
      spawn('delete'),
      spawn('read'),
    ];
    final List<ProcessResult> written;
    try {
      written = await Future.wait(<Future<ProcessResult>>[
        for (int i = 0; i < writers; i++) spawn('write', writesEach),
      ]);
    } finally {
      stop.writeAsStringSync('');
    }
    final List<ProcessResult> others = await Future.wait(background);

    for (final ProcessResult result in <ProcessResult>[...written, ...others]) {
      expect(
        result.exitCode,
        0,
        reason: 'stdout: ${result.stdout}\nstderr: ${result.stderr}',
      );
    }
    for (final ProcessResult result in written) {
      expect(_doneCount(result), writesEach);
    }
    expect(
      _doneCount(others[0]) + _doneCount(others[1]),
      greaterThan(0),
      reason: '锁文件一次都没被删掉，这一轮没有制造出要测的竞争',
    );
    expect(_doneCount(others[2]), greaterThan(0), reason: '读者一次都没读成');
    final Object? decoded = jsonDecode(target.readAsStringSync());
    expect((decoded! as List<Object?>).length, 2000);
    expect(
      <String>[
        for (final FileSystemEntity entry in data.listSync())
          p.basename(entry.path),
      ],
      <String>['page.json'],
      reason: '不留临时文件',
    );
    // 锁文件确实是私有目录里的那一份（被删的也是它）；它要么不在、要么 0 字节。
    final File lock = File(
      p.join(
        privateTemp.path,
        kScratchRootDirectoryName,
        EngineStorageArea.atomicWriteReplaceLock.relativePath,
      ),
    );
    if (lock.existsSync()) expect(lock.lengthSync(), 0);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
