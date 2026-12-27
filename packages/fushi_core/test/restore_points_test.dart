import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

/// 更新前还原点（设计 docs/specs/2026-11-25-auto-backup-restore-points.md 第一层）：
/// 迁移前快照（升级锁内）、不该建的场景、拍不成就拒绝升级、保留策略、离线回滚与崩溃补完、
/// 回滚与升级互斥、合并导入不建点。v183 的升级前快照与库旁旧快照收编见
/// `migration_v183/v183_framework_test.dart`。
void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_restore_points_');
  });

  tearDown(() {
    debugRestorePointRollbackStepForTesting = null;
    RestorePointStore.appVersion = null;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  String dbPath() => p.join(tmp.path, fushiDatabaseFileName);

  /// 建一个当前 schema 的真库，带一行标记数据，再把 user_version 改成 [version]。
  /// 生产口径的开库上下文：升级前拍更新前还原点（测试上下文默认不拍）。
  DatabaseHostContext snapshotting({MigrationFaultInjector? faults}) =>
      DatabaseHostContext.forTests(snapshotBeforeUpgrade: true, faults: faults);

  Future<void> seedDatabase({
    required int version,
    String marker = 'old',
  }) async {
    final FushiDatabase db = FushiDatabase(tmp.path);
    await db.customSelect('SELECT 1').get();
    await db.close();
    final sqlite3.Database raw = sqlite3.sqlite3.open(dbPath());
    raw.execute('CREATE TABLE IF NOT EXISTS rp_marker (v TEXT NOT NULL)');
    raw.execute('DELETE FROM rp_marker');
    raw.execute('INSERT INTO rp_marker (v) VALUES (?)', <Object?>[marker]);
    raw.execute('PRAGMA user_version = $version');
    raw.close();
  }

  String markerIn(String path) {
    final sqlite3.Database raw = sqlite3.sqlite3.open(
      path,
      mode: sqlite3.OpenMode.readOnly,
    );
    try {
      return raw.select('SELECT v FROM rp_marker').first.columnAt(0) as String;
    } finally {
      raw.close();
    }
  }

  Future<void> openAndQuery({MigrationFaultInjector? faults}) async {
    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: snapshotting(faults: faults),
    );
    try {
      await db.customSelect('SELECT 1').get();
    } finally {
      await db.close();
    }
  }

  RestorePointStore store() => RestorePointStore(tmp.path);

  /// 测试直接建点时的快照写入：一条原始连接 `VACUUM INTO`（生产里是迁移连接，见
  /// `takePreUpgradeRestorePoint`）。
  Future<void> vacuumLiveInto(String dest) async {
    final sqlite3.Database raw = sqlite3.sqlite3.open(dbPath());
    try {
      raw.execute('VACUUM INTO ?', <Object?>[dest]);
    } finally {
      raw.close();
    }
  }

  Future<RestorePoint> createPoint() => store().createPreUpdatePoint(
    database: RestorePointDatabase.fushi,
    fromSchema: kFushiDbSchemaVersion - 1,
    toSchema: kFushiDbSchemaVersion,
    writeSnapshot: vacuumLiveInto,
  );

  int liveUserVersion() => readSqliteUserVersionSync(dbPath());

  group('迁移前快照', () {
    test('从 v(N-1) 升级：建点，快照停在旧 schema、带着旧数据，活库升到 N', () async {
      await seedDatabase(version: kFushiDbSchemaVersion - 1);
      RestorePointStore.appVersion = '9.9.9';
      await openAndQuery();

      final List<RestorePoint> points = store().list();
      expect(points, hasLength(1));
      final RestorePoint point = points.single;
      expect(point.kind, RestorePointKind.preUpdate);
      expect(point.database, RestorePointDatabase.fushi);
      expect(point.fromSchema, kFushiDbSchemaVersion - 1);
      expect(point.toSchema, kFushiDbSchemaVersion);
      expect(point.appVersion, '9.9.9');
      expect(point.id, endsWith('-fushi-pre_update'));
      expect(point.files.single.name, fushiDatabaseFileName);
      expect(point.files.single.size, File(point.snapshotPath).lengthSync());

      expect(
        readSqliteUserVersionSync(point.snapshotPath),
        kFushiDbSchemaVersion - 1,
      );
      expect(markerIn(point.snapshotPath), 'old');
      expect(readSqliteUserVersionSync(dbPath()), kFushiDbSchemaVersion);
      // 升级成功之后的下一次开库才确认「升级完成」，标记在那之前指着这份副本。
      expect(
        store()
            .pendingUpgradePoint(
              RestorePointDatabase.fushi,
              fromSchema: kFushiDbSchemaVersion - 1,
            )
            ?.id,
        point.id,
      );
      await openAndQuery();
      expect(
        File(p.join(store().root, 'upgrade_pending.fushi.json')).existsSync(),
        isFalse,
      );
      expect(store().list(), hasLength(1));

      // 元数据的线上格式与 Rust 写的同一份（键名逐个钉住）。
      final Map<String, Object?> meta =
          jsonDecode(
                File(
                  p.join(point.directory, kRestorePointMetaFileName),
                ).readAsStringSync(),
              )
              as Map<String, Object?>;
      expect(meta.keys, <String>{
        'format',
        'kind',
        'database',
        'createdAtMs',
        'fromSchema',
        'toSchema',
        'appVersion',
        'files',
      });
    });

    test('全新库、同版本、降级都不建点', () async {
      // 全新库：文件还不存在。
      await openAndQuery();
      expect(store().list(), isEmpty);
      // 同版本：再开一次。
      await openAndQuery();
      expect(store().list(), isEmpty);
      // 降级：库比本版本新，开库被拒，什么都不建。
      final sqlite3.Database raw = sqlite3.sqlite3.open(dbPath());
      raw.execute('PRAGMA user_version = ${kFushiDbSchemaVersion + 1}');
      raw.close();
      await expectLater(
        openAndQuery(),
        throwsA(isA<FushiDatabaseDowngradeException>()),
      );
      expect(store().list(), isEmpty);
      expect(Directory(store().root).existsSync(), isFalse);
    });

    test(
      '还原点写不下（SQLITE_FULL）：拒绝升级、抛 PreUpgradeSnapshotNoSpaceException，库原样',
      () async {
        await seedDatabase(version: kFushiDbSchemaVersion - 1);
        await expectLater(
          openAndQuery(
            faults: _ThrowAt(
              MigrationFaultPoint.beforeSnapshotWrite,
              kPreUpgradeSnapshotStepId,
              sqlite3.SqliteException(
                extendedResultCode: 13,
                message: 'database or disk is full',
              ),
            ),
          ),
          throwsA(
            isA<PreUpgradeSnapshotNoSpaceException>().having(
              (PreUpgradeSnapshotNoSpaceException e) => e.dbFilePath,
              'dbFilePath',
              dbPath(),
            ),
          ),
        );
        expect(liveUserVersion(), kFushiDbSchemaVersion - 1);
        expect(markerIn(dbPath()), 'old');
        expect(store().list(), isEmpty);
        expect(
          Directory(store().root).listSync().whereType<Directory>(),
          isEmpty,
        );
      },
    );

    test('还原点目录建不出来（被同名文件占住）：拒绝升级，库原样', () async {
      await seedDatabase(version: kFushiDbSchemaVersion - 1);
      File(p.join(tmp.path, kRestorePointsDirName)).writeAsStringSync('x');
      await expectLater(openAndQuery(), throwsA(anything));
      expect(liveUserVersion(), kFushiDbSchemaVersion - 1);
      expect(
        FileSystemEntity.typeSync(p.join(tmp.path, kRestorePointsDirName)),
        FileSystemEntityType.file,
      );
      // 障碍挪开后照常拍点升级。
      File(p.join(tmp.path, kRestorePointsDirName)).deleteSync();
      await openAndQuery();
      expect(liveUserVersion(), kFushiDbSchemaVersion);
      expect(store().list(), hasLength(1));
    });

    test('合并导入走的 atFile 开库不建点', () async {
      await seedDatabase(version: kFushiDbSchemaVersion - 1);
      final Directory extracted = Directory(p.join(tmp.path, 'extracted'))
        ..createSync();
      final String copy = p.join(extracted.path, 'backup.db');
      File(dbPath()).copySync(copy);
      // 生产里合并导入用 forBackupBlob 上下文（不拍）；这里连生产口径的开关都打开，
      // 也只会落在包内库自己的目录旁，验证不会落到活库的还原点目录里。
      final FushiDatabase db = FushiDatabase.atFile(
        copy,
        hostContext: DatabaseHostContext.forTests(),
      );
      await db.customSelect('SELECT 1').get();
      await db.close();
      expect(readSqliteUserVersionSync(copy), kFushiDbSchemaVersion);
      expect(
        Directory(p.join(extracted.path, kRestorePointsDirName)).existsSync(),
        isFalse,
      );
      expect(Directory(store().root).existsSync(), isFalse);
    });
  });

  group('保留策略', () {
    test('每库只留最新 3 个更新前还原点；别的库、不认识的目录不碰，本库残留清掉', () async {
      await seedDatabase(version: kFushiDbSchemaVersion - 1);
      final Directory root = Directory(store().root)..createSync();
      final Directory srs = Directory(
        p.join(root.path, '20200101-000000-000-srs-pre_update'),
      )..createSync();
      File(p.join(srs.path, kRestorePointMetaFileName)).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'format': 1,
          'kind': 'pre_update',
          'database': 'srs',
          'createdAtMs': 1,
          'fromSchema': 40026,
          'toSchema': 40027,
          'appVersion': null,
          'files': <Object?>[],
        }),
      );
      final Directory unknown = Directory(p.join(root.path, 'user-notes'))
        ..createSync();
      final Directory partial = Directory(
        p.join(root.path, '20200101-000000-000-fushi-pre_update'),
      )..createSync();

      final List<String> created = <String>[];
      for (int i = 0; i < 5; i++) {
        created.add((await createPoint()).id);
      }
      final List<RestorePoint> kept = store().list(
        database: RestorePointDatabase.fushi,
      );
      expect(kept.map((RestorePoint e) => e.id), created.reversed.take(3));
      expect(srs.existsSync(), isTrue);
      expect(unknown.existsSync(), isTrue);
      expect(partial.existsSync(), isFalse);
    });

    test('复习库没有元数据的目录归 Rust 内核在写锁里清：Dart 修剪不删（可能正被另一进程写着）', () async {
      final Directory root = Directory(store().root)..createSync();
      final Directory srsInProgress = Directory(
        p.join(root.path, '20200101-000000-000-srs-pre_update'),
      )..createSync();
      store().prune(RestorePointDatabase.srs);
      expect(srsInProgress.existsSync(), isTrue);
    });

    test('另一方持着升级锁时不清主库残留（那可能是它正在写的点）', () async {
      await seedDatabase(version: kFushiDbSchemaVersion);
      final Directory root = Directory(store().root)..createSync();
      final Directory partial = Directory(
        p.join(root.path, '20200101-000000-000-fushi-pre_update'),
      )..createSync();
      final DatabaseUpgradeLock held = DatabaseUpgradeLock.tryAcquire(
        dbPath(),
      )!;
      try {
        store().prune(RestorePointDatabase.fushi);
        expect(partial.existsSync(), isTrue);
      } finally {
        held.release();
      }
      store().prune(RestorePointDatabase.fushi);
      expect(partial.existsSync(), isFalse);
    });

    test('待完成升级标记指着的点不被修剪，哪怕它比 3 个更新的点都旧', () async {
      await seedDatabase(version: kFushiDbSchemaVersion - 1);
      final RestorePoint pending = await createPoint();
      store().markUpgradePending(pending);
      for (int i = 0; i < 4; i++) {
        await createPoint();
      }
      final List<String> kept = <String>[
        for (final RestorePoint e in store().list(
          database: RestorePointDatabase.fushi,
        ))
          e.id,
      ];
      expect(kept, contains(pending.id));
      expect(kept, hasLength(4));
    });

    test('id 时间戳是 UTC、定宽、按字典序即按时间', () {
      expect(restorePointTimestamp(0), '19700101-000000-000');
      expect(
        restorePointTimestamp(
          DateTime.utc(2026, 11, 25, 14, 25, 30, 123).millisecondsSinceEpoch,
        ),
        '20261125-142530-123',
      );
    });
  });

  group('回滚', () {
    /// 造一个「旧版本快照」还原点 + 一份「新版本」活库（带 -wal）。
    Future<RestorePoint> seedRollbackScene() async {
      await seedDatabase(version: kFushiDbSchemaVersion - 1, marker: 'old');
      final RestorePoint point = await createPoint();
      final sqlite3.Database raw = sqlite3.sqlite3.open(dbPath());
      raw.execute('PRAGMA journal_mode=WAL');
      raw.execute('PRAGMA wal_autocheckpoint=0');
      raw.execute("UPDATE rp_marker SET v = 'new'");
      raw.execute('PRAGMA user_version = ${kFushiDbSchemaVersion + 1}');
      // 关连接会检查点并删掉 -wal；放一个残留 -wal，验证回滚把侧车一起挪走。
      raw.close();
      File('${dbPath()}-wal').writeAsStringSync('stale-wal');
      return point;
    }

    test('旧版探测改名中断：非主进程退让，主进程开库前恢复主库和复习库', () async {
      await seedDatabase(version: kFushiDbSchemaVersion, marker: 'main');
      final String srs = p.join(tmp.path, RestorePointDatabase.srs.fileName);
      final sqlite3.Database raw = sqlite3.sqlite3.open(srs);
      try {
        raw.execute('CREATE TABLE rp_marker (v TEXT NOT NULL)');
        raw.execute("INSERT INTO rp_marker VALUES ('srs')");
      } finally {
        raw.close();
      }
      for (final String path in <String>[dbPath(), srs]) {
        File(path).renameSync('$path.rollback-probe');
      }
      expect(store().hasPendingRollback, isTrue);
      final FushiDatabase popup = FushiDatabase(tmp.path, isMainProcess: false);
      final Matcher refused = throwsA(isA<V183UpgradeBusyException>());
      await expectLater(popup.customSelect('SELECT 1').get(), refused);
      await expectLater(popup.close(), refused);
      expect(File(dbPath()).existsSync(), isFalse);

      await openAndQuery();
      expect(markerIn(dbPath()), 'main');
      expect(markerIn(srs), 'srs');
      expect(store().hasPendingRollback, isFalse);
      expect(File('${dbPath()}.rollback-probe').existsSync(), isFalse);
      expect(File('$srs.rollback-probe').existsSync(), isFalse);
    });

    test('探测残留与活库并存时两份都保留，新回滚也不覆盖残留', () async {
      await seedDatabase(version: kFushiDbSchemaVersion, marker: 'preserved');
      final String probe = '${dbPath()}.rollback-probe';
      File(dbPath()).copySync(probe);
      await seedDatabase(version: kFushiDbSchemaVersion, marker: 'current');
      expect(markerIn(dbPath()), 'current');
      expect(markerIn(probe), 'preserved');
      final RestorePoint target = await createPoint();
      debugRestorePointRollbackStepForTesting = (String step) {
        if (step == 'journaled') throw StateError('crash before staging');
      };
      await expectLater(
        store().rollback(<RestorePointRollbackPlan>[
          RestorePointRollbackPlan(target: target),
        ]),
        throwsStateError,
      );
      expect(markerIn(dbPath()), 'current');
      expect(markerIn(probe), 'preserved');
    });

    test('恢复回滚前还原点时保留只在真实 WAL 中提交的写入', () async {
      await seedDatabase(version: kFushiDbSchemaVersion - 1, marker: 'old');
      final RestorePoint target = await createPoint();
      // 在另一份库里提交，趁连接未关复制主文件和 WAL，模拟进程退出时未做检查点。
      final String writerPath = p.join(tmp.path, 'writer.db');
      File(dbPath()).copySync(writerPath);
      final sqlite3.Database raw = sqlite3.sqlite3.open(writerPath);
      try {
        raw.execute('PRAGMA journal_mode=WAL');
        raw.execute('PRAGMA wal_autocheckpoint=0');
        raw.execute('PRAGMA wal_checkpoint(TRUNCATE)');
        raw.execute("UPDATE rp_marker SET v = 'committed-in-wal'");
        final File wal = File('$writerPath-wal');
        expect(wal.lengthSync(), greaterThan(32));
        final String mainOnly = p.join(tmp.path, 'main-only.db');
        File(writerPath).copySync(mainOnly);
        expect(markerIn(mainOnly), 'old');
        File(writerPath).copySync(dbPath());
        wal.copySync('${dbPath()}-wal');
      } finally {
        raw.close();
      }

      expect(store().libraryReplacedAt(), isNull, reason: '还没替换过库');
      final RestorePoint before = (await store().rollback(
        <RestorePointRollbackPlan>[RestorePointRollbackPlan(target: target)],
      )).single;
      expect(markerIn(dbPath()), 'old');
      expect(File('${before.snapshotPath}-wal').lengthSync(), greaterThan(32));
      expect(before.kind, RestorePointKind.preRollback);
      // 受管文件回收器据此留住替换之前才入库的内容；过了保留期就不再留。
      expect(store().libraryReplacedAt(), before.createdAt);
      expect(
        store().libraryReplacedAt(
          now: before.createdAt.add(const Duration(days: 31)),
        ),
        isNull,
      );
      await store().rollback(<RestorePointRollbackPlan>[
        RestorePointRollbackPlan(target: before),
      ]);
      expect(File('${dbPath()}-wal').existsSync(), isFalse);
      expect(markerIn(dbPath()), 'committed-in-wal');
      expect(liveUserVersion(), kFushiDbSchemaVersion - 1);
      expect(store().hasPendingRollback, isFalse);
    });

    test('换回快照；当前库连同侧车进回滚前还原点；之后能正常开库', () async {
      final RestorePoint target = await seedRollbackScene();
      expect(
        store().compatibleMainDatabasePoints().map((RestorePoint e) => e.id),
        <String>[target.id],
      );

      final List<RestorePoint> backups = await store().rollback(
        <RestorePointRollbackPlan>[RestorePointRollbackPlan(target: target)],
      );

      expect(markerIn(dbPath()), 'old');
      expect(File('${dbPath()}-wal').existsSync(), isFalse);
      expect(backups, hasLength(1));
      final RestorePoint backup = backups.single;
      expect(backup.kind, RestorePointKind.preRollback);
      expect(backup.fromSchema, kFushiDbSchemaVersion + 1);
      expect(
        backup.files.map((RestorePointFile f) => f.name),
        containsAll(<String>[
          fushiDatabaseFileName,
          '$fushiDatabaseFileName-wal',
        ]),
      );
      expect(store().hasPendingRollback, isFalse);
      // 目标还原点还在（复制，不是挪走），可以再回滚一次。
      expect(File(target.snapshotPath).existsSync(), isTrue);

      // 换回来的库按普通升级路径打开（会再建一个更新前还原点）。
      await openAndQuery();
      expect(readSqliteUserVersionSync(dbPath()), kFushiDbSchemaVersion);
      expect(markerIn(dbPath()), 'old');
    });

    for (final String crashAfter in <String>[
      'journaled',
      'staged',
      'moved',
      'copied',
    ]) {
      test('崩在「$crashAfter」之后：下次开库前补完', () async {
        final RestorePoint target = await seedRollbackScene();
        debugRestorePointRollbackStepForTesting = (String step) {
          if (step == crashAfter) throw StateError('crash after $step');
        };
        await expectLater(
          store().rollback(<RestorePointRollbackPlan>[
            RestorePointRollbackPlan(target: target),
          ]),
          throwsStateError,
        );
        debugRestorePointRollbackStepForTesting = null;
        expect(store().hasPendingRollback, isTrue);

        // 下次启动：_openDb 先补完回滚，再按普通升级路径开库。
        await openAndQuery();

        expect(store().hasPendingRollback, isFalse);
        expect(markerIn(dbPath()), 'old');
        final List<RestorePoint> backups = store()
            .list(database: RestorePointDatabase.fushi)
            .where((RestorePoint e) => e.kind == RestorePointKind.preRollback)
            .toList();
        expect(backups, hasLength(1));
        expect(markerIn(backups.single.snapshotPath), 'new');
      });
    }

    /// 活库里的标记（先删掉场景里那份假的 `-wal`，否则只读连接会去读它）。
    String markerWithoutStaleWal() {
      File('${dbPath()}-wal').deleteSync();
      return markerIn(dbPath());
    }

    /// 没有回滚前还原点目录（含没写完元数据的）残留。
    bool noPreRollbackDirs() {
      final Directory root = Directory(store().root);
      return !root.existsSync() ||
          root.listSync().whereType<Directory>().every(
            (Directory d) => !d.path.contains('-pre_rollback'),
          );
    }

    test('复制快照失败（快照中途没了 / 空间不够）：退回原样、报错，活库与侧车都在原处', () async {
      final RestorePoint target = await seedRollbackScene();
      debugRestorePointRollbackStepForTesting = (String step) {
        if (step == 'journaled') File(target.snapshotPath).deleteSync();
      };
      await expectLater(
        store().rollback(<RestorePointRollbackPlan>[
          RestorePointRollbackPlan(target: target),
        ]),
        throwsA(isA<FileSystemException>()),
      );
      debugRestorePointRollbackStepForTesting = null;
      expect(File('${dbPath()}-wal').readAsStringSync(), 'stale-wal');
      expect(markerWithoutStaleWal(), 'new');
      expect(File('${dbPath()}.rollback-tmp').existsSync(), isFalse);
      expect(store().hasPendingRollback, isFalse);
      expect(noPreRollbackDirs(), isTrue);
    });

    test('崩在中途、补完时复制失败：退回原样、删日志，不在原处留空位', () async {
      final RestorePoint target = await seedRollbackScene();
      debugRestorePointRollbackStepForTesting = (String step) {
        if (step == 'journaled') throw StateError('crash after $step');
      };
      await expectLater(
        store().rollback(<RestorePointRollbackPlan>[
          RestorePointRollbackPlan(target: target),
        ]),
        throwsStateError,
      );
      debugRestorePointRollbackStepForTesting = null;
      File(target.snapshotPath).deleteSync();

      await store().settleBeforeOpen();

      expect(store().hasPendingRollback, isFalse);
      expect(File('${dbPath()}-wal').readAsStringSync(), 'stale-wal');
      expect(markerWithoutStaleWal(), 'new');
      expect(noPreRollbackDirs(), isTrue);
    });

    test('活库已挪走、临时副本却丢了：补完时把活库挪回原处，不放行开库建空库', () async {
      final RestorePoint target = await seedRollbackScene();
      debugRestorePointRollbackStepForTesting = (String step) {
        if (step == 'moved') throw StateError('crash after $step');
      };
      await expectLater(
        store().rollback(<RestorePointRollbackPlan>[
          RestorePointRollbackPlan(target: target),
        ]),
        throwsStateError,
      );
      debugRestorePointRollbackStepForTesting = null;
      expect(File(dbPath()).existsSync(), isFalse);
      File('${dbPath()}.rollback-tmp').deleteSync();

      await store().settleBeforeOpen();

      expect(store().hasPendingRollback, isFalse);
      expect(File('${dbPath()}-wal').readAsStringSync(), 'stale-wal');
      expect(markerWithoutStaleWal(), 'new');
      expect(noPreRollbackDirs(), isTrue);
    });

    test('崩在「moved」之后、旁边还躺着改名前的 hibiki.db：不当成只有旧库拒掉，照样补完', () async {
      final RestorePoint target = await seedRollbackScene();
      File(
        p.join(tmp.path, legacyHibikiDatabaseFileName),
      ).writeAsStringSync('stale pre-rename library');
      debugRestorePointRollbackStepForTesting = (String step) {
        if (step == 'moved') throw StateError('crash after $step');
      };
      await expectLater(
        store().rollback(<RestorePointRollbackPlan>[
          RestorePointRollbackPlan(target: target),
        ]),
        throwsStateError,
      );
      debugRestorePointRollbackStepForTesting = null;
      expect(File(dbPath()).existsSync(), isFalse);

      await openAndQuery();

      expect(store().hasPendingRollback, isFalse);
      expect(markerIn(dbPath()), 'old');
    });

    test('另一进程正持升级锁（在升级）：回滚拒绝、什么都不动', () async {
      final RestorePoint target = await seedRollbackScene();
      final DatabaseUpgradeLock held = DatabaseUpgradeLock.tryAcquire(
        dbPath(),
      )!;
      try {
        await expectLater(
          store().rollback(<RestorePointRollbackPlan>[
            RestorePointRollbackPlan(target: target),
          ]),
          throwsA(isA<V183UpgradeBusyException>()),
        );
      } finally {
        held.release();
      }
      expect(markerIn(dbPath()), 'new');
      expect(store().hasPendingRollback, isFalse);
    });

    test('回滚日志在时非主进程（:popup）拒绝开库，不在原处建空库', () async {
      final RestorePoint target = await seedRollbackScene();
      Directory(store().root).createSync(recursive: true);
      File(
        p.join(store().root, kRestorePointRollbackJournalFileName),
      ).writeAsStringSync('{}');
      File(dbPath()).renameSync('${dbPath()}.moved');
      final FushiDatabase popup = FushiDatabase(tmp.path, isMainProcess: false);
      final Matcher refused = throwsA(
        isA<V183UpgradeBusyException>().having(
          (V183UpgradeBusyException e) => e.segmentId,
          'segmentId',
          kDatabaseRollbackStepId,
        ),
      );
      await expectLater(popup.customSelect('SELECT 1').get(), refused);
      // 开库器本身失败时 drift 的 LazyDatabase.close 把同一个失败再抛一次（没有连接可关）。
      await expectLater(popup.close(), refused);
      expect(File(dbPath()).existsSync(), isFalse);
      expect(target.id, isNotEmpty);
    });

    test('回滚作废上次升级的「待完成」标记：换回来的库再升级要重拍', () async {
      final RestorePoint target = await seedRollbackScene();
      store().markUpgradePending(target);
      await store().rollback(<RestorePointRollbackPlan>[
        RestorePointRollbackPlan(target: target),
      ]);
      expect(
        store().pendingUpgradePoint(
          RestorePointDatabase.fushi,
          fromSchema: target.fromSchema,
        ),
        isNull,
      );
      await openAndQuery();
      expect(
        store()
            .list(database: RestorePointDatabase.fushi)
            .where((RestorePoint e) => e.kind == RestorePointKind.preUpdate),
        hasLength(2),
      );
    });

    test('目标快照坏了：什么都不动', () async {
      final RestorePoint target = await seedRollbackScene();
      File(target.snapshotPath).writeAsStringSync('not a database');
      await expectLater(
        store().rollback(<RestorePointRollbackPlan>[
          RestorePointRollbackPlan(target: target),
        ]),
        throwsA(anything),
      );
      expect(markerIn(dbPath()), 'new');
      expect(store().hasPendingRollback, isFalse);
    });

    test('复习库配对：同一次更新建的点、且复习库还停在那次升到的 schema 才配对', () async {
      final RestorePoint main = await seedRollbackScene();
      final Directory srsPoint = Directory(
        p.join(store().root, '29990101-000000-000-srs-pre_update'),
      )..createSync();
      final String srsSnap = p.join(srsPoint.path, 'srs4.db');
      sqlite3.sqlite3.open(srsSnap)
        ..execute('CREATE TABLE srs_meta (key TEXT PRIMARY KEY, value TEXT)')
        ..execute("INSERT INTO srs_meta VALUES ('schema', '40026')")
        ..close();
      File(p.join(srsPoint.path, kRestorePointMetaFileName)).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'format': 1,
          'kind': 'pre_update',
          'database': 'srs',
          'createdAtMs': main.createdAtMs + 1000,
          'fromSchema': 40026,
          'toSchema': 40027,
          'appVersion': null,
          'files': <Object?>[
            <String, Object?>{'name': 'srs4.db', 'size': 1},
          ],
        }),
      );
      // 没有活的复习库：不配对。
      expect(store().companionSrsPoint(main), isNull);
      final String live = p.join(tmp.path, 'srs4.db');
      sqlite3.sqlite3.open(live)
        ..execute('CREATE TABLE srs_meta (key TEXT PRIMARY KEY, value TEXT)')
        ..execute("INSERT INTO srs_meta VALUES ('schema', '40027')")
        ..close();
      expect(
        store().companionSrsPoint(main)?.database,
        RestorePointDatabase.srs,
      );
      // 不是「更新前」点（例如回滚前点）：不配对。
      final RestorePoint notPreUpdate = RestorePoint(
        id: main.id,
        directory: main.directory,
        kind: RestorePointKind.preRollback,
        database: main.database,
        createdAtMs: main.createdAtMs,
        fromSchema: main.fromSchema,
        toSchema: main.toSchema,
        files: main.files,
      );
      expect(store().companionSrsPoint(notPreUpdate), isNull);
      // 复习库之后又被升过：不配对。
      sqlite3.sqlite3.open(live)
        ..execute("UPDATE srs_meta SET value = '40028'")
        ..close();
      expect(store().companionSrsPoint(main), isNull);
    });
  });
}

/// 在 [point] / [stepId] 抛指定的 [error]（模拟该处的具体失败，如 `SQLITE_FULL`）。
final class _ThrowAt implements MigrationFaultInjector {
  _ThrowAt(this.point, this.stepId, this.error);

  final MigrationFaultPoint point;
  final String stepId;
  final Exception error;

  @override
  void reached(MigrationFaultPoint point, String stepId, {String? label}) {
    if (point == this.point && stepId == this.stepId) throw error;
  }
}
