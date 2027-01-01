// v194：`epub_books` 加 `text_chapter_rule`（TXT 书的章节写法，反馈 6pVYxy1cZg）。
//
// 从已在 v193 的库（`drift_schemas/drift_schema_v193.json` 的建表语句）升上来核对：列补上、存量
// 书与它的平目录原样且算没存过写法；重跑幂等、不清存好的写法。
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:test/test.dart';

import 'support/schema_snapshot.dart';

void main() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fushi_v194_');
    path = p.join(dir.path, 'fushi.db');
    createSchemaSnapshotDatabase(path, 193);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  FushiDatabase open() =>
      FushiDatabase(dir.path, hostContext: DatabaseHostContext.forTests());

  test('已在 v193 的库升到 v194：写法列补上，存量书原样；重跑不清存好的写法', () async {
    const String toc = '[{"title":"第一章","href":"section-1.xhtml"}]';
    final raw.Database old = raw.sqlite3.open(path);
    expect(
      old
          .select("PRAGMA table_info('epub_books')")
          .map((raw.Row r) => r['name']),
      isNot(contains('text_chapter_rule')),
    );
    old.execute(
      'INSERT INTO epub_books (book_key, uid, title, epub_path, extract_dir, '
      'chapter_count, chapters_json, toc_json, imported_at) '
      "VALUES ('k', 'u', 'K', 'k.epub', 'fushi-ext:/books/k', 1, '[{}]', ?, 5)",
      <Object?>[toc],
    );
    old.close();

    final FushiDatabase first = open();
    final EpubBookRow row = (await first.getEpubBook('k'))!;
    expect(row.textChapterRule, isNull);
    expect(
      (row.uid, row.tocJson, row.chaptersJson, row.importedAt),
      ('u', toc, '[{}]', 5),
    );
    await first.updateEpubBookChapters(
      'k',
      chapterCount: 1,
      chaptersJson: '[{}]',
      textChapterRule: const Value<String?>('{"format":"symbol"}'),
    );
    await first.customStatement('PRAGMA user_version = 193');
    await first.close();

    final FushiDatabase again = open();
    final EpubBookRow kept = (await again.getEpubBook('k'))!;
    expect(kept.textChapterRule, '{"format":"symbol"}');
    expect(kept.tocJson, toc, reason: '没传目录就不动目录列');
    expect(
      (await again.customSelect('PRAGMA user_version').getSingle()).data.values,
      <Object?>[kFushiDbSchemaVersion],
    );
    await again.close();
  });
}
