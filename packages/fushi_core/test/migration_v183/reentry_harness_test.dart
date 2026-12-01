import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show fushiDatabaseFileName;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'support/fixture_db.dart';
import 'support/reentry_harness.dart';

/// [expectCrashReentrant] 自身既能判绿也能判红。
///
/// 被测对象是一个照设计 §2.2 段账本协议写的玩具迁移（直接在 v182 fixture 上跑原始 SQL）：
/// 每段一个事务、第一条语句 `INSERT OR IGNORE` 本段账本行、影响 0 行就整段跳过。第二段
/// 故意写成不幂等的改写（值后追加一个字符），只有账本能挡住它被做两次。
/// - 按协议写：在任何注入点崩溃后重跑，结果都与一次跑完逐字节相同 → 判定通过；
/// - 去掉账本：在第二段提交后崩溃再重跑，第二段被做两次 → 判定必须失败；
/// - 注入点没被经过（迁移不抛就跑完）→ 判定必须失败。
///
/// 这也是 P0 段执行器的可执行规格：真实执行器接上 `MigrationFaultInjector` 后，
/// `crash_reentry_test.dart` 用同一个判定跑真实的 v183。
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_reentry_'));
  tearDown(() => deleteTempDir(tmp));

  test('按段账本协议写的迁移：每个注入点崩溃后重跑都与一次跑完相同', () async {
    await expectCrashReentrant<_ToyPoint>(
      fixture: ReleaseFixture.v182,
      workDir: tmp,
      faultPoints: _ToyPoint.all,
      volatileColumns: const <String>{'toy_migration_segments.completed_at'},
      upgrade: (Directory dir, _ToyPoint? crashAt) async =>
          _toyUpgrade(dir, crashAt, useLedger: true),
    );
  });

  test('按 §2.5 失败契约隔离 Exception 的步骤：注入的崩溃照样上抛、判定通过', () async {
    // 执行器对 retryByConsumer 的步骤把 Exception 隔离进 report.failed、接着跑下一段；
    // 注入的崩溃是 Error，必须穿过这层隔离，否则它会被当成普通失败吞掉、不再是崩溃。
    await expectCrashReentrant<_ToyPoint>(
      fixture: ReleaseFixture.v182,
      workDir: tmp,
      faultPoints: _ToyPoint.all,
      volatileColumns: const <String>{'toy_migration_segments.completed_at'},
      upgrade: (Directory dir, _ToyPoint? crashAt) async =>
          _toyUpgrade(dir, crashAt, useLedger: true, isolateExceptions: true),
    );
  });

  test('不记账本的迁移：判定失败（第二段被做两次）', () async {
    await expectLater(
      expectCrashReentrant<_ToyPoint>(
        fixture: ReleaseFixture.v182,
        workDir: tmp,
        faultPoints: const <_ToyPoint>[
          _ToyPoint(_ToySegment.rewrite, _ToyPhase.afterCommit),
        ],
        upgrade: (Directory dir, _ToyPoint? crashAt) async =>
            _toyUpgrade(dir, crashAt, useLedger: false),
      ),
      throwsA(isA<TestFailure>()),
    );
  });

  test('注入点没被经过：判定失败', () async {
    await expectLater(
      expectCrashReentrant<_ToyPoint>(
        fixture: ReleaseFixture.v182,
        workDir: tmp,
        faultPoints: const <_ToyPoint>[
          _ToyPoint(_ToySegment.rewrite, _ToyPhase.beforeCommit),
        ],
        upgrade: (Directory dir, _ToyPoint? crashAt) async =>
            _toyUpgrade(dir, null, useLedger: true),
      ),
      throwsA(isA<TestFailure>()),
    );
  });

  group('额外状态（升级前快照这类「只做一次」的副本）纳入比较', () {
    // 玩具快照：升级开始前把整库导出抄进 snap.txt。正确写法是「已存在就不重做」——上次
    // 中途崩溃时它已经是升级前的唯一可信副本；错误写法每次都重做，重开时会把迁移了一半的
    // 库抄成「快照」。
    String snapshotState(Directory dir) =>
        File(p.join(dir.path, 'snap.txt')).readAsStringSync();

    void upgradeWithSnapshot(
      Directory dir,
      _ToyPoint? crashAt, {
      required bool redoSnapshot,
    }) {
      final File snap = File(p.join(dir.path, 'snap.txt'));
      if (redoSnapshot || !snap.existsSync()) {
        snap.writeAsStringSync(
          dumpDatabaseFile(
            p.join(dir.path, fushiDatabaseFileName),
            volatileColumns: const <String>{},
          ),
        );
      }
      _toyUpgrade(dir, crashAt, useLedger: true);
    }

    test('快照已存在就不重做：判定通过', () async {
      await expectCrashReentrant<_ToyPoint>(
        fixture: ReleaseFixture.v182,
        workDir: tmp,
        faultPoints: _ToyPoint.all,
        volatileColumns: const <String>{'toy_migration_segments.completed_at'},
        extraState: <String, String Function(Directory dbDir)>{
          'snapshot': snapshotState,
        },
        upgrade: (Directory dir, _ToyPoint? crashAt) async =>
            upgradeWithSnapshot(dir, crashAt, redoSnapshot: false),
      );
    });

    test('重开时重做快照：判定失败', () async {
      await expectLater(
        expectCrashReentrant<_ToyPoint>(
          fixture: ReleaseFixture.v182,
          workDir: tmp,
          faultPoints: const <_ToyPoint>[
            _ToyPoint(_ToySegment.rewrite, _ToyPhase.afterCommit),
          ],
          volatileColumns: const <String>{
            'toy_migration_segments.completed_at',
          },
          extraState: <String, String Function(Directory dbDir)>{
            'snapshot': snapshotState,
          },
          upgrade: (Directory dir, _ToyPoint? crashAt) async =>
              upgradeWithSnapshot(dir, crashAt, redoSnapshot: true),
        ),
        throwsA(isA<TestFailure>()),
      );
    });
  });

  group('宿主文件步骤（文件树纳入比较）', () {
    // 玩具宿主步骤：把 <dir>/src.txt 搬进 <dir>/dst/，库里记一条完成。
    // 正确写法（设计 §2.5）：复制成暂存件 → 库里记完成 → 转正暂存件 → 删源；后两步每次
    // 启动都补跑，各自幂等、互不依赖。三个注入点与 `host_steps.dart` 执行器的
    // hostStepAfterPrepare / hostStepAfterCommit / hostStepBeforeSourceDelete 一一对应。
    void prepare(Directory dir) =>
        File(p.join(dir.path, 'src.txt')).writeAsStringSync('payload');

    Future<void> moveStep(
      Directory dir,
      _ToyHostPhase? crashAt, {
      required _ToyHostWriting writing,
    }) async {
      final File src = File(p.join(dir.path, 'src.txt'));
      final File staged = File(p.join(dir.path, 'dst', 'src.txt.staged'));
      final File dst = File(p.join(dir.path, 'dst', 'src.txt'));
      final sqlite3.Database db = sqlite3.sqlite3.open(
        p.join(dir.path, fushiDatabaseFileName),
      );
      void reached(_ToyHostPhase phase) {
        if (crashAt == phase) throw InjectedMigrationCrash(phase);
      }

      try {
        db.execute(
          'CREATE TABLE IF NOT EXISTS toy_host_steps (id TEXT PRIMARY KEY)',
        );
        final bool done = db
            .select("SELECT 1 FROM toy_host_steps WHERE id = 'move'")
            .isNotEmpty;
        if (writing == _ToyHostWriting.deleteSourceFirst) {
          if (done) return;
          final String content = src.existsSync() ? src.readAsStringSync() : '';
          if (src.existsSync()) src.deleteSync();
          reached(_ToyHostPhase.afterCopy);
          dst.parent.createSync(recursive: true);
          dst.writeAsStringSync(content);
          db.execute("INSERT INTO toy_host_steps VALUES ('move')");
          return;
        }
        if (!done) {
          staged.parent.createSync(recursive: true);
          src.copySync(staged.path);
          reached(_ToyHostPhase.afterCopy);
          db.execute("INSERT INTO toy_host_steps VALUES ('move')");
          reached(_ToyHostPhase.afterCommit);
        }
        // 已提交：转正暂存件（重入时接着做完）。
        bool promotedNow = false;
        if (staged.existsSync()) {
          staged.renameSync(dst.path);
          promotedNow = true;
        }
        reached(_ToyHostPhase.beforeSourceDelete);
        // 删源：正确写法只看源在不在；错误写法以「这次真的转正了」为前提。
        final bool mayRemove =
            writing == _ToyHostWriting.correct || promotedNow;
        if (mayRemove && src.existsSync()) src.deleteSync();
      } finally {
        db.close();
      }
    }

    test('复制 → 提交 → 转正 → 删源：各点崩溃后重跑与一次跑完相同', () async {
      await expectCrashReentrant<_ToyHostPhase>(
        fixture: ReleaseFixture.v182,
        workDir: tmp,
        faultPoints: _ToyHostPhase.values,
        fileTree: fileTreeDigest,
        prepare: prepare,
        upgrade: (Directory dir, _ToyHostPhase? crashAt) =>
            moveStep(dir, crashAt, writing: _ToyHostWriting.correct),
      );
    });

    test('先删源再复制：判定失败', () async {
      await expectLater(
        expectCrashReentrant<_ToyHostPhase>(
          fixture: ReleaseFixture.v182,
          workDir: tmp,
          faultPoints: const <_ToyHostPhase>[_ToyHostPhase.afterCopy],
          fileTree: fileTreeDigest,
          prepare: prepare,
          upgrade: (Directory dir, _ToyHostPhase? crashAt) => moveStep(
            dir,
            crashAt,
            writing: _ToyHostWriting.deleteSourceFirst,
          ),
        ),
        throwsA(isA<TestFailure>()),
      );
    });

    test('删源依赖暂存件还在：判定失败（转正后、删源前崩溃，源永远留着）', () async {
      await expectLater(
        expectCrashReentrant<_ToyHostPhase>(
          fixture: ReleaseFixture.v182,
          workDir: tmp,
          faultPoints: const <_ToyHostPhase>[_ToyHostPhase.beforeSourceDelete],
          fileTree: fileTreeDigest,
          prepare: prepare,
          upgrade: (Directory dir, _ToyHostPhase? crashAt) => moveStep(
            dir,
            crashAt,
            writing: _ToyHostWriting.removeSourceOnlyAfterPromote,
          ),
        ),
        throwsA(isA<TestFailure>()),
      );
    });
  });
}

