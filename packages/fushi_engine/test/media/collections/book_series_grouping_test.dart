// 系列归组的唯一生产入口 [BookSeriesGrouping.settle]：书架没变过就不重跑；任何会改变
// 归组结果的写入（含别的连接写同一个文件）之后都会重新归组。
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor, Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/collections/book_series_grouper.dart';
import 'package:fushi_engine/media/media_pref_keys.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/query_counter.dart';

Future<void> _addBook(
  FushiDatabase db,
  String title, {
  String? sourceMetadata = '{}',
  String? extractDir,
}) => db.insertEpubBook(
  EpubBooksCompanion.insert(
    bookKey: title,
    title: title,
    epubPath: '/m/$title',
    extractDir: rootRegistry.toStored(extractDir ?? '/m/$title'),
    chapterCount: 1,
    chaptersJson: '[]',
    importedAt: 1000,
    format: const Value<String>('epub'),
    sourceMetadata: Value<String?>(sourceMetadata),
  ),
);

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

  Future<BookSeriesGroupSummary> settle() => BookSeriesGrouping.of(db).settle();

  /// 归组自己写过库之后要再跑一遍才算收敛。
  Future<void> converge() async {
    await settle();
    await settle();
  }

  /// 跑一次归组并断言它没有真的重算（只有一条变更核对）。
  Future<void> expectUntouched({int selects = 1}) async {
    counter.reset();
    final BookSeriesGroupSummary summary = await settle();
    expect(counter.selects, hasLength(selects), reason: '$counter');
    expect(counter.writes, isEmpty);
    expect(summary.createdCollectionIds, isEmpty);
    expect(summary.updatedCollectionIds, isEmpty);
  }

  Future<int> memberCount(String name) async {
    final MediaCollectionRow? c = await db.getMediaCollectionByNaturalKey(
      name,
      'playlist',
    );
    return c == null ? -1 : (await db.getCollectionItems(c.id)).length;
  }

  test('书架没变过：第二次起只付一条核对，不读任何书架表', () async {
    for (int i = 1; i <= 3; i++) {
      await _addBook(db, '測試物語 $i');
    }
    expect((await settle()).createdCollectionIds, hasLength(1));
    await settle(); // 归组自己写过库，收敛一轮。
    await expectUntouched();
    await expectUntouched();
    expect(counter.selectsMatching('epub_books'), 0);
  });

  test('加书、删合集、移出成员之后都会重新归组', () async {
    await _addBook(db, '測試物語 1');
    await _addBook(db, '測試物語 2');
    await converge();
    expect(await memberCount('測試物語'), 2);

    await _addBook(db, '測試物語 3');
    expect((await settle()).updatedCollectionIds, hasLength(1));
    expect(await memberCount('測試物語'), 3);
    await settle();
    await expectUntouched();

    // 移出：成员墓碑让它不被放回，但归组确实重新看过。
    final MediaCollectionRow c = (await db.getMediaCollectionByNaturalKey(
      '測試物語',
      'playlist',
    ))!;
    final String third = (await db.resolveEpubBookUid('測試物語 3'))!;
    await db.removeFromCollection(c.id, MediaKind.epub, third);
    counter.reset();
    await settle();
    expect(counter.selectsMatching('epub_books'), greaterThan(0));
    expect(await memberCount('測試物語'), 2);

    // 删合集：删除墓碑挡住复活。
    await db.deleteMediaCollection(c.id);
    await converge();
    expect(await memberCount('測試物語'), -1);
  });

  test('改名覆盖变了会重新归组；无关偏好变了只重读改名覆盖', () async {
    await _addBook(db, '測試物語 1');
    await _addBook(db, 'unrelated title');
    await converge();
    expect(await memberCount('測試物語'), -1);

    await db.setPref('some_unrelated_setting', 'i:1');
    // 核对 + 重读改名覆盖。
    await expectUntouched(selects: 2);
    await expectUntouched();

    await db.setPref(
      dbSourcePrefKey(
        kReaderSourcePersistedKey,
        overrideTitleKeyFor(readerBookMediaIdentifierFor('unrelated title')),
      ),
      PrefCodec.encode('測試物語 2'),
    );
    expect((await settle()).createdCollectionIds, hasLength(1));
    expect(await memberCount('測試物語'), 2);
  });

  test('归组途中又写入 → 不算跟上，下一次补归', () async {
    await _addBook(db, '測試物語 1');
    await converge();
    final Future<BookSeriesGroupSummary> running = settle();
    final Future<void> writing = _addBook(db, '測試物語 2');
    await (running, writing).wait;
    await settle();
    expect(await memberCount('測試物語'), 2);
  });

  test('并发调用排队：各自轮到时重新核对，不重复归组', () async {
    await _addBook(db, '測試物語 1');
    await _addBook(db, '測試物語 2');
    final List<BookSeriesGroupSummary> all = await Future.wait(
      <Future<BookSeriesGroupSummary>>[settle(), settle(), settle()],
    );
    expect(
      all.expand((BookSeriesGroupSummary s) => s.createdCollectionIds),
      hasLength(1),
    );
  });

  test('别的连接写同一个库文件也会触发重新归组', () async {
    final Directory dir = Directory.systemTemp.createTempSync('fushi_group_');
    final File file = File(p.join(dir.path, 'fushi.db'));
    final FushiDatabase a = FushiDatabase.forTesting(NativeDatabase(file));
    final FushiDatabase b = FushiDatabase.forTesting(NativeDatabase(file));
    try {
      await _addBook(a, '測試物語 1');
      await BookSeriesGrouping.of(a).settle();
      await BookSeriesGrouping.of(a).settle();
      await _addBook(b, '測試物語 2');
      expect(
        (await BookSeriesGrouping.of(a).settle()).createdCollectionIds,
        hasLength(1),
      );
    } finally {
      await a.close();
      await b.close();
      dir.deleteSync(recursive: true);
    }
  });

  test('正文目录暂时不在的书：每次仍补读系列声明，目录回来就写入', () async {
    final Directory dir = Directory.systemTemp.createTempSync('fushi_opf_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final Directory book = Directory(p.join(dir.path, 'book'));
    await _addBook(db, 'someBook', sourceMetadata: null, extractDir: book.path);
    await converge();
    // 核对 + 待补书单。
    await expectUntouched(selects: 2);

    Directory(p.join(book.path, 'META-INF')).createSync(recursive: true);
    File(p.join(book.path, 'META-INF', 'container.xml')).writeAsStringSync(
      '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
      '<rootfiles><rootfile full-path="c.opf"/></rootfiles></container>',
    );
    File(p.join(book.path, 'c.opf')).writeAsStringSync(
      '<package xmlns="http://www.idpf.org/2007/opf"><metadata/></package>',
    );
    await settle();
    expect(await db.getEpubBooksMissingSourceMetadata(), isEmpty);
  });

  test('归组查询条数不随系列数增长：墓碑各取一次', () async {
    Future<int> measure(int from, int to) async {
      for (int i = from; i < to; i++) {
        await _addBook(
          db,
          'Q${String.fromCharCodes(<int>[97 + i ~/ 26, 97 + i % 26])} 1',
        );
      }
      counter.reset();
      await BookSeriesGrouper(db).groupAll();
      return counter.selects.length;
    }

    final int small = await measure(0, 20);
    expect(await measure(20, 100), small);
  });
}
