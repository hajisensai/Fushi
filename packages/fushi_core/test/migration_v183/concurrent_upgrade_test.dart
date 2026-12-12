import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show fushiDatabaseFileName;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/concurrent_open.dart';
import 'support/fixture_db.dart';

/// 两个**进程**同时升级同一个旧库（设计 §7.4「主进程 + `:popup`」）。
///
/// 生产上真实的并发开库是跨进程的：Android 主进程与 `:popup` 进程各开各的连接。同一进程
/// 里不存在两个开库方并发升级同一个库的路径——主进程里无界面的复习写入引擎
/// （`AppModel.initialiseForSrsWriteHost`）在主界面开主库之前先交出主库
/// （`AppModel` 的 `closeForSrsWriteHost` 与主库开库处的注释），是串行的。所以这里起两个
/// 真实子进程（`support/open_db_process.dart` 经 `dart build cli` 编成的产物，原生 sqlite3
/// 随产物的 `bundle/lib/`，见 [buildOpenProcessExecutable]），不用同进程两个 isolate：POSIX 的 `fcntl` 锁按进程判，
/// 同进程两个 isolate 的结果不代表生产。
///
/// 判据：
/// - 每一方要么开库成功，要么失败为 [isTypedConcurrentUpgradeFailure] 认的类型化失败
///   （「主程序正在升级数据」），不得出现未分类的 `SQLITE_BUSY` 等异常；
/// - 至少一方成功；
/// - 事后整库导出与单个开库方跑完的结果相同。
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v183_conc_'));
  tearDown(() => deleteTempDir(tmp));

  test(
    '主进程与 :popup 两个进程同时升级同一个 v182 库',
    () async {
      final Directory single = Directory(p.join(tmp.path, 'single'))
        ..createSync();
      materializeFixture(ReleaseFixture.v182, single);
      await openWithCurrentCode(single);
      final String expected = dumpSettledDatabaseFile(
        p.join(single.path, fushiDatabaseFileName),
      );

      final String exe = await buildOpenProcessExecutable(
        p.join(tmp.path, 'open_db_process'),
      );
      final List<_OpenProcess> processes =
          await Future.wait(<Future<_OpenProcess>>[
            _OpenProcess.start(exe, OpenRole.main),
            _OpenProcess.start(exe, OpenRole.popup),
          ]);
      try {
        for (int round = 0; round < 3; round++) {
          final Directory dir = Directory(p.join(tmp.path, 'round_$round'))
            ..createSync();
          materializeFixture(ReleaseFixture.v182, dir);

          final List<String> outcomes = await Future.wait(<Future<String>>[
            for (final _OpenProcess process in processes) process.open(dir),
          ]);
          for (final String outcome in outcomes) {
            expect(
              outcome == kOpened || outcome == kUpgradeBusy,
              isTrue,
              reason: '第 $round 轮：并发升级出现未分类的失败：$outcome',
            );
          }
          expect(
            outcomes,
            contains(kOpened),
            reason: '第 $round 轮两方都没开成：$outcomes',
          );

          // 失败的那一方（若有）下次启动照常开库：再开一次，确认库已是终态。
          await openWithCurrentCode(dir);
          expect(
            dumpSettledDatabaseFile(p.join(dir.path, fushiDatabaseFileName)),
            expected,
            reason: '第 $round 轮：并发升级后的库与单方升级的结果不同',
          );
        }
      } finally {
        await Future.wait(<Future<void>>[
          for (final _OpenProcess process in processes) process.close(),
        ]);
      }
    },
    // 先 `dart build cli` 编一次开库子进程（跑 build hook + AOT），两个角色共用产物。
    timeout: const Timeout(Duration(minutes: 10)),
  );
}

/// 一个开库子进程（协议见 `support/open_db_process.dart`）。
final class _OpenProcess {
  _OpenProcess._(this.role, this._process, this._lines, this._stderr);

  static Future<_OpenProcess> start(String exe, OpenRole role) async {
    final Process process = await Process.start(exe, <String>[role.name]);
    final StringBuffer stderrText = StringBuffer();
    process.stderr.transform(utf8.decoder).listen(stderrText.write);
    final StreamIterator<String> lines = StreamIterator<String>(
      process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    final _OpenProcess open = _OpenProcess._(role, process, lines, stderrText);
    await open._expectLine(
      (String line) => line == kOpenProcessReady,
      '就绪行 $kOpenProcessReady',
    );
    return open;
  }

  final OpenRole role;
  final Process _process;
  final StreamIterator<String> _lines;
  final StringBuffer _stderr;

  /// 让子进程按自己的角色开一次 [dir] 里的库，返回结果行。
  Future<String> open(Directory dir) async {
    _process.stdin.writeln(dir.path);
    await _process.stdin.flush();
    final String line = await _expectLine(
      (String line) => line.startsWith(kOpenOutcomePrefix),
      '结果行 $kOpenOutcomePrefix…',
    );
    return line.substring(kOpenOutcomePrefix.length);
  }

  /// 读到第一条满足 [accept] 的行（之前的行忽略）。
  Future<String> _expectLine(bool Function(String) accept, String what) async {
    while (await _lines.moveNext()) {
      if (accept(_lines.current)) return _lines.current;
    }
    final int code = await _process.exitCode;
    fail('${role.name} 子进程没给出$what就退出了（exit $code）：\n$_stderr');
  }

  Future<void> close() async {
    await _process.stdin.close();
    await _process.exitCode.timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        _process.kill();
        return -1;
      },
    );
  }
}
