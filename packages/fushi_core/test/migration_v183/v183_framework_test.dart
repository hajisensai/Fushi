import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_core/src/database/migrations/v183/i1_audiobook_identity_sql.dart'
    show audiobookIdentityTriggers;
import 'package:fushi_core/src/database/migrations/v183/z99_verify.dart'
    show verifyV183RetiredPrefsGone;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

/// 第 3 批 P0 的 v183 框架：段账本、`PendingSegment` 门、`s01/ddl` 与新装库结构一致、
/// 升级前快照、故障注入后可重入、`z99/verify` 的退役键断言、受管文件触发器。
///
/// 段的数据回填由各项 PR 自己的测试覆盖；这里只验框架。
void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_v183_framework_');
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {
      // Windows 句柄延迟释放：残留临时目录无害。
    }
  });

  String dbPath() => p.join(tmp.path, fushiDatabaseFileName);

  RestorePointStore store() => RestorePointStore(tmp.path);

  /// 主库的更新前还原点（新的在前）。
  List<RestorePoint> preUpdatePoints() => <RestorePoint>[
    for (final RestorePoint point in store().list(
      database: RestorePointDatabase.fushi,
    ))
      if (point.kind == RestorePointKind.preUpdate) point,
  ];

  /// 还原点目录里没写完元数据的残留目录。
  List<String> partialPointDirs() {
    final Directory root = Directory(store().root);
    if (!root.existsSync()) return const <String>[];
    return <String>[
      for (final Directory d in root.listSync().whereType<Directory>())
        if (!File(p.join(d.path, kRestorePointMetaFileName)).existsSync())
          p.basename(d.path),
    ];
  }

  int snapshotUserVersion() {
    final sqlite3.Database snap = sqlite3.sqlite3.open(
      preUpdatePoints().single.snapshotPath,
    );
    try {
      return snap.select('PRAGMA user_version').single.values.single! as int;
    } finally {
      snap.close();
    }
  }

  bool snapshotHasTable(String table) {
    final sqlite3.Database snap = sqlite3.sqlite3.open(
      preUpdatePoints().single.snapshotPath,
    );
    try {
      return snap.select(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
        <Object>[table],
      ).isNotEmpty;
    } finally {
      snap.close();
    }
  }

  /// 开库直到迁移结束（或抛）。按目录开的库走生产的 drift 后台连接：v183 的升级拒绝
  /// （[V183UpgradeRefusal]）必须由开库拦截器剥回原类型到达调用方，这里只认类型，不按
  /// 字符串兜底——包在 `DriftRemoteException` 里就是红。
  Matcher throwsTyped<T>() => throwsA(isA<T>());

  /// 账本里登记项（`s00/ledger` + [kV183Steps]）的那几行。段组在升级路径上另有展开段
  /// 的行（`d2/<表>` 等），口径见 segments.dart 库文档；登记项 id 两条路径都在。
  List<String> registeredIds(List<String> ledger) {
    final Set<String> registered = <String>{
      kV183LedgerSegmentId,
      for (final V183Step step in kV183Steps) step.id,
    };
    return <String>[
      for (final String id in ledger)
        if (registered.contains(id)) id,
    ];
  }

  Future<List<String>> ledgerIds(FushiDatabase db) async => <String>[
    for (final QueryRow row
        in await db
            .customSelect(
              'SELECT segment_id FROM schema_migration_segments '
              "WHERE kind = 'db' ORDER BY segment_id",
            )
            .get())
      row.read<String>('segment_id'),
  ];

  Future<int> userVersion(FushiDatabase db) async =>
      (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
        'user_version',
      );

  /// 本批的 schema 对象（表 / 索引 / 触发器）与本批改过的三张旧表的列，按集合比较。
  Future<Map<String, Object>> batch3Shape(FushiDatabase db) async {
    final Map<String, Object> shape = <String, Object>{};
    final List<QueryRow> objects = await db
        .customSelect(
          "SELECT type, name, tbl_name FROM sqlite_master WHERE name NOT LIKE "
          "'sqlite_%' ORDER BY type, name",
        )
        .get();
    shape['objects'] = <String>{
      for (final QueryRow row in objects)
        '${row.read<String>('type')}:${row.read<String>('name')}',
    };
    for (final String table in <String>[
      ..._kBatch3Tables,
      'media_sources',
      'audiobooks',
      'srt_books',
    ]) {
      final List<QueryRow> cols = await db
          .customSelect('PRAGMA table_xinfo("$table")')
          .get();
      shape['cols:$table'] = <String>{
        for (final QueryRow c in cols)
          '${c.data['name']}|${c.data['type']}|${c.data['notnull']}|'
              '${c.data['dflt_value']}|${c.data['pk']}',
      };
      final List<QueryRow> fks = await db
          .customSelect('PRAGMA foreign_key_list("$table")')
          .get();
      shape['fks:$table'] = <String>{
        for (final QueryRow f in fks)
          '${f.data['table']}|${f.data['from']}|${f.data['to']}|'
              '${f.data['on_delete']}',
      };
    }
    return shape;
  }

  /// 新装一个 183 库，再把第 3 批的东西全部拆掉、`user_version` 置 182——得到「182 形状」
  /// 的库（真实 v182 发版 fixture 由 PR-T 提供）。
  Future<void> writeV182ShapedDb() async {
    final FushiDatabase fresh = FushiDatabase(tmp.path);
    await fresh.customSelect('SELECT 1').get();
    await fresh.customStatement('PRAGMA foreign_keys = OFF');
    for (final QueryRow row
        in await fresh
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'trigger'",
            )
            .get()) {
      await fresh.customStatement('DROP TRIGGER "${row.read<String>('name')}"');
    }
    // 本批的视图（H1 `video_book_entries`）引用本批的表：先删视图，否则删表后任何
    // `DROP COLUMN` 重新解析 schema 都会因视图悬空而失败。
    for (final QueryRow row
        in await fresh
            .customSelect("SELECT name FROM sqlite_master WHERE type = 'view'")
            .get()) {
      await fresh.customStatement('DROP VIEW "${row.read<String>('name')}"');
    }
    await fresh.customStatement('DROP INDEX idx_audiobooks_audiobook_id');
    await fresh.customStatement('DROP INDEX idx_srt_books_audiobook_id');
    for (final String table in <String>[
      ..._kBatch3Tables,
      'schema_migration_segments',
    ]) {
      await fresh.customStatement('DROP TABLE "$table"');
    }
    await fresh.customStatement(
      'ALTER TABLE media_sources DROP COLUMN last_scan_id',
    );
    await fresh.customStatement(
      'ALTER TABLE audiobooks DROP COLUMN audiobook_id',
    );
    // I2 删掉的列加回去（v182 的定义原样）。
    await fresh.customStatement(
      'ALTER TABLE audiobooks ADD COLUMN follow_audio INTEGER NULL '
      'CHECK ("follow_audio" IN (0, 1))',
    );
    await fresh.customStatement(
      'ALTER TABLE srt_books DROP COLUMN audiobook_id',
    );
    await fresh.customStatement(
      'ALTER TABLE srt_books DROP COLUMN audio_missing_dismissed_paths_json',
    );
    await fresh.customStatement(
      'ALTER TABLE srt_books DROP COLUMN detached_audio_paths_json',
    );
    // L1 的阅读时刻列（review-b3-l1-manga-recency）。
    await fresh.customStatement(
      'ALTER TABLE manga_chapter_states DROP COLUMN viewed_at',
    );
    // H1 删掉的三列（v182 的进度列）加回来。
    for (final String column in <String>[
      'last_position_ms INTEGER NOT NULL DEFAULT 0',
      'last_played_at INTEGER NULL',
      'completed_at INTEGER NULL',
    ]) {
      await fresh.customStatement('ALTER TABLE video_books ADD COLUMN $column');
    }
    // v184（N5）在 183 之后加的列与索引也拆掉：182 形状里没有它们，v184 台阶要能照常加。
    for (final String index in <String>[
      'idx_video_download_jobs_torrent_hash',
      'idx_video_download_jobs_backend_task_id',
      'idx_video_download_jobs_target_source',
      'idx_video_download_jobs_metadata_identity',
    ]) {
      await fresh.customStatement('DROP INDEX "$index"');
    }
    await fresh.customStatement(
      'ALTER TABLE video_download_jobs DROP COLUMN release_payload',
    );
    // v185（第 7 批）加的列与表同理。
    for (final String column in <String>[
      'video_download_jobs DROP COLUMN subtitle_pin_json',
      'video_download_jobs DROP COLUMN imported_early_at',
      'video_download_subscriptions DROP COLUMN subtitle_pin_json',
    ]) {
      await fresh.customStatement('ALTER TABLE $column');
    }
    await fresh.customStatement('DROP TABLE music_playlist_file_imports');
    // v187 加的列同理（网页档制卡队列的字幕原文、游戏封面来源、书读完标记戳）。
    await fresh.customStatement(
      'ALTER TABLE epub_books DROP COLUMN completed_stamp_at',
    );
    for (final String column in <String>[
      'primary_subtitle',
      'secondary_subtitle',
    ]) {
      await fresh.customStatement(
        'ALTER TABLE web_mine_queue DROP COLUMN $column',
      );
    }
    await fresh.customStatement(
      'ALTER TABLE galgames DROP COLUMN cover_origin',
    );
    await fresh.customStatement(
      'ALTER TABLE srt_books DROP COLUMN cues_not_split_files_json',
    );
    await fresh.customStatement('PRAGMA user_version = 182');
    await fresh.close();
  }

  test('打包的 SQLite 支持 ALTER TABLE DROP COLUMN（≥ 3.35，H1 / I2 删列要用）', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final String version =
        (await db.customSelect('SELECT sqlite_version() AS v').getSingle())
            .read<String>('v');
    final List<int> parts = version.split('.').map(int.parse).toList();
    expect(
      parts[0] > 3 || (parts[0] == 3 && parts[1] >= 35),
      isTrue,
      reason: 'sqlite $version',
    );
  });

  test('新装库：本批表、触发器齐全，全部 v183 段记为完成', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    expect(
      db.schemaVersion,
      greaterThanOrEqualTo(183),
      reason: 'v183 = 本批段账本与触发器落地的版本',
    );
    expect(
      await ledgerIds(db),
      <String>[
        kV183LedgerSegmentId,
        for (final V183Step step in kV183Steps) step.id,
      ]..sort(),
    );
    final Set<String> triggers = <String>{
      for (final QueryRow row
          in await db
              .customSelect(
                "SELECT name FROM sqlite_master WHERE type = 'trigger'",
              )
              .get())
        row.read<String>('name'),
    };
    expect(triggers, <String>{
      for (final ManagedFileOwnerKind kind
          in ManagedFileOwnerKind.values) ...<String>[
        kind.triggerName,
        kind.updateTriggerName,
        kind.intakeInsertTriggerName,
        kind.intakeUpdateTriggerName,
      ],
      kManagedFileReleaseTriggerName,
      ...managedFileBytesTriggerNames(db),
      for (final Trigger trigger in audiobookIdentityTriggers())
        trigger.entityName,
      kVideoBookProgressRowTriggerName,
      // v190：释义样式与 MV 匹配视频行的回收。
      'trg_mined_glossary_style_gc',
      'trg_music_video_match_file_gc',
    });
  });

  test('还有 PendingSegment 时拒绝升级 182 库：抛 Batch3IncompleteError，库原样', () async {
    // 未实现清单由测试自带（BUG-5828）：段表里的 PendingSegment 会随各段实现清空，
    // 用例不能借「当前恰好还有未实现段」来造场景。
    const List<String> pending = <String>['zz/pending_probe (TEST)'];
    await writeV182ShapedDb();
    final List<int> before = File(dbPath()).readAsBytesSync();
    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(
        allowPendingV183Segments: false,
        pendingV183StepsOverride: pending,
        snapshotBeforeUpgrade: true,
      ),
    );
    await expectLater(
      db.customSelect('SELECT 1').get(),
      throwsA(
        isA<Batch3IncompleteError>().having(
          (Batch3IncompleteError e) => e.pending,
          'pending',
          pending,
        ),
      ),
    );
    await db.close();
    expect(File(dbPath()).readAsBytesSync(), before);
    expect(preUpdatePoints(), isEmpty);
  });

  test('升级 182 库：更新前还原点、账本、与新装库结构一致；再开是空操作', () async {
    final FushiDatabase fresh = FushiDatabase.forTesting(
      NativeDatabase.memory(),
    );
    final Map<String, Object> freshShape = await batch3Shape(fresh);
    await fresh.close();

    await writeV182ShapedDb();
    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(snapshotBeforeUpgrade: true),
    );
    expect(await userVersion(db), kFushiDbSchemaVersion);
    expect(
      registeredIds(await ledgerIds(db)),
      <String>[
        kV183LedgerSegmentId,
        for (final V183Step step in kV183Steps)
          if (step is! PendingSegment) step.id,
      ]..sort(),
    );
    expect(await batch3Shape(db), freshShape);
    await db.close();
    expect(preUpdatePoints(), hasLength(1));
    expect(partialPointDirs(), isEmpty);
    // 快照在 onUpgrade 开头、任何迁移语句之前拍：是升级前原库的原样副本。
    expect(snapshotUserVersion(), 182);
    expect(snapshotHasTable('schema_migration_segments'), isFalse);
    expect(preUpdatePoints().single.fromSchema, 182);
    expect(preUpdatePoints().single.toSchema, kFushiDbSchemaVersion);
    // 旧的库旁快照不再写。
    expect(File('${dbPath()}$kLegacyV183SnapshotSuffix').existsSync(), isFalse);

    final FushiDatabase again = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(snapshotBeforeUpgrade: true),
    );
    expect(await userVersion(again), kFushiDbSchemaVersion);
    expect(await batch3Shape(again), freshShape);
    await again.close();
    expect(preUpdatePoints(), hasLength(1));
  });

  test(
    '还原点写不下（VACUUM INTO 报 SQLITE_FULL）：抛 PreUpgradeSnapshotNoSpaceException，库原样',
    () async {
      await writeV182ShapedDb();
      final FushiDatabase db = FushiDatabase(
        tmp.path,
        hostContext: DatabaseHostContext.forTests(
          snapshotBeforeUpgrade: true,
          faults: _ThrowAt(
            MigrationFaultPoint.beforeSnapshotWrite,
            kPreUpgradeSnapshotStepId,
            sqlite3.SqliteException(
              extendedResultCode: 13,
              message: 'database or disk is full',
            ),
          ),
        ),
      );
      await expectLater(
        db.customSelect('SELECT 1').get(),
        throwsTyped<PreUpgradeSnapshotNoSpaceException>(),
      );
      await db.close();
      expect(preUpdatePoints(), isEmpty);
      expect(partialPointDirs(), isEmpty);
      final sqlite3.Database raw = sqlite3.sqlite3.open(dbPath());
      try {
        expect(raw.select('PRAGMA user_version').single.values.single, 182);
      } finally {
        raw.close();
      }
    },
  );

  test('还原点写失败但不是空间不足：原样上抛、拒绝升级，不冒充空间不足', () async {
    await writeV182ShapedDb();
    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(
        snapshotBeforeUpgrade: true,
        faults: _ThrowAt(
          MigrationFaultPoint.beforeSnapshotWrite,
          kPreUpgradeSnapshotStepId,
          sqlite3.SqliteException(
            extendedResultCode: 778,
            message: 'disk I/O error',
          ),
        ),
      ),
    );
    Object? error;
    try {
      await db.customSelect('SELECT 1').get();
    } on Object catch (e) {
      error = e;
    }
    await db.close();
    expect(error, isNotNull);
    expect(error, isNot(isA<V183UpgradeRefusal>()));
    expect('$error', contains('disk I/O error'));
    expect(preUpdatePoints(), isEmpty);
    expect(partialPointDirs(), isEmpty);
    final sqlite3.Database raw = sqlite3.sqlite3.open(dbPath());
    try {
      expect(raw.select('PRAGMA user_version').single.values.single, 182);
    } finally {
      raw.close();
    }
  });

  test('另一升级方持有升级锁：抛 V183UpgradeBusyException、不拍还原点；放锁后照常升级', () async {
    await writeV182ShapedDb();
    final DatabaseUpgradeLock held = DatabaseUpgradeLock.tryAcquire(dbPath())!;
    // 同一把锁拿第二次（另一条连接 / 另一进程的视角）拿不到。
    expect(DatabaseUpgradeLock.tryAcquire(dbPath()), isNull);
    final FushiDatabase blocked = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(snapshotBeforeUpgrade: true),
    );
    await expectLater(
      blocked.customSelect('SELECT 1').get(),
      throwsTyped<V183UpgradeBusyException>(),
    );
    await blocked.close();
    expect(preUpdatePoints(), isEmpty);
    held.release();

    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(snapshotBeforeUpgrade: true),
    );
    expect(await userVersion(db), kFushiDbSchemaVersion);
    await db.close();
    expect(preUpdatePoints(), hasLength(1));
    expect(snapshotUserVersion(), 182);
  });

  test('升级崩在中途（段已提交）：重试沿用那份更新前还原点，不对升到一半的库重拍', () async {
    await writeV182ShapedDb();
    final FushiDatabase crashing = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(
        snapshotBeforeUpgrade: true,
        faults: _CrashAt(MigrationFaultPoint.afterSegmentCommit, 's01/ddl'),
      ),
    );
    await expectLater(
      crashing.customSelect('SELECT 1').get(),
      throwsA(anything),
    );
    await crashing.close();
    expect(preUpdatePoints(), hasLength(1));
    final String pointId = preUpdatePoints().single.id;

    final FushiDatabase reopened = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(snapshotBeforeUpgrade: true),
    );
    expect(await userVersion(reopened), kFushiDbSchemaVersion);
    await reopened.close();
    expect(preUpdatePoints().map((RestorePoint e) => e.id), <String>[pointId]);
    // 那份仍是升级前的原样库：没有 s01 建的账本表。
    expect(snapshotUserVersion(), 182);
    expect(snapshotHasTable('schema_migration_segments'), isFalse);
  });

  test('v183 时期的库旁快照 fushi.db.pre-v183：收编成更新前还原点，库还停在旧版时重试升级沿用它', () async {
    await writeV182ShapedDb();
    // 旧版在升级到一半时崩了：库旁留着 182 原样快照 + 一个写到一半的暂存件。
    final String legacy = '${dbPath()}$kLegacyV183SnapshotSuffix';
    File(dbPath()).copySync(legacy);
    File('$legacy.999999.tmp').writeAsStringSync('x');
    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(snapshotBeforeUpgrade: true),
    );
    expect(await userVersion(db), kFushiDbSchemaVersion);
    await db.close();
    expect(File(legacy).existsSync(), isFalse);
    expect(File('$legacy.999999.tmp').existsSync(), isFalse);
    // 只有收编来的那一份：库开库时还停在 182，沿用它，不另拍。
    expect(preUpdatePoints(), hasLength(1));
    expect(preUpdatePoints().single.fromSchema, 182);
    expect(preUpdatePoints().single.toSchema, kBatch3SchemaVersion);
    expect(snapshotUserVersion(), 182);
    // 锁文件不随暂存件一起删（锁文件删了会让两个进程各拿一把锁）。
    expect(File('${dbPath()}$kDatabaseUpgradeLockSuffix').existsSync(), isTrue);
  });

  test('段提交前崩溃：整段回滚、user_version 不前移；重开从该段接着跑', () async {
    await writeV182ShapedDb();
    final FushiDatabase crashing = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(
        faults: _CrashAt(MigrationFaultPoint.beforeSegmentCommit, 's01/ddl'),
      ),
    );
    await expectLater(
      crashing.customSelect('SELECT 1').get(),
      throwsA(anything),
    );
    await crashing.close();

    final FushiDatabase reopened = FushiDatabase(tmp.path);
    expect(await userVersion(reopened), kFushiDbSchemaVersion);
    final List<String> ids = await ledgerIds(reopened);
    expect(ids, contains('s01/ddl'));
    expect(ids, contains('z99/verify'));
    await reopened.close();
  });

  test('段提交后崩溃：已提交的段不重做（账本行在），其余段照跑', () async {
    await writeV182ShapedDb();
    final FushiDatabase crashing = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(
        faults: _CrashAt(MigrationFaultPoint.afterSegmentCommit, 's01/ddl'),
      ),
    );
    await expectLater(
      crashing.customSelect('SELECT 1').get(),
      throwsA(anything),
    );
    await crashing.close();

    final FushiDatabase reopened = FushiDatabase(tmp.path);
    expect(await userVersion(reopened), kFushiDbSchemaVersion);
    expect(await ledgerIds(reopened), contains('z99/verify'));
    await reopened.close();
  });

  test('z99/verify：退役键族的断言直接取唯一来源，不经开库上下文的登记表', () async {
    // 测试库默认空登记表；z99 仍跑 kV183RetiredPrefKeyFamilies 的断言（P0 时为空，
    // 照样前移）。族由各项 PR 追加后，这条升级自然覆盖它们。
    await writeV182ShapedDb();
    final FushiDatabase db = FushiDatabase(tmp.path);
    expect(await userVersion(db), kFushiDbSchemaVersion);
    await db.close();
  });

  test('z99/verify：退役键族在 preferences / profile_settings 还有残留行就拒绝', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final List<PrefKeyFamily<Object?>> families = <PrefKeyFamily<Object?>>[
      PrefKeyFamily.retired(prefix: 'zz_retired_family_', movedTo: 'nowhere'),
    ];
    await verifyV183RetiredPrefsGone(db, families: families);
    await db.customStatement(
      "INSERT INTO preferences (key, value, updated_at) "
      "VALUES ('zz_retired_family_1', 's:x', 0)",
    );
    await db.customStatement(
      "INSERT INTO profiles (name, created_at, updated_at) VALUES ('p', 0, 0)",
    );
    await db.customStatement(
      'INSERT INTO profile_settings (profile_id, category, "key", "value") '
      "SELECT id, 'pref', 'zz_retired_family_2', 's:y' FROM profiles",
    );
    await expectLater(
      verifyV183RetiredPrefsGone(db, families: families),
      throwsA(
        isA<V183VerificationError>().having(
          (V183VerificationError e) => e.message,
          'message',
          allOf(
            contains('preferences:zz_retired_family_1'),
            contains('profile_settings:zz_retired_family_2'),
          ),
        ),
      ),
    );
  });

  test('受管文件触发器：属主删除删引用，最后一条引用删除后文件置 pending_delete', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await _insertFilledRow(db, 'epub_books', <String, Object>{
      'book_key': 'book-1',
    });
    await db.customStatement(
      'INSERT INTO managed_files (root_id, rel_path, area_id, state_since, '
      "created_at) VALUES ('documents', 'fushi_books/book-1', 'books', 0, 0)",
    );
    for (final String owner in <String>['book-1', 'book-2']) {
      await db.customStatement(
        'INSERT INTO managed_file_refs (root_id, rel_path, owner_kind, '
        "owner_id, created_at) VALUES ('documents', 'fushi_books/book-1', "
        "'epub_book', '$owner', 0)",
      );
    }

    await db.customStatement(
      "DELETE FROM epub_books WHERE book_key = 'book-1'",
    );
    Future<String> state() async =>
        (await db
                .customSelect(
                  "SELECT state FROM managed_files WHERE rel_path = 'fushi_books/book-1'",
                )
                .getSingle())
            .read<String>('state');
    expect(
      (await db.customSelect('SELECT owner_id FROM managed_file_refs').get())
          .map((QueryRow r) => r.read<String>('owner_id')),
      <String>['book-2'],
    );
    expect(await state(), 'live');

    await db.customStatement(
      "DELETE FROM managed_file_refs WHERE owner_id = 'book-2'",
    );
    expect(await state(), 'pending_delete');
  });

  test('属主主键的文本形态：单列 CAST，复合主键 json_array', () {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    expect(
      ManagedFileOwnerKind.epubBook.ownerIdSql(db),
      'CAST(OLD."book_key" AS TEXT)',
    );
    expect(
      ManagedFileOwnerKind.itemImage.ownerIdSql(db),
      startsWith('json_array(OLD.'),
    );
  });
}

