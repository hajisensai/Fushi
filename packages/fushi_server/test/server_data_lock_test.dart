/// 数据目录排他锁：serve 与离线命令不能同时打开同一份库。
///
/// 锁的持有方一律放在**子进程**里：POSIX fcntl 锁按进程计，同一进程里第二次
/// `lock` 不会冲突，进程内自测会假绿。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/cli.dart';
import 'package:fushi_server/src/commands/import_commands.dart';
import 'package:fushi_server/src/server_data_lock.dart';
import 'package:fushi_server/src/server_runtime.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'command_harness.dart';
import 'support/compiled_script.dart';

/// 持锁辅助脚本的 kernel 快照（见 compiled_script.dart：每次裸跑 `dart <脚本>` 都要在
/// 子进程里重编整条 import 图，落在用例 30 秒预算里会超时，BUG-6218）。
late final CompiledDartScript _holder;

/// 起一个子进程拿住数据目录锁，等它报 `locked <pid>`；返回进程与它自报的 pid
/// （即写进锁文件的那个；Windows 上与 [Process.pid] 不同，见 hold_data_lock.dart）。
///
/// 用例失败或超时也要放掉锁：登记 [addTearDown] 杀掉还活着的持锁进程并等它退出，
/// 不把一个占着锁的进程留给后面的用例。
Future<({Process proc, int pid})> _holdLock(String dataDir, String mode) async {
  final Process proc = await _holder.start(<String>[
    dataDir,
    mode,
    'test holder',
  ]);
  bool exited = false;
  final Future<int> exitCode = proc.exitCode.then((int code) {
    exited = true;
    return code;
  });
  addTearDown(() async {
    if (exited) return;
    // 先关 stdin 让它走正常路径放锁退出（hold_data_lock.dart 收到 EOF 就放），
    // 还卡在别处的再杀掉。
    await proc.stdin.close();
    proc.kill();
    await exitCode;
  });
  final Completer<int> ready = Completer<int>();
  final StringBuffer err = StringBuffer();
  proc.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((
    String line,
  ) {
    final int? holderPid = line.startsWith('locked ')
        ? int.tryParse(line.substring(7))
        : null;
    if (holderPid != null && !ready.isCompleted) ready.complete(holderPid);
  });
  proc.stderr.transform(utf8.decoder).listen(err.write);
  unawaited(
    exitCode.then((int code) {
      if (!ready.isCompleted) {
        ready.completeError(StateError('持锁进程提前退出 $code: $err'));
      }
    }),
  );
  // 不另设时限：就绪与否由子进程的 `locked` 行或退出决定，用例预算兜底。
  final int holderPid = await ready.future;
  return (proc: proc, pid: holderPid);
}

Future<void> _releaseHolder(Process proc) async {
  await proc.stdin.close();
  expect(await proc.exitCode, 0);
}

/// 每个用例自己的临时数据目录与配置。不用跨用例共享、在 setUp 里重新赋值的变量：
/// 超时的用例体还会接着跑，共享变量会让它改指下一个用例的目录（BUG-6218 里超时的
/// 用例在下一个用例的数据目录上起了进程内 serve，第三个用例因此被 75 拒绝）。
Future<CommandHarness> _harness() async {
  final CommandHarness h = await CommandHarness.create();
  addTearDown(h.dispose);
  return h;
}

List<String> _cli(CommandHarness h, List<String> args) => <String>[
  '-c',
  h.configFile.path,
  ...args,
];

