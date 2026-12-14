import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../../packages/fushi_core/test/support/legacy_ladder_fixture.dart';

void main() {
  test(
    'v103 migration preserves books and persists canonical aliases on reopen',
    () async {
      final Directory directory = Directory.systemTemp.createTempSync(
        'aliases104',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final String path = '${directory.path}/test.db';
      createV182File(path);
      final sqlite.Database raw = sqlite.sqlite3.open(path);
      raw.execute(
        'INSERT INTO epub_books (book_key, uid, title, epub_path, extract_dir, '
        'chapter_count, chapters_json, imported_at) '
        "VALUES ('actual-title', 'book-uid', 'Title', '/book.epub', '/book', 1, '[]', 10)",
      );
      raw.execute('DROP TABLE collection_book_aliases');
      raw.execute('PRAGMA user_version = 103');
      raw.dispose();
      final FushiDatabase migrated = FushiDatabase.atFile(
        path,
        isMainProcess: false,
      );
      expect(await migrated.resolveEpubBookUid('actual-title'), 'book-uid');
      expect(await migrated.getCollectionBookAliases(), isEmpty);
      await migrated.setCollectionBookAlias('book-uid', 'remote-key');
      await migrated.close();
      final FushiDatabase reopened = FushiDatabase.atFile(
        path,
        isMainProcess: false,
      );
      addTearDown(reopened.close);
      expect(await reopened.getCollectionBookAliases(), <String, String>{
        'remote-key': 'book-uid',
      });
      expect(
        await reopened.resolveEpubBookKeyByUid('book-uid'),
        'actual-title',
      );
    },
  );
}
