import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

import 'support/file_test_database.dart';

/// 按表修订号：统计事实缓存等按表失效的读缓存只靠它作废，漏记任何一条写入路径都会让
/// 缓存停在旧值，误记不相干的表则等于没有缓存。
const Set<String> _tables = <String>{'favorite_words', 'galgames'};

Future<void> _addWord(FushiDatabase db, String word) => db
    .into(db.favoriteWords)
    .insert(
      FavoriteWordsCompanion.insert(
        expression: word,
        dateKey: '2026-01-01',
        createdAt: 1,
        sourceType: 'book',
      ),
    );

void main() {
  late FushiDatabase db;

  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<bool> changed(
    Future<void> Function() write, {
    Set<String> tables = const <String>{'favorite_words'},
  }) async {
    final TableRevisions before = await db.readTableRevisions(_tables);
    await write();
    final TableRevisions after = await db.readTableRevisions(_tables);
    return !after.unchangedSince(before, tables);
  }

  test('不写不变；不相干的表写入不变', () async {
    expect(await changed(() async {}), isFalse);
    expect(
      await changed(() => db.setPref('unrelated', '1')),
      isFalse,
      reason: '偏好写入不碰 favorite_words',
    );
    expect(
      await changed(() => _addWord(db, 'a'), tables: <String>{'galgames'}),
      isFalse,
      reason: '跟踪着的别的表变了，不算本表变',
    );
  });

  test('增 / 改 / 删、customStatement、批量都变', () async {
    expect(await changed(() => _addWord(db, 'a')), isTrue);
    expect(
      await changed(
        () => db.customStatement("UPDATE favorite_words SET reading = 'x'"),
      ),
      isTrue,
    );
    expect(
      await changed(
        () => db.batch(
          (b) => b.insert(
            db.favoriteWords,
            FavoriteWordsCompanion.insert(
              expression: 'b',
              dateKey: '2026-01-01',
              createdAt: 2,
              sourceType: 'book',
            ),
          ),
        ),
      ),
      isTrue,
    );
    expect(await changed(() => db.delete(db.favoriteWords).go()), isTrue);
  });

  test('回滚的事务里读到的修订号不会被后来的写入重新用上', () async {
    late TableRevisions inside;
    await db.readTableRevisions(_tables);
    await expectLater(
      db.transaction(() async {
        await _addWord(db, 'rolled-back');
        inside = await db.readTableRevisions(_tables);
        throw StateError('rollback');
      }),
      throwsStateError,
    );
    await _addWord(db, 'committed');
    final TableRevisions after = await db.readTableRevisions(_tables);
    expect(after.unchangedSince(inside, <String>{'favorite_words'}), isFalse);
  });

  test('装在被回滚的事务里：之后照常重装，旧号不冒充新号', () async {
    late TableRevisions inside;
    await expectLater(
      db.transaction(() async {
        inside = await db.readTableRevisions(_tables);
        throw StateError('rollback');
      }),
      throwsStateError,
    );
    final TableRevisions after = await db.readTableRevisions(_tables);
    expect(after.unchangedSince(inside, _tables), isFalse);
    expect(await changed(() => _addWord(db, 'a')), isTrue);
  });

  test('表被重建（触发器随旧表消失）后按变过算，并继续跟踪', () async {
    Future<void> rebuild() async {
      final String sql =
          (await db
                  .customSelect(
                    "SELECT sql FROM sqlite_master WHERE name = 'favorite_words'",
                  )
                  .getSingle())
              .read<String>('sql');
      await db.customStatement(
        sql.replaceFirst('favorite_words', 'favorite_words_new'),
      );
      await db.customStatement(
        'INSERT INTO favorite_words_new SELECT * FROM favorite_words',
      );
      await db.customStatement('DROP TABLE favorite_words');
      await db.customStatement(
        'ALTER TABLE favorite_words_new RENAME TO favorite_words',
      );
    }

    expect(await changed(rebuild), isTrue);
    expect(await changed(() async {}), isFalse);
    expect(await changed(() => _addWord(db, 'a')), isTrue);
  });

  test('后来才跟踪的表：之前的快照按变过算', () async {
    final TableRevisions before = await db.readTableRevisions(<String>{
      'galgames',
    });
    final TableRevisions after = await db.readTableRevisions(_tables);
    expect(after.unchangedSince(before, <String>{'galgames'}), isTrue);
    expect(after.unchangedSince(before, <String>{'favorite_words'}), isFalse);
  });

  test('别的连接提交：全部表按变过算（data_version 分不出是哪张）', () async {
    final Directory dir = await Directory.systemTemp.createTemp('table_rev_');
    final File file = File('${dir.path}/main.db');
    final FushiDatabase a = FushiDatabase.forTesting(
      fileTestNativeDatabase(file),
    );
    final FushiDatabase b = FushiDatabase.forTesting(
      fileTestNativeDatabase(file),
    );
    try {
      final TableRevisions before = await a.readTableRevisions(_tables);
      await _addWord(b, 'other');
      final TableRevisions after = await a.readTableRevisions(_tables);
      expect(after.unchangedSince(before, <String>{'favorite_words'}), isFalse);
    } finally {
      await a.close();
      await b.close();
      await dir.delete(recursive: true);
    }
  });

  group('行日志', () {
    Future<void> addSegment(FushiDatabase db, String uid, {int chars = 1}) =>
        db.upsertStudySegment(
          StudySegmentsCompanion.insert(
            uid: uid,
            deviceId: 'd',
            mediaKind: 'book',
            mediaKey: 'k',
            title: 'T',
            startAt: 1,
            endAt: 2,
            dateKey: '2026-01-01',
            hour: 1,
            chars: Value<int>(chars),
            updatedAt: 1,
          ),
        );

    Future<RowChanges> since(RowJournalMark? mark) =>
        db.readRowChanges('study_segments', since: mark);

    test('增 / 改 / 删 / 换主键 / 不带 updates 的写入都点名到行', () async {
      final RowJournalMark start = (await since(null)).mark;
      expect((await since(start)).keys, isEmpty);
      await addSegment(db, 'a');
      await addSegment(db, 'b');
      final RowChanges added = await since(start);
      expect(added.keys, <String>{'a', 'b'});
      await db.customStatement(
        "UPDATE study_segments SET chars = 9 WHERE uid = 'a'",
      );
      expect((await since(added.mark)).keys, <String>{'a'});
      await db.customStatement(
        "UPDATE study_segments SET uid = 'c' WHERE uid = 'a'",
      );
      final RowChanges renamed = await since(added.mark);
      expect(renamed.keys, <String>{'a', 'c'});
      await db.customStatement(
        "INSERT OR REPLACE INTO study_segments SELECT * FROM study_segments "
        "WHERE uid = 'b'",
      );
      expect((await since(renamed.mark)).keys, <String>{'b'});
      await db.customStatement('DELETE FROM study_segments');
      final RowChanges cleared = await since(renamed.mark);
      expect(cleared.keys, <String>{'b', 'c'});
      expect((await since(cleared.mark)).keys, isEmpty);
      // 更早的记号仍答得出全部。
      expect((await since(start)).keys, <String>{'a', 'b', 'c'});
    });

    test('触发器写日志不影响写入方看到的 changes() / last_insert_rowid()', () async {
      await since(null);
      final int rowid = await db
          .into(db.favoriteWords)
          .insert(
            FavoriteWordsCompanion.insert(
              expression: 'w',
              dateKey: '2026-01-01',
              createdAt: 1,
              sourceType: 'book',
            ),
          );
      await addSegment(db, 'a');
      await addSegment(db, 'b');
      expect(rowid, 1);
      expect(await db.customUpdate('UPDATE study_segments SET chars = 5'), 2);
    });

    test('在回滚的事务里读到的记号：之后答「说不清」，不漏回滚掉的那行', () async {
      await since(null);
      await addSegment(db, 'kept');
      late RowJournalMark inside;
      await expectLater(
        db.transaction(() async {
          await addSegment(db, 'rolled-back');
          inside = (await since(null)).mark;
          throw StateError('rollback');
        }),
        throwsStateError,
      );
      // 序号会被这一条重新用上，修订号不会。
      await addSegment(db, 'later');
      final RowChanges after = await since(inside);
      expect(after.keys, isNull);
      expect(after.mark.seq, inside.seq);
      await addSegment(db, 'next');
      expect((await since(after.mark)).keys, <String>{'next'});
    });

    test('超过容量：旧记号答「说不清」，日志不再长', () async {
      final RowJournalMark start = (await since(null)).mark;
      const int over = kRowJournalCapacity + 50;
      await db.customStatement(
        'WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n '
        'WHERE i < $over) INSERT INTO study_segments (uid, device_id, '
        'media_kind, media_key, title, start_at, end_at, date_key, hour, '
        "updated_at) SELECT 'u' || i, 'd', 'book', 'k', 'T', i, i, "
        "'2026-01-01', 1, 1 FROM n",
      );
      final RowChanges after = await since(start);
      expect(after.keys, isNull);
      expect(
        (await db
                .customSelect(
                  'SELECT COUNT(*) AS c FROM temp.fushi_rows_study_segments',
                )
                .getSingle())
            .read<int>('c'),
        lessThanOrEqualTo(kRowJournalCapacity + 1),
      );
      await addSegment(db, 'u1', chars: 3);
      expect((await since(after.mark)).keys, <String>{'u1'});
    });
  });
}