void main() {
  _holder = compiledDartScript(
    p.join('test', 'support', 'hold_data_lock.dart'),
  );

  test('BUG-5634：旧版持字节锁时新版拒绝，失败后目录锁正确回滚', () async {
    final CommandHarness h = await _harness();
    final ({Process proc, int pid}) holder = await _holdLock(
      h.dataDir,
      'legacy',
    );
    try {
      expect((await _expectLocked(h.dataDir)).holder?.pid, holder.pid);
    } finally {
      await _releaseHolder(holder.proc);
    }
    await (await ServerDataLock.acquire(h.dataDir, mode: 'offline')).release();
  });

  test('BUG-5634：新版持锁时旧版不能进入，同进程重入也不放掉旧版锁', () async {
    final CommandHarness h = await _harness();
    final ServerDataLock lock = await ServerDataLock.acquire(
      h.dataDir,
      mode: 'serve',
    );
    Future<int> probe() async =>
        (await _holder.run(<String>[h.dataDir, 'legacy-probe'])).exitCode;
    try {
      expect((await _expectLocked(h.dataDir)).holder?.pid, pid);
      expect(await probe(), 75);
    } finally {
      await lock.release();
    }
    expect(await probe(), 0);
  });

  test('BUG-5634：删除并重建旧锁文件后，目录及其别名仍拒绝第二个进程', () async {
    final CommandHarness h = await _harness();
    final ({Process proc, int pid}) holder = await _holdLock(
      h.dataDir,
      'serve',
    );
    final File old = File(p.join(h.dataDir, kServerLockFileName));
    final Link alias = await Link(
      p.join(h.tmp.path, 'alias'),
    ).create(h.dataDir);
    try {
      await old.delete();
      await _expectLocked(h.dataDir);
      await old.writeAsString('replacement');
      await _expectLocked(alias.path);
      expect(await old.readAsString(), 'replacement');
    } finally {
      await _releaseHolder(holder.proc);
    }
    await (await ServerDataLock.acquire(alias.path, mode: 'offline')).release();
  }, testOn: '!windows');

  test('serve 持锁：离线命令 75、第二个 serve 75；锁释放后可用', () async {
    final CommandHarness h = await _harness();
    final ({Process proc, int pid}) holder = await _holdLock(
      h.dataDir,
      'serve',
    );
    try {
      expect(await runFushiServerCli(_cli(h, <String>['status'])), 75);
      expect(
        await runFushiServerCli(_cli(h, <String>['serve', '--no-scan'])),
        75,
      );
      // 模块化离线命令（经 CliContext.withRuntime）同一条门。
      final String epub = p.join(h.tmp.path, 'book.epub');
      writeTestEpub(epub, 'Neko');
      expect(
        await h.run(ImportCommands(), <String>['import', 'epub', epub]),
        75,
      );
      // 提示里带持有者 pid 与 WebUI 地址，指向 ctl。
      final ServerDataLockedException e = await _expectLocked(h.dataDir);
      expect(e.holder?.pid, holder.pid);
      expect(e.holder?.isServe, isTrue);
      expect(
        e.describe(),
        allOf(
          contains('pid ${holder.pid}'),
          contains('http://127.0.0.1:38766'),
          contains('ctl'),
        ),
      );
    } finally {
      await _releaseHolder(holder.proc);
    }
    expect(await runFushiServerCli(_cli(h, <String>['status'])), 0);
  });

  test('离线命令持锁：serve 拒绝启动 75，提示是离线命令占用', () async {
    final CommandHarness h = await _harness();
    final ({Process proc, int pid}) holder = await _holdLock(
      h.dataDir,
      'offline',
    );
    try {
      expect(
        await runFushiServerCli(_cli(h, <String>['serve', '--no-scan'])),
        75,
      );
      final ServerDataLockedException e = await _expectLocked(h.dataDir);
      expect(e.holder?.mode, 'offline');
      expect(
        e.describe(),
        allOf(
          contains('offline command'),
          contains('pid ${holder.pid}'),
          contains('test holder'),
        ),
      );
    } finally {
      await _releaseHolder(holder.proc);
    }
    // 锁释放后持有者信息被清空，再拿锁不受影响。
    final ServerDataLock lock = await ServerDataLock.acquire(
      h.dataDir,
      mode: 'offline',
    );
    await lock.release();
  });

  group('锁不了 ≠ 被占用（BUG-6492）', () {
    /// `serve` 与离线命令共同的前置：退 69、说清原因，不提「另一个进程」。
    Future<void> expectUnavailable(CommandHarness h, _LockOverride io) async {
      await expectLater(
        IOOverrides.runWithIOOverrides(
          () => ServerDataLock.acquire(h.dataDir, mode: 'offline'),
          io,
        ),
        throwsA(isA<ServerDataLockUnavailableException>()),
      );
      final StringBuffer err = StringBuffer();
      expect(
        await IOOverrides.runWithIOOverrides(
          () => withServerRuntime(
            h.configFile,
            false,
            (ServerRuntime rt) async => fail('没锁住就不能开库'),
            io: CommandIo(out: StringBuffer(), err: err),
          ),
          io,
        ),
        kExitUnavailable,
      );
      expect(err.toString(), contains(h.dataDir));
      expect(err.toString(), isNot(contains('is in use')));
      expect(err.toString(), isNot(contains('stop serve')));
    }

    test('文件系统不支持锁：照实说，目录锁已放掉', () async {
      final CommandHarness h = await _harness();
      // ENOTSUP / ENOLCK（macOS 45 / 77，Linux 95 / 37）、Windows ERROR_NOT_SUPPORTED。
      for (final int code
          in Platform.isWindows
              ? <int>[50]
              : Platform.isMacOS
              ? <int>[45, 77]
              : <int>[95, 37]) {
        await expectUnavailable(h, _LockOverride(code));
      }
      await (await ServerDataLock.acquire(
        h.dataDir,
        mode: 'offline',
      )).release();
    });

    // 用 sudo 跑过一次留下属主是 root 的锁文件 / 提示文件、数据目录只读：都不是加锁那一步出错。
    for (final (String what, Future<void> Function(String dataDir) spoil)
        in <(String, Future<void> Function(String))>[
          (
            '锁文件打不开',
            (String dataDir) async {
              final File file = File(p.join(dataDir, kServerLockFileName));
              await file.create(recursive: true);
              _chmod('000', file.path);
            },
          ),
          (
            '数据目录只读、持有者提示写不进去',
            (String dataDir) async {
              await File(
                p.join(dataDir, kServerLockFileName),
              ).create(recursive: true);
              _chmod('500', dataDir);
            },
          ),
          (
            '数据目录的位置上是个文件',
            (String dataDir) => File(dataDir).create(recursive: true),
          ),
        ]) {
      test('$what：报锁不了、退 69，不抛异常栈；修好后照常拿锁', () async {
        final CommandHarness h = await _harness();
        if (await Directory(h.dataDir).exists()) {
          await Directory(h.dataDir).delete(recursive: true);
        }
        await spoil(h.dataDir);
        void restore() {
          if (FileSystemEntity.isFileSync(h.dataDir)) {
            File(h.dataDir).deleteSync();
          } else {
            _chmod('-R', 'u+rwX', h.dataDir);
          }
        }

        addTearDown(restore);
        if (Process.runSync('id', <String>['-u']).stdout.toString().trim() ==
            '0') {
          markTestSkipped('root 不受权限位限制');
          return;
        }
        await expectLater(
          ServerDataLock.acquire(h.dataDir, mode: 'offline'),
          throwsA(isA<ServerDataLockUnavailableException>()),
        );
        expect(await runFushiServerCli(_cli(h, <String>['status'])), 69);
        restore();
        await (await ServerDataLock.acquire(
          h.dataDir,
          mode: 'offline',
        )).release();
      }, testOn: '!windows');
    }

    test('真的被占（系统报的是占用错误）：仍是 75 那条', () async {
      final CommandHarness h = await _harness();
      for (final int code
          in Platform.isWindows
              ? <int>[33]
              : <int>[13, if (Platform.isMacOS) 35 else 11]) {
        await expectLater(
          IOOverrides.runWithIOOverrides(
            () => ServerDataLock.acquire(h.dataDir, mode: 'offline'),
            _LockOverride(code),
          ),
          throwsA(isA<ServerDataLockedException>()),
        );
      }
    });

    test('数据目录没有读权限、锁不上：报权限，不报被占', () async {
      final CommandHarness h = await _harness();
      final Directory data = await Directory(h.dataDir).create(recursive: true);
      Process.runSync('chmod', <String>['300', data.path]);
      addTearDown(() => Process.runSync('chmod', <String>['700', data.path]));
      try {
        data.listSync();
        markTestSkipped('root 不受权限位限制');
        return;
      } on FileSystemException {
        // 普通用户：读不了，正是要测的情形。
      }
      await expectLater(
        ServerDataLock.acquire(h.dataDir, mode: 'offline'),
        throwsA(
          isA<ServerDataLockUnavailableException>().having(
            (ServerDataLockUnavailableException e) =>
                e.cause.osError?.errorCode,
            'errno',
            13,
          ),
        ),
      );
    }, testOn: '!windows');
  });
}

