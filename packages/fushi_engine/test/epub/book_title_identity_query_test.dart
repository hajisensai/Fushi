// 入库判重是索引定位，不枚举书库；结论与整库判定一致。
import 'package:drift/drift.dart' show ApplyInterceptor, QueryRow, Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_content_restore.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:test/test.dart';

import '../support/query_counter.dart';

void main() {
  late QueryCounter counter;
  late FushiDatabase db;

  setUp(() {
    counter = QueryCounter();
    db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
  });
  tearDown(() => db.close());

  Future<void> add(String title, {String? bookKey}) => db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: bookKey ?? sanitizeTtuFilename(title),
      title: title,
      epubPath: 'x.epub',
      extractDir: rootRegistry.toStored('/b/$title'),
      chapterCount: 1,
      chaptersJson: '[]',
      importedAt: 1000,
      format: const Value<String>('epub'),
    ),
  );

  Future<String> place(String title) =>
      EpubImporter.placeUnderResolvedTitle<String>(
        db: db,
        proposedTitle: title,
        policy: const DuplicatePolicy.suffix(restoreMissing: false),
        format: 'epub',
        restore: (EpubBookRow _) => fail('no restore'),
        place: (String storedTitle, String key, LiveExtractDirs _) async {
          await add(storedTitle, bookKey: key);
          return storedTitle;
        },
      );

  test('定名结论与整库快照判重一致：特殊字符、后缀占用、在线漫画行', () async {
    for (final String title in <String>[
      'Plain',
      'Plain (2)',
      'Plain (4)',
      'Plainer',
      'A: B/C?',
      'A: B/C? (2)',
      'dots...',
      '星*空',
      '50% off',
    ]) {
      await add(title);
    }
    await add('Online Work', bookKey: 'online|42');
    await add('Online Work (2)', bookKey: 'online|43');

    for (final String proposed in <String>[
      'Plain',
      'Plain (2)',
      'Plaine',
      'A: B/C?',
      'A%3A B/C?',
      'dots...',
      'dots..',
      '星*空',
      '50% off',
      'Online Work',
      'nothing',
    ]) {
      final List<String> all = <String>[
        for (final EpubBookMeta b in await db.getEpubBookMetas()) b.title,
      ];
      final String expected = await resolveDuplicateTitle(
        existingTitles: all,
        proposedTitle: proposed,
      );
      expect(
        (await findBookByTitleIdentity(db, proposed)) != null,
        all.map(sanitizeTtuFilename).contains(sanitizeTtuFilename(proposed)),
        reason: proposed,
      );
      expect(await place(proposed), expected, reason: proposed);
    }
  });

  test('读回的行数与书库大小无关', () async {
    Future<int> rowsFor(int size) async {
      while ((await db.getEpubBookMetas()).length < size) {
        await add('Book ${(await db.getEpubBookMetas()).length}');
      }
      counter.reset();
      await place('Fresh $size');
      return counter.rows;
    }

    final int small = await rowsFor(20);
    expect(await rowsFor(300), small);
  });

  test('判重查询走主键 / 标题索引，不扫整表', () async {
    counter.reset();
    await db.getEpubBookMetas(sharingTitle: 'X');
    final String sql = counter.selects.single;
    final List<String> plan = <String>[
      for (final QueryRow r
          in await db
              .customSelect('EXPLAIN QUERY PLAN ${sql.replaceAll('?', "'x'")}')
              .get())
        r.read<String>('detail'),
    ];
    expect(
      plan.where((String d) => d.startsWith('SCAN')),
      isEmpty,
      reason: '$plan',
    );
  });
}
