/// 数据目录排他锁：serve 与离线命令不能同时打开同一份库。
///
/// 锁的持有方一律放在**子进程**里：POSIX fcntl 锁按进程计，同一进程里第二次
/// `lock` 不会冲突，进程内自测会假绿。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_server/src/cli.dart';
import 'package:fushi_server/src/commands/import_commands.dart';
import 'package:fushi_server/src/server_data_lock.dart';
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
