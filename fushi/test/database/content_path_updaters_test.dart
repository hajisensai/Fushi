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
        rootRegistry.readPathNullable(row.extractDir),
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
        rootRegistry.readPathNullable(row.extractDir),
        '/old/Bk',
        reason: 'null → unchanged',
      );
      expect(row.coverPath, '/old/cover.jpg', reason: 'null → unchanged');
    });
  });

  group('updateAudiobookPaths (full-data backup restore)', () {
    test('rewrites audioRoot/audioPathsJson/alignmentPath', () async {
      final db = await _openDb();
      await db.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: 'Bk',
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored('/old/audiobooks/h/align.srt'),
          audioRoot: Value(rootRegistry.toStored('/old/audiobooks/h')),
          audioPathsJson: const Value('["/old/audiobooks/h/a.mp3"]'),
        ),
      );

      await db.updateAudiobookPaths(
        'Bk',
        audioRoot: rootRegistry.toStored('/new/audiobooks/h'),
        audioPathsJson: '["/new/audiobooks/h/a.mp3"]',
        alignmentPath: rootRegistry.toStored('/new/audiobooks/h/align.srt'),
      );

      final row = await db.getAudiobookByBookKey('Bk');
      expect(
        rootRegistry.readPathNullable(row!.audioRoot),
        '/new/audiobooks/h',
      );
      expect(row.audioPathsJson, '["/new/audiobooks/h/a.mp3"]');
      expect(
        rootRegistry.readPathNullable(row.alignmentPath),
        '/new/audiobooks/h/align.srt',
      );
      expect(row.alignmentFormat, 'srt', reason: 'non-path column untouched');
    });
  });
}
