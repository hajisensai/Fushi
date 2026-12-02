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
  group('ReaderPositions table', () {
    test('upsert and retrieve by bookUid', () async {
      final db = await _openDb();
      final now = DateTime.now().millisecondsSinceEpoch;

      await db.upsertReaderPosition(
        ReaderPositionsCompanion.insert(
          bookUid: 'book-42',
          sectionIndex: 3,
          normCharOffset: 1500,
          updatedAt: now,
        ),
      );

      final row = await db.getReaderPosition('book-42');
      expect(row, isNotNull);
      expect(row!.sectionIndex, 3);
      expect(row.normCharOffset, 1500);
    });

    test('getReaderPosition returns null for absent book', () async {
      final db = await _openDb();

      expect(await db.getReaderPosition('book-999'), isNull);
    });

    test('upsert replaces existing position', () async {
      final db = await _openDb();
      final now = DateTime.now().millisecondsSinceEpoch;

      await db.upsertReaderPosition(
        ReaderPositionsCompanion.insert(
          bookUid: 'book-1',
          sectionIndex: 0,
          normCharOffset: 0,
          updatedAt: now,
        ),
      );
      await db.upsertReaderPosition(
        ReaderPositionsCompanion.insert(
          bookUid: 'book-1',
          sectionIndex: 5,
          normCharOffset: 3000,
          updatedAt: now + 1000,
        ),
      );

      final row = await db.getReaderPosition('book-1');
      expect(row!.sectionIndex, 5);
      expect(row.normCharOffset, 3000);
    });

    test('deleteReaderPosition removes the row', () async {
      final db = await _openDb();
      final now = DateTime.now().millisecondsSinceEpoch;
      await db.upsertReaderPosition(
        ReaderPositionsCompanion.insert(
          bookUid: 'book-10',
          sectionIndex: 0,
          normCharOffset: 0,
          updatedAt: now,
        ),
      );

      final count = await db.deleteReaderPosition('book-10');

      expect(count, 1);
      expect(await db.getReaderPosition('book-10'), isNull);
    });

    test('charOffset defaults to -1 and round-trips (BUG-162)', () async {
      final db = await _openDb();
      final now = DateTime.now().millisecondsSinceEpoch;
      // 默认 -1（= 无精确偏移）。
      await db.upsertReaderPosition(
        ReaderPositionsCompanion.insert(
          bookUid: 'book-co',
          sectionIndex: 1,
          normCharOffset: 4200,
          updatedAt: now,
        ),
      );
      expect((await db.getReaderPosition('book-co'))!.charOffset, -1);

      // 精确偏移往返。
      await db.upsertReaderPosition(
        ReaderPositionsCompanion(
          bookUid: const Value('book-co'),
          sectionIndex: const Value(1),
          normCharOffset: const Value(4200),
          charOffset: const Value(1234),
          updatedAt: Value(now),
        ),
      );
      final row = await db.getReaderPosition('book-co');
      expect(row!.charOffset, 1234);
    });
  });

  group('Bookmarks table', () {
    test('insert bookmark via raw table and retrieve', () async {
      final db = await _openDb();
      final now = DateTime.now().millisecondsSinceEpoch;

      final bookKey = await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'Novel',
          title: 'Novel',
          epubPath: '/tmp/novel.epub',
          extractDir: rootRegistry.toStored('/tmp/novel'),
          chapterCount: 10,
          chaptersJson: '[]',
          importedAt: now,
        ),
      );

      // v82：bookmarks 键 = epub_books.uid（insertEpubBook 自动生成，取回换算）。
      await db
          .into(db.bookmarks)
          .insert(
            BookmarksCompanion.insert(
              bookUid: (await db.resolveEpubBookUid(bookKey))!,
              sectionIndex: 2,
              normCharOffset: 500,
              label: 'Important Part',
              createdAt: now,
            ),
          );

      final rows = await db.select(db.bookmarks).get();
      expect(rows, hasLength(1));
      expect(rows.single.label, 'Important Part');
      expect(rows.single.sectionIndex, 2);
    });

    test('deleting epub book cascades to bookmarks', () async {
      final db = await _openDb();
      final now = DateTime.now().millisecondsSinceEpoch;
      final bookKey = await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'Book',
          title: 'Book',
          epubPath: '/p',
          extractDir: rootRegistry.toStored('/d'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: now,
        ),
      );
      await db
          .into(db.bookmarks)
          .insert(
            BookmarksCompanion.insert(
              bookUid: (await db.resolveEpubBookUid(bookKey))!,
              sectionIndex: 0,
              normCharOffset: 0,
              label: 'Mark',
              createdAt: now,
            ),
          );

      await db.deleteEpubBook(bookKey);

      final rows = await db.select(db.bookmarks).get();
      expect(rows, isEmpty);
    });
  });
}
