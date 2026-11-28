import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:test/test.dart';

/// v183：互联 host 的 progress-only 记录两表 `progress_only_books` /
/// `progress_only_positions`（设计稿 docs/specs/2026-11-28-progress-only-books-design.md）。
/// 纯建表：v182 形状（建当前库再删掉两表）升上来建表、存量数据原样；重跑幂等；新库
/// onCreate 自带。
void main() {
  late Directory tmp;
  late String path;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('fushi_v183_');
    path = p.join(tmp.path, 'fushi.db');
    final FushiDatabase db = FushiDatabase.atFile(path, isMainProcess: false);
    await db.getAllTags(); // 触发建库
    await db.close();
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  Set<String> tables(sqlite.Database raw) => <String>{
    for (final sqlite.Row r in raw.select(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    ))
      r['name'] as String,
  };

  test('新库 onCreate 自带两表', () {
    final sqlite.Database raw = sqlite.sqlite3.open(path);
    addTearDown(raw.dispose);
    expect(
      tables(raw),
      containsAll(<String>['progress_only_books', 'progress_only_positions']),
    );
  });

  test('v182 → v183 建表，存量书原样；之后记录可读写', () async {
    final sqlite.Database raw = sqlite.sqlite3.open(path);
    raw.execute('DROP TABLE progress_only_books');
    raw.execute('DROP TABLE progress_only_positions');
    raw.execute(
      'INSERT INTO epub_books (book_key, uid, title, epub_path, extract_dir, '
      "chapter_count, chapters_json, imported_at) VALUES ('kept', 'u-k', "
      "'kept', '/tmp/k.epub', '/tmp/k', 1, '[]', 1)",
    );
    raw.execute('PRAGMA user_version = 182');
    raw.dispose();

    final FushiDatabase db = FushiDatabase.atFile(path, isMainProcess: false);
    addTearDown(db.close);
    expect(db.schemaVersion, kFushiDbSchemaVersion);
    expect((await db.getEpubBook('kept'))!.uid, 'u-k');
    expect(await db.countProgressOnlyRecords(), 0);
    await db.upsertProgressOnlyPosition(
      kind: ProgressOnlyPositionKind.video,
      itemKey: 'video/x',
      positionMs: 3,
      updatedAtMs: 4,
      createdAtMs: 4,
    );
    expect(await db.countProgressOnlyRecords(), 1);
  });

  test('表已在时重跑 v183 不报错、不动数据', () async {
    final FushiDatabase seed = FushiDatabase.atFile(path, isMainProcess: false);
    await seed.upsertProgressOnlyBook(
      ProgressOnlyBooksCompanion.insert(
        bookKey: 'vol 1',
        sectionIndex: 1,
        normCharOffset: 2,
        updatedAt: 3,
        createdAt: 3,
      ),
    );
    await seed.close();
    final sqlite.Database raw = sqlite.sqlite3.open(path);
    raw.execute('PRAGMA user_version = 182');
    raw.dispose();

    final FushiDatabase db = FushiDatabase.atFile(path, isMainProcess: false);
    addTearDown(db.close);
    expect((await db.getProgressOnlyBook('vol 1'))!.sectionIndex, 1);
    final sqlite.Database probe = sqlite.sqlite3.open(path);
    addTearDown(probe.dispose);
    expect(
      probe.select('PRAGMA user_version').first.values.first,
      kFushiDbSchemaVersion,
    );
  });
}