/// 本批新表（与 `s01_ddl.dart` 的 `batch3NewTables` 同一组，子表在前，便于 DROP）。
const List<String> _kBatch3Tables = <String>[
  'managed_file_intake',
  'managed_file_refs',
  'managed_files',
  'source_entries',
  'library_enrichment_jobs',
  'video_progress',
  'audiobook_identities',
  'audiobook_progress',
  'audiobook_playback_settings',
  'lnreader_plugin_storage',
  'lnreader_plugins',
  'lnreader_stores',
  'video_playback_settings',
  'video_collection_playback_settings',
  'media_play_coverage',
  'tts_resume_points',
  'airing_calendar_cache',
  'update_feed_checks',
  'epub_spread_cache',
  'galgame_capture_memories',
  'galgame_lookup_surfaces',
];

final class _CrashAt implements MigrationFaultInjector {
  _CrashAt(this.point, this.stepId);

  final MigrationFaultPoint point;
  final String stepId;

  @override
  void reached(MigrationFaultPoint point, String stepId, {String? label}) {
    if (point == this.point && stepId == this.stepId) {
      throw StateError('injected crash at ${point.name} $stepId');
    }
  }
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

/// 按 `PRAGMA table_info` 填满 [table] 所有无默认值的 NOT NULL 列（[values] 优先）。
Future<void> _insertFilledRow(
  FushiDatabase db,
  String table,
  Map<String, Object> values,
) async {
  final List<QueryRow> columns = await db
      .customSelect('PRAGMA table_info("$table")')
      .get();
  final List<String> names = <String>[];
  final List<Variable<Object>> vars = <Variable<Object>>[];
  for (final QueryRow c in columns) {
    final String name = c.read<String>('name');
    final bool notNull = c.read<int>('notnull') == 1;
    final bool hasDefault = c.data['dflt_value'] != null;
    final String type = c.read<String>('type').toUpperCase();
    if (values.containsKey(name)) {
      names.add('"$name"');
      final Object v = values[name]!;
      vars.add(v is int ? Variable<int>(v) : Variable<String>('$v'));
      continue;
    }
    if (!notNull || hasDefault) continue;
    names.add('"$name"');
    vars.add(
      type.contains('INT') || type.contains('REAL')
          ? const Variable<int>(0)
          : Variable<String>('x-$name'),
    );
  }
  await db.customInsert(
    'INSERT INTO "$table" (${names.join(', ')}) '
    'VALUES (${List<String>.filled(names.length, '?').join(', ')})',
    variables: vars,
  );
}
