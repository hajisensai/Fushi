import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/external_reader_import/external_reader_backup.dart';
import 'package:fushi/src/sync/external_reader_import/external_reader_backup_scan.dart';
import 'package:fushi/src/sync/external_reader_import/external_reader_import_service.dart';
import 'package:fushi_audio/fushi_audio_core.dart'
    show EpubBuilder, EpubManifestItem, EpubPackage, EpubTocEntry;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:path/path.dart' as p;

import 'hoshi_backup_fixture.dart';
import 'ttu_export_fixture.dart';

const String _title = '猫は本当に喋るのか!?';
const String _other = '吾輩は猫である';

int _ms(int y, int m, int d, [int h = 0]) =>
    DateTime(y, m, d, h).millisecondsSinceEpoch;

/// Original EPUB of the fixture book: same manifest ids as ッツ's sections
/// (`ttu-<id>`), but different file paths, the way a user's own copy looks.
Uint8List _originalEpub(String title) => EpubBuilder.assemblePackage(
  EpubPackage(
    identifier: 'original',
    title: title,
    languageTag: 'ja',
    manifest: <EpubManifestItem>[
      for (final (String id, String body) in <(String, String)>[
        ('titlepage', '<p>表紙</p>'),
        ('p-001', '<p>$kTtuChapter1</p>'),
        ('p-002', '<p>$kTtuChapter1b</p>'),
        ('p-003', '<p>$kTtuChapter2</p>'),
      ])
        EpubManifestItem.xhtml(
          id: id,
          href: 'item/xhtml/${id.hashCode.abs()}.xhtml',
          xhtml:
              '<?xml version="1.0" encoding="utf-8"?>\n'
              '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title>'
              '</head><body>$body</body></html>',
        ),
    ],
    spine: const <String>['titlepage', 'p-001', 'p-002', 'p-003'],
    toc: const <EpubTocEntry>[],
  ),
);