void _chmod(String a, String b, [String? c]) {
  final ProcessResult r = Process.runSync('chmod', <String>[a, b, ?c]);
  if (r.exitCode != 0) fail('chmod: ${r.stderr}');
}

Future<ServerDataLockedException> _expectLocked(String dataDir) async {
  try {
    final ServerDataLock lock = await ServerDataLock.acquire(
      dataDir,
      mode: 'offline',
    );
    await lock.release();
  } on ServerDataLockedException catch (e) {
    return e;
  }
  fail('锁应当被占着');
}

/// 数据目录锁文件的区间锁一律以系统错误 [code] 失败，其余照旧。
base class _LockOverride extends IOOverrides {
  _LockOverride(this.code);

  final int code;

  @override
  File createFile(String path) => p.basename(path) == kServerLockFileName
      ? _LockFile(super.createFile(path), code)
      : super.createFile(path);
}

class _LockFile implements File {
  _LockFile(this._real, this._code);

  final File _real;
  final int _code;

  @override
  String get path => _real.path;

  @override
  Directory get parent => _real.parent;

  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _real.readAsString(encoding: encoding);

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      _UnlockableFile(await _real.open(mode: mode), path, _code);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnlockableFile implements RandomAccessFile {
  _UnlockableFile(this._real, this.path, this._code);

  final RandomAccessFile _real;
  final int _code;

  @override
  final String path;

  @override
  Future<RandomAccessFile> lock([
    FileLock mode = FileLock.exclusive,
    int start = 0,
    int end = -1,
  ]) async =>
      throw FileSystemException('lock failed', path, OSError('test', _code));

  @override
  Future<void> close() => _real.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