enum _ToySegment { insert, rewrite, delete }

enum _ToyPhase { beforeCommit, afterCommit }

/// 玩具宿主步骤的崩溃点：复制后 / 库提交后 / 转正后删源前（设计 §7.4）。
enum _ToyHostPhase { afterCopy, afterCommit, beforeSourceDelete }

/// 玩具宿主步骤的写法。
enum _ToyHostWriting {
  /// 复制 → 提交 → 转正 → 删源，收尾两步各自幂等、互不依赖。
  correct,

  /// 先删源再复制：复制前崩溃就永久丢文件。
  deleteSourceFirst,

  /// 删源以「本次真的转正了暂存件」为前提：转正后、删源前崩溃，源永远留着。
  removeSourceOnlyAfterPromote,
}

final class _ToyPoint {
  const _ToyPoint(this.segment, this.phase);

  static final List<_ToyPoint> all = <_ToyPoint>[
    for (final _ToySegment s in _ToySegment.values)
      for (final _ToyPhase ph in _ToyPhase.values) _ToyPoint(s, ph),
  ];

  final _ToySegment segment;
  final _ToyPhase phase;

  @override
  String toString() => '${segment.name}/${phase.name}';
}

/// 三段玩具迁移：插入一个键 → 给它的值追加 `+`（不幂等）→ 删掉另一个键。
///
/// [isolateExceptions] 模拟执行器对 `retryByConsumer` 步骤的失败策略：段里抛的
/// [Exception] 记成失败、接着跑下一段；[Error]（含注入的崩溃）原样上抛。
void _toyUpgrade(
  Directory dir,
  _ToyPoint? crashAt, {
  required bool useLedger,
  bool isolateExceptions = false,
}) {
  final sqlite3.Database db = sqlite3.sqlite3.open(
    p.join(dir.path, fushiDatabaseFileName),
  );
  try {
    db.execute(
      'CREATE TABLE IF NOT EXISTS toy_migration_segments ('
      'segment_id TEXT NOT NULL PRIMARY KEY, completed_at INTEGER NOT NULL)',
    );
    void runSegment(_ToySegment segment) {
      db.execute('BEGIN IMMEDIATE');
      try {
        if (useLedger) {
          db.execute(
            'INSERT OR IGNORE INTO toy_migration_segments VALUES (?, ?)',
            <Object?>[segment.name, DateTime.now().microsecondsSinceEpoch],
          );
          if (db.updatedRows == 0) {
            db.execute('COMMIT');
            return;
          }
        }
        switch (segment) {
          case _ToySegment.insert:
            db.execute(
              "INSERT OR IGNORE INTO preferences (key, value, updated_at) "
              "VALUES ('toy_key', 's:v', 0)",
            );
            db.execute(
              "INSERT OR IGNORE INTO preferences (key, value, updated_at) "
              "VALUES ('toy_doomed', 's:x', 0)",
            );
          case _ToySegment.rewrite:
            db.execute(
              "UPDATE preferences SET value = value || '+' WHERE key = 'toy_key'",
            );
          case _ToySegment.delete:
            db.execute("DELETE FROM preferences WHERE key = 'toy_doomed'");
        }
        if (crashAt?.segment == segment &&
            crashAt?.phase == _ToyPhase.beforeCommit) {
          throw InjectedMigrationCrash(crashAt!);
        }
        db.execute('COMMIT');
      } on Object {
        if (!db.autocommit) db.execute('ROLLBACK');
        rethrow;
      }
      if (crashAt?.segment == segment &&
          crashAt?.phase == _ToyPhase.afterCommit) {
        throw InjectedMigrationCrash(crashAt!);
      }
    }

    for (final _ToySegment segment in _ToySegment.values) {
      try {
        runSegment(segment);
      } on Exception {
        if (!isolateExceptions) rethrow;
        // 隔离进「失败」、接着跑下一段（注入的崩溃是 Error，不会走到这里）。
      }
    }
  } finally {
    db.close();
  }
}
