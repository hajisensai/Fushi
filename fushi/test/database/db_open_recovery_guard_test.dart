import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

/// Source-scan guard locking the TODO-905 robust-open invariants into the
/// database.dart open path so a later refactor can't silently regress to the
/// naive "createInBackground + bare PRAGMA journal_mode=WAL, no recovery"
/// version that caused the永远打不开 death loop.
void main() {
  late String src;

  setUpAll(() {
    // Test cwd is fushi/; the DB lives in the sibling fushi_core package.
    final File f = File(
      '../packages/fushi_core/lib/src/database/database.dart',
    );
    expect(f.existsSync(), isTrue, reason: 'database.dart must be reachable');
    src = f.readAsStringSync();
  });

  test('open path runs WAL/sidecar recovery, not a bare WAL pragma', () {
    final String code = maskComments(src);
    // F8：开库只有一条路——后台 isolate 里的单次打开（_openFushiDatabase →
    // _openSqliteWithRecovery），_openDb / _openDbFile 都经它。
    for (final String signature in <String>[
      'LazyDatabase _openDb(',
      'LazyDatabase _openDbFile(',
    ]) {
      expect(
        methodBody(code, signature),
        contains('_openFushiDatabase('),
        reason: '$signature must route through the single background open',
      );
    }
    expect(
      methodBody(code, 'Future<void> _fushiDbIsolateMain('),
      contains('_openSqliteWithRecovery('),
      reason: 'the open isolate must run the recovery ladder',
    );
    // 第二条开库生命周期（drift 自己的 createInBackground 再开一次）是 BUG-4954 那一类
    // 失败（「探测过了、后台连接撞上侧车错误」）出现的位置，整份文件不许再有。
    expect(
      code.contains('createInBackground'),
      isFalse,
      reason:
          'drift must serve the connection the recovery ladder opened, '
          'never re-open the file itself',
    );
  });

  test('the caller isolate never opens sqlite itself (single open, F8)', () {
    final String code = maskComments(src);
    // 所有真正打开文件的调用只能出现在开库 isolate 里跑的两个函数中：恢复阶梯
    // （Layer 1 的裸连接）与配置好的连接。调用方 isolate 上不再有同步探测连接。
    final int total = RegExp(
      r'sqlite3\.sqlite3\.open\(',
    ).allMatches(code).length;
    final int inIsolate =
        RegExp(r'sqlite3\.sqlite3\.open\(')
            .allMatches(
              methodBody(
                code,
                'Future<sqlite3.Database> _openSqliteWithRecovery(',
              ),
            )
            .length +
        RegExp(r'sqlite3\.sqlite3\.open\(')
            .allMatches(
              methodBody(code, 'sqlite3.Database _openConfiguredSqlite('),
            )
            .length;
    expect(inIsolate, greaterThan(0));
    expect(
      total,
      inIsolate,
      reason:
          'every sqlite open of fushi.db must happen inside the open isolate',
    );
  });

  test('Layer 1 checkpoint runs BEFORE any sidecar deletion (red line #1)', () {
    final int checkpointIdx = src.indexOf('wal_checkpoint(TRUNCATE)');
    final int rebuildIdx = src.indexOf('_rebuildSidecar');
    expect(
      checkpointIdx,
      greaterThan(0),
      reason: 'Layer 1 must checkpoint the WAL into the main db',
    );
    expect(
      rebuildIdx,
      greaterThan(0),
      reason: 'Layer 2 sidecar rebuild must exist',
    );
    expect(
      checkpointIdx,
      lessThan(rebuildIdx),
      reason:
          'checkpoint(TRUNCATE) must be defined/run before the sidecar '
          'rebuild so committed WAL frames are never lost (red line #1)',
    );
  });

  test(
    'sidecar rebuild deletes ONLY -wal/-shm, never the main .db (red line #2)',
    () {
      // Isolate the _rebuildSidecar body.
      final int start = src.indexOf('Future<void> _rebuildSidecar');
      expect(start, greaterThan(0));
      final String body = src.substring(start, start + 1400);
      expect(
        body.contains("File('\$path-wal')"),
        isTrue,
        reason: 'must target the -wal sidecar',
      );
      expect(
        body.contains("File('\$path-shm')"),
        isTrue,
        reason: 'must target the -shm sidecar',
      );
      expect(
        body.contains('.corrupt-bak-'),
        isTrue,
        reason: 'must snapshot before deleting (D1)',
      );
      // The deletions must be on the sidecar File handles, NEVER on dbFile.
      expect(
        RegExp(r'dbFile\s*\.\s*delete').hasMatch(body),
        isFalse,
        reason: 'the main .db file must NEVER be deleted (red line #2)',
      );
    },
  );

  test('a dedicated unrecoverable exception breaks the retry loop', () {
    expect(
      src.contains('class FushiDatabaseUnrecoverableException'),
      isTrue,
      reason:
          'app layer needs a recognisable terminal type so Retry stops '
          'looping (no new infinite loop)',
    );
    // BUG-5076：终态异常一律经 `_terminalOpenFailure` 构造（kind 由唯一判据
    // `classifyFushiDatabaseOpenFailure` 定），不再在各层手写构造。
    expect(src.contains('throw _terminalOpenFailure('), isTrue);
    expect(
      RegExp(
        r'_terminalOpenFailure\([\s\S]{0,200}FushiDatabaseUnrecoverableException\(',
      ).hasMatch(src),
      isTrue,
    );
  });

  test('the :popup process is gated out of sidecar deletion (D3)', () {
    expect(
      src.contains('allowSidecarDelete'),
      isTrue,
      reason: 'recovery must gate sidecar deletion per-process',
    );
    expect(
      src.contains('isMainProcess'),
      isTrue,
      reason: 'the FushiDatabase constructor must thread the process role',
    );
  });
}
