import 'package:drift/native.dart';
import 'package:drift/drift.dart' show Value;
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';

void main() {
  late FushiDatabase db;
  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<String> addBook() => db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: 'override-book',
      title: 'Override book',
      epubPath: '/tmp/override-book',
      extractDir: rootRegistry.toStored('/tmp/override-book'),
      chapterCount: 1,
      chaptersJson: '[]',
      importedAt: 1,
      format: Value(BookFormat.manga.dbValue),
    ),
  );

  test('作品覆盖按 uid LWW 保存、读取和 reset tombstone', () async {
    final String bookKey = await addBook();
    final EpubBookRow book = (await db.getEpubBook(bookKey))!;
    await db.setMangaReaderOverride(book.uid, <String, Object?>{
      'mode': 'longStripGaps',
      'scale': 'fitWidth',
    });
    final MangaReaderOverrideRow first = (await db.getMangaReaderOverride(
      book.uid,
    ))!;
    expect(first.deleted, isFalse);
    expect(first.overridesJson, contains('longStripGaps'));

    expect(
      await db.mergeMangaReaderOverride(
        book.uid,
        overridesJson: '{"mode":"pagedVertical"}',
        updatedAt: first.updatedAt - 1,
        deleted: false,
      ),
      isFalse,
    );
    expect(
      (await db.getMangaReaderOverride(book.uid))!.overridesJson,
      contains('longStripGaps'),
    );

    expect(
      await db.mergeMangaReaderOverride(
        book.uid,
        overridesJson: '{}',
        updatedAt: first.updatedAt + 10,
        deleted: true,
      ),
      isTrue,
    );
    final MangaReaderOverrideRow reset = (await db.getMangaReaderOverride(
      book.uid,
    ))!;
    expect(reset.deleted, isTrue);
    expect(reset.overridesJson, '{}');
  });

  // wave1f 复审：坏文本 / 非对象 JSON 不当空表（空表会落成删除墓碑按 LWW 删掉本机
  // 覆写），抛 FormatException 交给调用方，本机那行原样不动。
  test('坏覆写文本抛 FormatException，不写删除墓碑', () async {
    final String bookKey = await addBook();
    final EpubBookRow book = (await db.getEpubBook(bookKey))!;
    await db.setMangaReaderOverride(book.uid, <String, Object?>{
      'mode': 'longStripGaps',
    });
    final MangaReaderOverrideRow before = (await db.getMangaReaderOverride(
      book.uid,
    ))!;
    for (final String bad in <String>['{"mode":', '[]', '"x"', 'null']) {
      await expectLater(
        db.mergeMangaReaderOverride(
          book.uid,
          overridesJson: bad,
          updatedAt: before.updatedAt + 10,
          deleted: false,
        ),
        throwsFormatException,
        reason: bad,
      );
    }
    final MangaReaderOverrideRow after = (await db.getMangaReaderOverride(
      book.uid,
    ))!;
    expect(after.deleted, isFalse);
    expect(after.updatedAt, before.updatedAt);
    expect(after.overridesJson, before.overridesJson);
  });
}
