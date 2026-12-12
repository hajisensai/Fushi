// 主库 `fushi.db` 里残留的协议 1 SRS 表（2026-10-23 之前的形态，docs/specs/2026-10-23-srs-rust-store.md §3）。
//
// 守卫：主库里还有协议 1 的用户数据、而库目录里从没有过 SRS 库时 [SrsStorage.open] **明确拒绝**
// （[SrsLegacyMainDatabasePending]，app 给迁移面板），不建空库把那些卡片藏起来，主库里的表一行不动。
// 导入（拍板 design-srs-proto1-main-db-import）：[srsImportLegacyMainDatabase] 把表导成协议 3 库、内核逐表对拍，
// 之后照常换代迁移（它自己的对拍）；笔记、复习记录、内置行一条不少地进新代，主库的旧表随后删掉。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_backup_merge.dart' show srsEventsOf;
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/srs_test_storage.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FushiDatabase db;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    for (final String ddl in kLegacySrsTableDdl.values) {
      await db.customStatement(ddl);
    }
  });
  tearDown(() => db.close());

  Future<int> legacyEntities() async =>
      (await db.customSelect('SELECT COUNT(*) AS n FROM srs_entities').get())
          .single
          .read<int>('n');

  Future<bool> tableExists(String name) async =>
      (await db
              .customSelect(
                "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
                variables: <Variable<Object>>[Variable<String>(name)],
              )
              .get())
          .isNotEmpty;

  Future<void> insertEntity(String id, String kind) => db.customStatement(
    'INSERT INTO srs_entities (id, profile_uid, kind, payload_json, created_at) '
    "VALUES ('$id', 'p', '$kind', '{}', 0)",
  );

  test('主库协议 1 的 SRS 表里有用户笔记、库目录是空的：明确拒绝打开，不建空库，旧表一行不动', () async {
    await insertEntity('d', 'deck');
    await insertEntity('n', 'note');
    final Directory dir = newTestSrsDir('srs_legacy_main_');
    expect(
      await srsLegacyMainDatabasePending(db: db, directory: dir.path),
      isTrue,
    );
    await expectLater(
      SrsStorage.open(directory: dir.path, legacy: db),
      throwsA(isA<SrsLegacyMainDatabasePending>()),
    );
    expect(
      File(SrsStorage.gen4PathIn(dir.path)).existsSync(),
      isFalse,
      reason: '建了空的新代库，下次打开就再也认不出这份没搬的数据',
    );
    expect(dir.listSync(), isEmpty);
    expect(await legacyEntities(), 2);
  });

  test('只有复习记录（没有笔记行）也算用户数据：照样拒绝', () async {
    final String cols =
        (await db.customSelect('PRAGMA table_info(srs_review_logs)').get())
            .map((QueryRow r) => r.read<String>('name'))
            .join(', ');
    final int n = cols.split(', ').length;
    await db.customStatement(
      'INSERT INTO srs_review_logs ($cols) VALUES '
      '(${List<String>.generate(n, (int i) => "'x$i'").join(', ')})',
    );
    final Directory dir = newTestSrsDir('srs_legacy_main_');
    expect(
      await srsLegacyMainDatabasePending(db: db, directory: dir.path),
      isTrue,
    );
    expect(await tableExists('srs_review_logs'), isTrue);
  });

  // BUG-5834（反馈 6Hgyqg-wwm）：迁移阶梯在 from < 117 时给每个老库建出空的协议 1 表，从没用过复习的用户
  // 被这条守卫永远挡在复习外面（「从 Anki 迁移」「导入 .apkg」全失败）。
  test('协议 1 的表是空的（迁移阶梯建的）：删掉旧表、照常打开', () async {
    final Directory dir = newTestSrsDir('srs_legacy_main_');
    final SrsStorage st = await SrsStorage.open(
      directory: dir.path,
      legacy: db,
    );
    addTearDown(st.close);
    expect(File(SrsStorage.gen4PathIn(dir.path)).existsSync(), isTrue);
    for (final String table in kLegacySrsTableDdl.keys) {
      expect(await tableExists(table), isFalse, reason: table);
    }
  });

  test('协议 1 的表里只有引擎派生的内置行（profile / 牌组 / 笔记类型）：不算用户数据，照常打开', () async {
    await insertEntity('p0', 'profile');
    await insertEntity('d0', 'deck');
    await insertEntity('t0', 'notetype');
    final Directory dir = newTestSrsDir('srs_legacy_main_');
    expect(
      await srsLegacyMainDatabasePending(db: db, directory: dir.path),
      isFalse,
    );
    expect(await tableExists('srs_entities'), isFalse);
    final SrsStorage st = await SrsStorage.open(
      directory: dir.path,
      legacy: db,
    );
    addTearDown(st.close);
  });

  test('主库里没有协议 1 的表：照常打开（全新安装 / 旧版早已搬完删表）', () async {
    for (final String table in kLegacySrsTableDdl.keys) {
      await db.customStatement('DROP TABLE IF EXISTS $table');
    }
    final Directory dir = newTestSrsDir('srs_legacy_main_');
    expect(
      await srsLegacyMainDatabasePending(db: db, directory: dir.path),
      isFalse,
    );
    final SrsStorage st = await SrsStorage.open(
      directory: dir.path,
      legacy: db,
    );
    addTearDown(st.close);
    expect(File(SrsStorage.gen4PathIn(dir.path)).existsSync(), isTrue);
  });

  test('库目录里已有 SRS 库（搬过、只是删旧表没成功）：守卫不拦', () async {
    // 旧版搬迁的标记与数据同一个事务进 srs.db：目录里有 srs.db / srs4.db 就说明搬过，主库里剩下的表只是没删掉。
    final Directory v3 = newTestSrsDir('srs_legacy_main_');
    File(SrsStorage.legacyPathIn(v3.path)).writeAsBytesSync(<int>[]);
    expect(
      await srsLegacyMainDatabasePending(db: db, directory: v3.path),
      isFalse,
    );

    final Directory gen4 = newTestSrsDir('srs_legacy_main_');
    final SrsStorage st = await SrsStorage.open(directory: gen4.path);
    await st.close();
    expect(
      await srsLegacyMainDatabasePending(db: db, directory: gen4.path),
      isFalse,
    );
    final SrsStorage again = await SrsStorage.open(
      directory: gen4.path,
      legacy: db,
    );
    addTearDown(again.close);
  });

  group('协议 1 主库表导入（design-srs-proto1-main-db-import）', () {
    const String uid = '0193a1b2-0000-7000-8000-00000000aa01';
    int now() => DateTime.now().millisecondsSinceEpoch;

    Future<SrsDbStore> storeOf(SrsCore core) => SrsDbStore.open(
      core: core,
      profileUid: uid,
      deviceId: 'dev',
      engine: FfiFsrsEngine.create(),
    );

    /// 协议 1 的形态：把 [events]（v1）按旧表定义原样写进主库（与 2026-10-23 之前的版本写下的同形）。
    Future<void> writeProtocol1(List<SrsEvent> events) async {
      for (final SrsEvent e in events) {
        switch (e) {
          case SrsEntityEvent(:final SrsEntityRecord record):
            await db.customStatement(
              'INSERT INTO srs_entities (id, profile_uid, kind, payload_json, '
              'created_at) VALUES (?, ?, ?, ?, ?)',
              <Object?>[
                record.id,
                record.profileUid,
                record.kind.wire,
                jsonEncode(record.payload),
                (record.payload['createdAt'] as num?)?.toInt() ?? 0,
              ],
            );
          case SrsEditEvent(:final SrsFieldEdit edit):
            await db.customStatement(
              'INSERT INTO srs_field_edits (id, profile_uid, entity_kind, '
              'entity_id, field_key, writer_id, seq, json) '
              'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
              <Object?>[
                edit.id,
                edit.profileUid,
                edit.entityKind.wire,
                edit.entityId,
                edit.fieldKey,
                edit.dot.writerId,
                edit.dot.seq,
                jsonEncode(edit.toJson()),
              ],
            );
          case SrsLogEvent(:final SrsReviewLog log):
            final Map<String, Object?> j = log.toJson();
            await db.customStatement(
              'INSERT INTO srs_review_logs (id, profile_uid, card_id, kind, '
              'rating, occurred_at, review_type, origin, duration_ms, json) '
              'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
              <Object?>[
                log.id,
                log.profileUid,
                log.cardId,
                '${j['kind']}',
                j['rating'],
                log.occurredAt,
                '${j['rtype'] ?? 'manual'}',
                '${j['origin'] ?? 'fushi'}',
                (j['dur'] as num?)?.toInt() ?? 0,
                jsonEncode(j),
              ],
            );
          case SrsUnknownEvent():
            break;
        }
      }
    }

    /// 笔记的可比内容：ID → 排好序的字段值与标签（内置字段 ID 换代时会归一，只比值）。
    Future<Map<String, String>> notesOf(SrsDbStore s) async => <String, String>{
      for (final SrsNoteView n in await allNotesOf(s))
        n.id: jsonEncode(<Object?>[
          n.fields.values.toList()..sort(),
          n.tags.toList()..sort(),
        ]),
    };

    /// 复习记录的可比内容：ID、卡、评分、时刻。
    Future<Set<String>> logsOf(SrsCore core) async => <String>{
      for (final SrsLogEvent e in (await srsEventsOf(
        core,
        uid,
      )).whereType<SrsLogEvent>())
        '${e.log.id} ${e.log.cardId} ${e.log.rating} ${e.log.occurredAt}',
    };

    test('笔记、复习记录与内置行导入并对拍，主库旧表删掉；换代迁移提交后新代里的笔记与复习记录与来源相同', () async {
      // 来源：一份复习库里两条笔记、作答两次；读出 v1 事件（含引擎派生的内置牌组 / 笔记类型行）写成协议 1。
      // 笔记用自建的基础笔记类型：内置笔记类型在协议 1 / 3 里是按 profile 加盐的存量 ID，新代读出来的是规范 ID，
      // 拿新代的内置笔记类型造协议 1 的笔记不是真实形态（真实形态的内置笔记类型对拍由内核测试
      // native/fushi_fsrs/src/store/gen4/proto1_tests.rs 用协议 1 原始行覆盖）。
      final SrsStorage src = await openTestSrsStorage();
      final SrsDbStore s = await storeOf(src.core);
      final String nt = await s.createStockNoteType(
        SrsStockNoteType.basic,
        'Basic',
      );
      final SrsNoteTypeView type = (await s.noteType(nt))!;
      final List<String> notes = <String>[
        for (final (String front, String back) in <(String, String)>[
          ('猫', 'cat'),
          ('犬', 'dog'),
        ])
          await s.createNote(
            noteTypeId: nt,
            fieldsById: <String, String>{
              type.fields[0].id: front,
              type.fields[1].id: back,
            },
          ),
      ];
      await s.answer((await s.cardsOfNote(notes[0])).first.id, 3);
      await s.answer((await s.cardsOfNote(notes[1])).first.id, 4);
      final Map<String, String> wantNotes = await notesOf(s);
      final Set<String> wantLogs = await logsOf(src.core);
      expect(wantNotes, hasLength(2));
      expect(wantLogs, hasLength(2));
      final List<SrsEvent> events = await srsEventsOf(src.core, uid);
      final Set<String> builtin = <String>{
        for (final SrsEntityRecord r in srsBuiltinEntities(uid)) r.id,
      };
      expect(
        events.whereType<SrsEntityEvent>().where(
          (SrsEntityEvent e) => builtin.contains(e.record.id),
        ),
        isNotEmpty,
        reason: '夹具要带内置行',
      );
      await writeProtocol1(events);

      final Directory dir = newTestSrsDir('srs_proto1_import_');
      await expectLater(
        SrsStorage.open(directory: dir.path, legacy: db),
        throwsA(isA<SrsLegacyMainDatabasePending>()),
      );
      expect(
        await srsImportLegacyMainDatabase(db: db, directory: dir.path),
        isTrue,
      );
      for (final String table in kLegacySrsTableDdl.keys) {
        expect(await tableExists(table), isFalse, reason: table);
      }
      expect(
        File(p.join(dir.path, kSrsProto1ExportFileName)).existsSync(),
        isFalse,
      );
      expect(File(SrsStorage.legacyPathIn(dir.path)).existsSync(), isTrue);
      // 导入之后目录处在「要迁移」：开库给迁移状态，不再是「主库待搬」。
      await expectLater(
        SrsStorage.open(directory: dir.path, legacy: db),
        throwsA(
          isA<SrsStoreNotMigrated>().having(
            (SrsStoreNotMigrated e) => e.state,
            'state',
            SrsGenState.needsMigration,
          ),
        ),
      );
      // 再调一次什么都不做（旧表已删）。
      expect(
        await srsImportLegacyMainDatabase(db: db, directory: dir.path),
        isFalse,
      );

      final SrsGen4MigrationOutcome out = await SrsGen4Migration.run(
        dir.path,
        cacheConfig: srsCacheConfig(),
        nowMs: now(),
      );
      expect(
        out.verdict,
        SrsGen4MigrationVerdict.committed,
        reason: '${out.code} ${out.reason} ${jsonEncode(out.report)}',
      );
      final SrsStorage migrated = await SrsStorage.open(
        directory: dir.path,
        legacy: db,
      );
      addTearDown(migrated.close);
      final SrsDbStore after = await storeOf(migrated.core);
      expect(await notesOf(after), wantNotes);
      expect(await logsOf(migrated.core), wantLogs);
    });

    test('内核拒绝（目录里已有协议 3 库）：主库旧表不动、导出文件删掉', () async {
      await insertEntity('n', 'note');
      final Directory dir = newTestSrsDir('srs_proto1_import_');
      // srs.db 在 = 守卫判「已搬过」，导入什么都不做；直接调内核验证它也拒绝。
      File(SrsStorage.legacyPathIn(dir.path)).writeAsBytesSync(<int>[1]);
      expect(
        await srsImportLegacyMainDatabase(db: db, directory: dir.path),
        isFalse,
      );
      final File export = File(p.join(dir.path, 'export.db'));
      await db.customStatement('ATTACH DATABASE ? AS x', <Object?>[
        export.path,
      ]);
      await db.customStatement(
        'CREATE TABLE x.srs_entities AS SELECT * FROM main.srs_entities',
      );
      await db.customStatement('DETACH DATABASE x');
      await expectLater(
        SrsGen4Migration.importProtocol1(dir.path, source: export.path),
        throwsA(isA<SrsCoreException>()),
      );
      expect(await legacyEntities(), 1);
      expect(File(SrsStorage.legacyPathIn(dir.path)).readAsBytesSync(), <int>[
        1,
      ]);
    });

    test('只有空表 / 内置行：不导入（顺手删表），返回 false', () async {
      await insertEntity('d0', 'deck');
      final Directory dir = newTestSrsDir('srs_proto1_import_');
      expect(
        await srsImportLegacyMainDatabase(db: db, directory: dir.path),
        isFalse,
      );
      expect(await tableExists('srs_entities'), isFalse);
      expect(File(SrsStorage.legacyPathIn(dir.path)).existsSync(), isFalse);
    });
  });
}
