import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 书级进度的唯一判据与读写口（设计 §3.9 L1）：漫画的进度只在章状态上，单章作品的书级
/// 进度是那一章的逐位投影，章节式没有书级进度，`reader_positions` 拒收漫画。
String _descriptor({
  required String runtime,
  required String seriesKey,
  bool chaptered = false,
  int version = 3,
}) => jsonEncode(<String, Object?>{
  'type': 'hibiki-online-manga',
  'version': version,
  'runtime': runtime,
  'extensionPackage': 'pkg',
  'sourceId': 'src',
  'series': <String, Object?>{
    'key': seriesKey,
    'title': 'T',
    'raw': <String, Object?>{if (chaptered) 'chaptered': true},
  },
  'chapters': <Object?>[
    <String, Object?>{'key': seriesKey, 'name': ''},
  ],
});

Future<void> _insertBook(
  FushiDatabase db, {
  required String key,
  String format = 'manga',
  String? sourceMetadata,
}) => db
    .into(db.epubBooks)
    .insert(
      EpubBooksCompanion.insert(
        bookKey: key,
        uid: Value<String>('u-$key'),
        title: 'T $key',
        epubPath: 'manga.json',
        extractDir: StoredPath.external('/m/$key'),
        chapterCount: 10,
        chaptersJson: '[]',
        importedAt: 1,
        format: Value<String>(format),
        sourceMetadata: Value<String?>(sourceMetadata),
      ),
    );

