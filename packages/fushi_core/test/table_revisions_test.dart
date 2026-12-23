import 'dart:io';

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
}
