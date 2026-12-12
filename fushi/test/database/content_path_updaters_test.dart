import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';

Future<FushiDatabase> _openDb() async {
  final db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

void main() {
  group('updateEpubBookContentPaths (full-data backup restore)', () {
    test('rewrites only the supplied path columns', () async {
      final db = await _openDb();
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'Bk',
          title: 'Bk',
          epubPath: '/old/fushi_books/Bk/original.epub',
          extractDir: rootRegistry.toStored('/old/fushi_books/Bk'),
          chapterCount: 1,
          chaptersJson: '["c"]',
          importedAt: 0,
          coverPath: const Value('/old/fushi_books/Bk/cover.jpg'),
        ),
      );

      await db.updateEpubBookContentPaths(
        'Bk',
        epubPath: '/new/fushi_books/Bk/original.epub',
        extractDir: rootRegistry.toStored('/new/fushi_books/Bk'),
        coverPath: '/new/fushi_books/Bk/cover.jpg',
      );

      final row = await db.getEpubBook('Bk');
      expect(row!.epubPath, '/new/fushi_books/Bk/original.epub');
      expect(
        rootRegistry.resolveNullable(row.extractDir),
        '/new/fushi_books/Bk',
      );
      expect(row.coverPath, '/new/fushi_books/Bk/cover.jpg');
      expect(row.title, 'Bk', reason: 'non-path columns untouched');
    });

    test('null arguments leave columns unchanged', () async {
      final db = await _openDb();
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'Bk',
          title: 'Bk',
          epubPath: '/old/Bk.epub',
          extractDir: rootRegistry.toStored('/old/Bk'),
          chapterCount: 1,
          chaptersJson: '["c"]',
          importedAt: 0,
          coverPath: const Value('/old/cover.jpg'),
        ),
      );

      await db.updateEpubBookContentPaths('Bk', epubPath: '/new/Bk.epub');

      final row = await db.getEpubBook('Bk');
      expect(row!.epubPath, '/new/Bk.epub');
      expect(
        rootRegistry.resolveNullable(row.extractDir),
        '/old/Bk',
        reason: 'null → unchanged',
      );
      expect(row.coverPath, '/old/cover.jpg', reason: 'null → unchanged');
    });
  });
}