void main() {
  group('BookProgressShape.of', () {
    BookProgressShape of(String format, String? meta) =>
        BookProgressShape.of(format: format, sourceMetadata: meta);

    test('非漫画一律在 reader_positions', () {
      expect(of('epub', null), isA<TextBookProgress>());
      expect(of('pdf', null), isA<TextBookProgress>());
      expect(
        of('epub', _descriptor(runtime: 'interconnect', seriesKey: 'k')),
        isA<TextBookProgress>(),
      );
    });

    test('本地卷（无描述符 / 读不懂的描述符）→ fushi:volume', () {
      const MangaVolumeProgress local = MangaVolumeProgress(
        kLocalVolumeChapterKey,
      );
      expect(kLocalVolumeChapterKey, 'fushi:volume');
      expect(of('manga', null), local);
      expect(of('manga', ''), local);
      expect(of('manga', '{not json'), local);
      expect(of('manga', '{"type":"epub-series","series":null}'), local);
      // 作品 key 为空、运行时未知、版本不认识：整条描述符无效（与 app 的 tryParse 同判据）。
      expect(of('manga', _descriptor(runtime: 'mihon', seriesKey: '')), local);
      expect(of('manga', _descriptor(runtime: 'nope', seriesKey: 'k')), local);
      expect(
        of('manga', _descriptor(runtime: 'mihon', seriesKey: 'k', version: 9)),
        local,
      );
    });

    test('互联单卷 → 它唯一那一章（对端 bookKey）', () {
      expect(
        of('manga', _descriptor(runtime: 'interconnect', seriesKey: 'peer-1')),
        const MangaVolumeProgress('peer-1'),
      );
    });

    test('章节式：在线源条目与互联章节式，没有书级进度', () {
      for (final String meta in <String>[
        _descriptor(runtime: 'mihon', seriesKey: '/m/1'),
        _descriptor(runtime: 'kavita', seriesKey: '7'),
        _descriptor(runtime: 'web', seriesKey: 'https://x/1'),
        _descriptor(runtime: 'aidoku', seriesKey: 'a', version: 2),
        _descriptor(runtime: 'interconnect', seriesKey: 'p', chaptered: true),
        jsonEncode(<String, Object?>{
          'type': 'hibiki-mihon',
          'version': 1,
          'manga': <String, Object?>{'url': '/m/legacy'},
          'chapters': <Object?>[],
        }),
      ]) {
        final BookProgressShape shape = of('manga', meta);
        expect(shape, isA<MangaChapteredProgress>(), reason: meta);
        expect(shape.hasBookLevel, isFalse);
      }
    });
  });

  group('书级进度读写', () {
    late FushiDatabase db;

    setUp(() async {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      await _insertBook(db, key: 'epub', format: 'epub');
      await _insertBook(db, key: 'pdf', format: 'pdf');
      await _insertBook(db, key: 'vol');
      await _insertBook(
        db,
        key: 'ic',
        sourceMetadata: _descriptor(runtime: 'interconnect', seriesKey: 'p-1'),
      );
      await _insertBook(
        db,
        key: 'ch',
        sourceMetadata: _descriptor(runtime: 'mihon', seriesKey: '/m/1'),
      );
    });

    tearDown(() => db.close());

    BookPosition pos(String uid, int page, int at, {int charOffset = 0}) =>
        BookPosition(
          bookUid: uid,
          sectionIndex: page,
          normCharOffset: 0,
          charOffset: charOffset,
          updatedAt: at,
        );

    test('单卷漫画落它那一章的状态，读回是逐位投影；reader_positions 一行不写', () async {
      await db.putBookPosition(pos('u-vol', 12, 100, charOffset: 345));
      await db.putBookPosition(pos('u-ic', 3, 200));
      final MangaChapterStateRow? vol = await db.getMangaChapterState(
        bookUid: 'u-vol',
        chapterKey: kLocalVolumeChapterKey,
      );
      expect(vol?.lastPage, 12);
      expect(vol?.lastFraction, 345);
      expect(vol?.updatedAt, 100);
      expect(
        (await db.getMangaChapterState(
          bookUid: 'u-ic',
          chapterKey: 'p-1',
        ))?.lastPage,
        3,
      );
      expect(await db.getAllReaderPositions(), isEmpty);
      expect(
        await db.getBookPosition('u-vol'),
        pos('u-vol', 12, 100, charOffset: 345),
      );
      expect(await db.getAllBookPositions(), <String, BookPosition>{
        'u-vol': pos('u-vol', 12, 100, charOffset: 345),
        'u-ic': pos('u-ic', 3, 200),
      });
    });

    test('书级写入保留章的页数与已读标记', () async {
      await db.saveMangaChapterState(
        bookUid: 'u-vol',
        chapterKey: kLocalVolumeChapterKey,
        lastPage: 9,
        pageCount: 10,
        readAt: 55,
      );
      await db.putBookPosition(pos('u-vol', 2, 999));
      final MangaChapterStateRow? row = await db.getMangaChapterState(
        bookUid: 'u-vol',
        chapterKey: kLocalVolumeChapterKey,
      );
      expect(row?.lastPage, 2);
      expect(row?.pageCount, 10);
      expect(row?.readAt, 55);
      expect(row?.updatedAt, 999);
    });

    // 比较后写入的裁决在书级进度仓（`ReaderProgressStore` 的 DecidedAgainst，app 的
    // reader_progress_store_test / outbound_progress_landing_cas_test 接住）；数据层只有
    // 落库原语与位置之外的附带写入。
    test('附带写入只改章的篇幅与读完标记，不动位置与时刻', () async {
      await db.putBookPosition(pos('u-vol', 4, 700, charOffset: 250));
      await db.updateMangaChapterExtent(
        bookUid: 'u-vol',
        chapterKey: kLocalVolumeChapterKey,
        pageCount: 30,
        readAt: 777,
      );
      MangaChapterStateRow? row = await db.getMangaChapterState(
        bookUid: 'u-vol',
        chapterKey: kLocalVolumeChapterKey,
      );
      expect(row?.pageCount, 30);
      expect(row?.readAt, 777);
      expect(row?.lastPage, 4);
      expect(row?.lastFraction, 250);
      expect(row?.updatedAt, 700);
      expect(row?.viewedAt, 700);
      await db.updateMangaChapterExtent(
        bookUid: 'u-vol',
        chapterKey: kLocalVolumeChapterKey,
        unread: true,
      );
      row = await db.getMangaChapterState(
        bookUid: 'u-vol',
        chapterKey: kLocalVolumeChapterKey,
      );
      expect(row?.readAt, isNull);
      expect(row?.pageCount, 30, reason: '没传的篇幅沿用');
      expect(row?.updatedAt, 700);
      // 没有这一章的行时不凭空造一行。
      await db.updateMangaChapterExtent(
        bookUid: 'u-ic',
        chapterKey: 'p-1',
        pageCount: 5,
      );
      expect(
        await db.getMangaChapterState(bookUid: 'u-ic', chapterKey: 'p-1'),
        isNull,
      );
    });

    test('章节式漫画没有书级进度：读 null，写抛 ArgumentError', () async {
      await db.saveMangaChapterState(
        bookUid: 'u-ch',
        chapterKey: 'c1',
        lastPage: 4,
      );
      expect(await db.getBookPosition('u-ch'), isNull);
      expect(await db.getAllBookPositions(), isEmpty);
      await expectLater(
        db.putBookPosition(pos('u-ch', 1, 1)),
        throwsArgumentError,
      );
    });

    test('reader_positions 的写入口拒收漫画书', () async {
      await expectLater(
        db.upsertReaderPosition(
          const ReaderPositionsCompanion(
            bookUid: Value<String>('u-vol'),
            sectionIndex: Value<int>(1),
            normCharOffset: Value<int>(0),
            updatedAt: Value<int>(1),
          ),
        ),
        throwsArgumentError,
      );
      // 不在 epub_books 里的 uid（字幕书等）照常写。
      await db.upsertReaderPosition(
        const ReaderPositionsCompanion(
          bookUid: Value<String>('srt-1'),
          sectionIndex: Value<int>(1),
          normCharOffset: Value<int>(0),
          updatedAt: Value<int>(1),
        ),
      );
      expect(await db.getReaderPosition('srt-1'), isNotNull);
    });

    test('最近阅读时刻：位置行，与漫画章的阅读时刻 viewedAt / readAt 取大', () async {
      await db.putBookPosition(pos('u-epub', 1, 50));
      await db.putBookPosition(pos('u-vol', 1, 70));
      // 作品页「标记已读」：只算读完时刻，不是一次阅读。
      await db.saveMangaChapterStates(
        bookUid: 'u-ch',
        writes: <MangaChapterStateWrite>[
          (
            chapterKey: 'c1',
            lastPage: 0,
            pageCount: null,
            readAt: 1,
            clearRead: false,
          ),
        ],
      );
      // 从没看过、也没标记读完的章（只被对账写过状态）不算读过。
      await db.saveMangaChapterState(
        bookUid: 'u-kv',
        chapterKey: 'c1',
        lastPage: 3,
      );
      Map<String, int> at = await db.getBookLastReadAt();
      expect(at['u-epub'], 50);
      expect(at['u-vol'], 70);
      expect(at['u-ch'], 1);
      expect(at.containsKey('u-kv'), isFalse);

      // 阅读器看了一章：阅读时刻跟上。
      await db.saveMangaChapterState(
        bookUid: 'u-ch',
        chapterKey: 'c2',
        lastPage: 4,
        viewed: true,
      );
      at = await db.getBookLastReadAt();
      final int viewedAt = at['u-ch']!;
      expect(viewedAt, greaterThan(1));

      // 标为未读、Kavita 对账这类状态维护刷新 updatedAt，但不刷新最近阅读
      // （review-b3-l1-manga-recency）。
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await db.saveMangaChapterStates(
        bookUid: 'u-ch',
        writes: <MangaChapterStateWrite>[
          (
            chapterKey: 'c2',
            lastPage: 0,
            pageCount: null,
            readAt: null,
            clearRead: true,
          ),
        ],
      );
      await db.saveMangaChapterState(
        bookUid: 'u-ch',
        chapterKey: 'c2',
        lastPage: 6,
      );
      final MangaChapterStateRow? c2 = await db.getMangaChapterState(
        bookUid: 'u-ch',
        chapterKey: 'c2',
      );
      expect(c2!.updatedAt, greaterThan(viewedAt));
      expect(c2.viewedAt, viewedAt);
      expect((await db.getBookLastReadAt())['u-ch'], viewedAt);
    });

    test('对端章状态落地：阅读时刻与本机取大，对端不带时不抹掉本机的', () async {
      await db.saveMangaChapterState(
        bookUid: 'u-ch',
        chapterKey: 'c1',
        lastPage: 1,
        viewed: true,
      );
      final MangaChapterStateRow local = (await db.getMangaChapterState(
        bookUid: 'u-ch',
        chapterKey: 'c1',
      ))!;
      final int localViewed = local.viewedAt!;
      int landed = 0;
      Future<MangaChapterStateRow> land(int? viewedAt) async {
        landed++;
        await db.upsertMangaChapterStatesWhere(
          bookUid: 'u-ch',
          rows: <MangaChapterStateRow>[
            // 每次都是更新的一份（LWW 胜出），只看阅读时刻怎么落。
            local.copyWith(
              lastPage: local.lastPage + landed,
              updatedAt: local.updatedAt + landed,
              viewedAt: Value<int?>(viewedAt),
            ),
          ],
          replaces: (MangaChapterStateRow? cur, MangaChapterStateRow row) =>
              cur == null || row.updatedAt > cur.updatedAt,
        );
        return (await db.getMangaChapterState(
          bookUid: 'u-ch',
          chapterKey: 'c1',
        ))!;
      }

      expect((await land(null)).viewedAt, localViewed);
      expect((await land(localViewed - 10)).viewedAt, localViewed);
      expect((await land(localViewed + 10)).viewedAt, localViewed + 10);
    });

    test('换格式：书级进度跟着换存放处（PDF ↔ 漫画页码一一对应）', () async {
      await db.putBookPosition(pos('u-pdf', 7, 40, charOffset: -1));
      await db.updateEpubBookFormat(
        'pdf',
        format: BookFormat.manga,
        epubPath: 'manga.json',
        chapterCount: 10,
        chaptersJson: '[]',
      );
      expect(await db.getReaderPosition('u-pdf'), isNull);
      expect(
        await db.getBookPosition('u-pdf'),
        pos('u-pdf', 7, 40, charOffset: -1),
      );
      await db.updateEpubBookFormat(
        'pdf',
        format: BookFormat.pdf,
        epubPath: 'book.pdf',
        chapterCount: 10,
        chaptersJson: '[]',
      );
      expect(
        await db.getMangaChapterState(
          bookUid: 'u-pdf',
          chapterKey: kLocalVolumeChapterKey,
        ),
        isNull,
      );
      expect((await db.getReaderPosition('u-pdf'))?.sectionIndex, 7);
    });

    // `last_fraction` 的 -1 只给「重置 / 回到开头」：单章作品那一章投影成书级进度后，书架
    // 按「第 0 页 + -1」认重置（`isPageBasedResetPosition`），写口不能默认写出它。
    test('章状态写口：缺省页首 0，只有标未读 / 重置写 -1', () async {
      Future<int?> fraction(String key) async => (await db.getMangaChapterState(
        bookUid: 'u-vol',
        chapterKey: key,
      ))?.lastFraction;

      await db.saveMangaChapterState(
        bookUid: 'u-vol',
        chapterKey: kLocalVolumeChapterKey,
        lastPage: 0,
      );
      expect(await fraction(kLocalVolumeChapterKey), 0);
      expect(
        (await db.getBookPosition('u-vol'))?.charOffset,
        0,
        reason: '停在第 0 页不是重置标记',
      );

      await db.markMangaChaptersRead(
        bookUid: 'u-vol',
        chapterKeys: <String>['m'],
      );
      expect(await fraction('m'), 0);

      await db.saveMangaChapterStates(
        bookUid: 'u-vol',
        writes: <MangaChapterStateWrite>[
          (
            chapterKey: 'r',
            lastPage: 9,
            pageCount: 10,
            readAt: 5,
            clearRead: false,
          ),
          (
            chapterKey: 'u',
            lastPage: 0,
            pageCount: 10,
            readAt: null,
            clearRead: true,
          ),
        ],
      );
      expect(await fraction('r'), 0);
      expect(await fraction('u'), -1);
    });
  });
}