void main() {
  late Directory tempRoot;
  late FushiDatabase db;
  late int profileId;
  final int now = _ms(2026, 12, 18, 12);
  final int bookmarkAt = _ms(2026, 3, 1, 21);
  // ッツ stamps milliseconds; the completedAt column keeps whole seconds.
  final int finishedAt = _ms(2026, 3, 2, 22) + 1234;

  setUp(() async {
    tempRoot = Directory.systemTemp.createTempSync('ttu_export_import_');
    EpubStorage.debugBaseDirectoryOverride = p.join(tempRoot.path, 'books');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    profileId = await db.insertProfile(
      ProfilesCompanion.insert(name: 'Main', createdAt: 1, updatedAt: 1),
    );
    await db.setPref(kActiveProfileIdPrefKey, profileId.toString());
  });

  tearDown(() async {
    await db.close();
    EpubStorage.debugBaseDirectoryOverride = null;
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  ExternalReaderImportService service() =>
      ExternalReaderImportService(db: db, clock: () => now);

  /// One book read halfway into 第二章 (ッツ offset 34 + 24 of 48), two
  /// reading days, finished on the second; plus a book with stats only.
  Map<String, Object> entries({int explored = kTtuChapter2Start + 24}) =>
      <String, Object>{
        ...ttuBookEntries(
          _title,
          exploredCharCount: explored,
          bookmarkAt: bookmarkAt,
          statistics: <Map<String, Object?>>[
            ttuDay(
              _title,
              '2026-03-01',
              chars: 50,
              seconds: 1200,
              modified: _ms(2026, 3, 1, 23),
            ),
            ttuDay(
              _title,
              '2026-03-02',
              chars: 32,
              seconds: 600,
              modified: finishedAt,
              completed: true,
            ),
          ],
          audioBook: (positionSec: 95.5, modifiedAt: _ms(2026, 3, 1, 22)),
        ),
        ...ttuBookEntries(
          _other,
          withBookData: false,
          statistics: <Map<String, Object?>>[
            ttuDay(
              _other,
              '2026-01-05',
              chars: 300,
              seconds: 900,
              modified: _ms(2026, 1, 5, 23),
            ),
          ],
        ),
      };

  String writeZip([Map<String, Object>? e]) => writeTtuExportZip(
    p.join(tempRoot.path, 'ttu-reader-export-12-18-2026.zip'),
    e ?? entries(),
  ).path;

  Future<List<StudySegmentRow>> segmentsFor(String title) =>
      db.getStudySegmentsForMedia(
        mediaKind: kActivityMediaBook,
        mediaKey: sanitizeTtuFilename(title),
      );

  int sumChars(List<StudySegmentRow> rows) =>
      rows.fold<int>(0, (int a, StudySegmentRow r) => a + r.chars);

  group('scan', () {
    void expectFixtureBooks(ExternalReaderBackup backup) {
      expect(backup.kind, ExternalReaderBackupKind.ttu);
      final Map<String, ExternalReaderBook> byTitle =
          <String, ExternalReaderBook>{
            for (final ExternalReaderBook b in backup.books) b.title: b,
          };
      expect(byTitle.keys, unorderedEquals(<String>[_title, _other]));
      final ExternalReaderBook book = byTitle[_title]!;
      // Folder `猫は本当に喋るのか!%3F` → the real title.
      expect(book.directory, endsWith(sanitizeTtuFilename(_title)));
      expect(book.content, isA<ExternalReaderTtuBookContent>());
      expect(book.isTtuRebuild, isTrue);
      expect(book.bookmark!.characterCount, kTtuChapter2Start + 24);
      expect(book.bookmark!.lastModifiedAt, bookmarkAt);
      expect(book.bookInfo!.characterCount, kTtuFixtureCharacters);
      expect(book.dailyRecords.map((r) => r.dateKey), <String>[
        '2026-03-01',
        '2026-03-02',
      ]);
      expect(book.completedAt, finishedAt);
      expect(book.audioPosition!.positionMs, 95500);
      final ExternalReaderBook statsOnly = byTitle[_other]!;
      expect(statsOnly.content, isNull);
      expect(statsOnly.bookmark, isNull);
      expect(statsOnly.dailyRecords, hasLength(1));
    }

    test('an export zip', () async {
      expectFixtureBooks(await scanExternalReaderBackup(writeZip()));
    });

    test('a downloaded ttu-reader-data folder', () async {
      final Directory root = writeTtuExportFolder(
        p.join(tempRoot.path, 'download'),
        <String, Object>{
          for (final MapEntry<String, Object> e in entries().entries)
            'ttu-reader-data/${e.key}': e.value,
          'ttu-reader-data/.DS_Store': 'junk',
        },
      );
      expectFixtureBooks(await scanExternalReaderBackup(root.path));
    });

    test('the newest progress file wins', () async {
      final String dir = sanitizeTtuFilename(_title);
      final ExternalReaderBackup backup = await scanExternalReaderBackup(
        writeZip(<String, Object>{
          ...ttuBookEntries(_title, exploredCharCount: 10, bookmarkAt: 2000),
          '$dir/progress_1_6_1000_0.9.json': <String, Object?>{
            'exploredCharCount': 70,
            'progress': 0.9,
            'lastBookmarkModified': 1000,
          },
        }),
      );
      expect(backup.books.single.bookmark!.characterCount, 10);
    });

    test('files of another schema version are not read', () async {
      expect(
        () async => scanExternalReaderBackup(
          writeZip(
            ttuBookEntries(_title, exploredCharCount: 10, version: '2_0'),
          ),
        ),
        throwsA(
          isA<ExternalReaderBackupFormatException>().having(
            (ExternalReaderBackupFormatException e) => e.message,
            'message',
            contains('unsupported'),
          ),
        ),
      );
    });

    test('a zip with nothing from either reader is rejected', () async {
      expect(
        () async => scanExternalReaderBackup(
          writeTtuExportZip(p.join(tempRoot.path, 'x.zip'), <String, Object>{
            'notes.txt': 'hello',
          }).path,
        ),
        throwsA(isA<ExternalReaderBackupFormatException>()),
      );
    });
  });

  group('import', () {
    test('preview counts the rebuilt books', () async {
      final ExternalReaderImportPreview preview = await service().preview(
        await scanExternalReaderBackup(writeZip()),
      );
      expect(preview.newBooks, 1);
      expect(preview.rebuiltBooks, 1);
      expect(preview.statsOnlyBooks, 1);
      expect(preview.positions, 1);
    });

    test(
      'rebuilds the book and lands position, finish, audio and stats',
      () async {
        final ExternalReaderImportReport report = await service().run(
          await scanExternalReaderBackup(writeZip()),
        );
        expect(report.failures, isEmpty);
        expect(report.booksImported, 1);
        expect(report.booksRebuilt, 1);
        expect(report.positionsWritten, 1);
        expect(report.booksMarkedCompleted, 1);
        expect(report.audioPositionsWritten, 1);
        expect(report.daysImported, 3);

        final EpubBookRow row = (await db.getEpubBook(
          sanitizeTtuFilename(_title),
        ))!;
        expect(row.title, _title);
        // Half way through 第二章 (section 3 of the rebuilt spine).
        final ReaderPositionRow pos = (await db.getReaderPosition(row.uid))!;
        expect(pos.sectionIndex, 3);
        expect(pos.normCharOffset, 5000);
        // ッツ's explicit finish moment, not the bookmark's.
        expect(row.completedAt?.millisecondsSinceEpoch, finishedAt - 234);
        expect(
          (await AudiobookStateStore(db).position(row.bookKey)).positionMs,
          95500,
        );
        expect(sumChars(await segmentsFor(_title)), 82);
        // Stats of a book that is not in the export still land, by title.
        expect(sumChars(await segmentsFor(_other)), 300);
      },
    );

    test('re-importing the same export changes nothing', () async {
      final String path = writeZip();
      await service().run(await scanExternalReaderBackup(path));
      final List<StudySegmentRow> before = await db.getStudySegments(
        allProfiles: true,
      );
      final ExternalReaderImportReport again = await service().run(
        await scanExternalReaderBackup(path),
      );
      expect(again.booksImported, 0);
      expect(again.booksMatched, 1);
      expect(again.positionsWritten, 0);
      expect(again.booksMarkedCompleted, 0);
      expect(again.audioPositionsWritten, 0);
      expect(again.daysImported, 0);
      expect(again.segmentsWritten, 0);
      final List<StudySegmentRow> after = await db.getStudySegments(
        allProfiles: true,
      );
      expect(after, hasLength(before.length));
      expect(sumChars(after), sumChars(before));
    });

    test(
      'a book already in the library keeps its EPUB and maps by manifest id',
      () async {
        final File original = File(p.join(tempRoot.path, 'original.epub'))
          ..writeAsBytesSync(_originalEpub(_title));
        final String key = await EpubImporter.importFromPath(
          db: db,
          filePath: original.path,
          fileName: '$_title.epub',
        );
        final ExternalReaderImportReport report = await service().run(
          await scanExternalReaderBackup(writeZip()),
        );
        expect(report.booksImported, 0);
        expect(report.booksRebuilt, 0);
        expect(report.booksMatched, 1);
        final EpubBookRow row = (await db.getEpubBook(key))!;
        final ReaderPositionRow pos = (await db.getReaderPosition(row.uid))!;
        expect(pos.sectionIndex, 3);
        expect(pos.normCharOffset, 5000);
      },
    );

    test(
      'the same daily record from a Hoshi backup and a ッツ export counts once',
      () async {
        // Hoshi Android stores ッツ-format daily records; both containers must
        // produce the same segment identities.
        final String hoshi = writeHoshiBackup(
          p.join(tempRoot.path, 'Books.hoshi'),
          <String, Object>{
            '$_other/metadata.json': <String, Object?>{'title': _other},
            '$_other/statistics.json': <Object?>[
              ttuDay(
                _other,
                '2026-01-05',
                chars: 300,
                seconds: 900,
                modified: _ms(2026, 1, 5, 23),
              ),
            ],
          },
        ).path;
        await service().run(await scanExternalReaderBackup(hoshi));
        final int afterHoshi = sumChars(await segmentsFor(_other));
        expect(afterHoshi, 300);
        await service().run(await scanExternalReaderBackup(writeZip()));
        expect(sumChars(await segmentsFor(_other)), afterHoshi);
      },
    );

    test('a broken bookdata zip fails that book only', () async {
      final String dir = sanitizeTtuFilename(_title);
      final ExternalReaderImportReport report = await service().run(
        await scanExternalReaderBackup(
          writeZip(<String, Object>{
            '$dir/bookdata_1_6_82_1_2.zip': 'not a zip',
            ...ttuBookEntries(
              _other,
              withBookData: false,
              statistics: <Map<String, Object?>>[
                ttuDay(
                  _other,
                  '2026-01-05',
                  chars: 300,
                  seconds: 900,
                  modified: 5,
                ),
              ],
            ),
          }),
        ),
      );
      expect(report.booksImported, 0);
      expect(report.failures.single.title, _title);
      expect(sumChars(await segmentsFor(_other)), 300);
    });
  });
}
