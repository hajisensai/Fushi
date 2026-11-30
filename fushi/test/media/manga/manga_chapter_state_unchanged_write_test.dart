import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';

/// BUG-5623：章状态（`manga_chapter_states`）只在阅读状态真的变了才换 `updatedAt`。
///
/// 章状态跨设备按章 LWW（比 `updatedAt`）同步：一次「内容没变、戳换新」的写入会让
/// 只打开过这一章的设备盖掉别的设备在这章上更远的进度。所以库层的写入口一律
/// 「没变就不写」：重复报读完 / 标已读不改 `readAt`；真写的时候（页动过、又读到头）
/// `readAt` 照旧换成这一次。
void main() {
  const String uid = 'book-uid';
  const String chapter = '/chapter/5';
  const int oldStamp = 1000;

  late FushiDatabase db;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  /// 种一行「别的设备同步来的」章状态（旧戳，原样落地）。
  Future<void> seed({
    String chapterKey = chapter,
    int lastPage = 4,
    int lastFraction = -1,
    int? pageCount = 20,
    int? readAt,
  }) async {
    await db.upsertMangaChapterStatesWhere(
      bookUid: uid,
      rows: <MangaChapterStateRow>[
        MangaChapterStateRow(
          bookUid: uid,
          chapterKey: chapterKey,
          lastPage: lastPage,
          lastFraction: lastFraction,
          pageCount: pageCount,
          readAt: readAt,
          updatedAt: oldStamp,
        ),
      ],
      replaces: (_, _) => true,
    );
  }

  Future<MangaChapterStateRow> stateOf([String chapterKey = chapter]) async =>
      (await db.getMangaChapterState(bookUid: uid, chapterKey: chapterKey))!;

  group('saveMangaChapterState', () {
    test('同页同偏移再存一次：整行不动，updatedAt 不换', () async {
      await seed();
      await db.saveMangaChapterState(
        bookUid: uid,
        chapterKey: chapter,
        lastPage: 4,
        pageCount: 20,
      );
      final MangaChapterStateRow row = await stateOf();
      expect(row.lastPage, 4);
      expect(row.updatedAt, oldStamp);
    });

    test('页数不传（沿用既有）也算没变', () async {
      await seed();
      await db.saveMangaChapterState(
        bookUid: uid,
        chapterKey: chapter,
        lastPage: 4,
      );
      expect((await stateOf()).updatedAt, oldStamp);
    });

    test('翻了页：照常写、换新戳', () async {
      await seed();
      await db.saveMangaChapterState(
        bookUid: uid,
        chapterKey: chapter,
        lastPage: 5,
        pageCount: 20,
      );
      final MangaChapterStateRow row = await stateOf();
      expect(row.lastPage, 5);
      expect(row.updatedAt, greaterThan(oldStamp));
    });

    test('条漫页内偏移变了：照常写、换新戳', () async {
      await seed(lastFraction: 300);
      await db.saveMangaChapterState(
        bookUid: uid,
        chapterKey: chapter,
        lastPage: 4,
        lastFraction: 450,
      );
      final MangaChapterStateRow row = await stateOf();
      expect(row.lastFraction, 450);
      expect(row.updatedAt, greaterThan(oldStamp));
    });

    test('未读章读到末页标已读：写 readAt、换新戳', () async {
      await seed(lastPage: 19);
      await db.saveMangaChapterState(
        bookUid: uid,
        chapterKey: chapter,
        lastPage: 19,
        readAt: 5000,
      );
      final MangaChapterStateRow row = await stateOf();
      expect(row.readAt, 5000);
      expect(row.updatedAt, greaterThan(oldStamp));
    });

    test('已读章停在末页再报一次读完：没变，readAt 与戳都不换', () async {
      await seed(lastPage: 19, readAt: 900);
      await db.saveMangaChapterState(
        bookUid: uid,
        chapterKey: chapter,
        lastPage: 19,
        readAt: 5000,
      );
      final MangaChapterStateRow row = await stateOf();
      expect(row.readAt, 900);
      expect(row.updatedAt, oldStamp);
    });

    test('已读章重读翻了页（没再读完）：写新页、换新戳，已读标记与时刻留着', () async {
      await seed(lastPage: 19, readAt: 900);
      await db.saveMangaChapterState(
        bookUid: uid,
        chapterKey: chapter,
        lastPage: 2,
      );
      final MangaChapterStateRow row = await stateOf();
      expect(row.lastPage, 2);
      expect(row.readAt, 900);
      expect(row.updatedAt, greaterThan(oldStamp));
    });

    test('已读章翻过页后又读到头：真写，readAt 换成这次读完', () async {
      await seed(lastPage: 2, readAt: 900);
      await db.saveMangaChapterState(
        bookUid: uid,
        chapterKey: chapter,
        lastPage: 19,
        readAt: 5000,
      );
      final MangaChapterStateRow row = await stateOf();
      expect(row.lastPage, 19);
      expect(row.readAt, 5000);
      expect(row.updatedAt, greaterThan(oldStamp));
    });

    test('只补上了页数：页数落库，进度时钟不动（页数是章的事实，不是阅读动作）', () async {
      await seed(pageCount: null);
      await db.saveMangaChapterState(
        bookUid: uid,
        chapterKey: chapter,
        lastPage: 4,
        pageCount: 20,
      );
      final MangaChapterStateRow row = await stateOf();
      expect(row.pageCount, 20);
      expect(row.updatedAt, oldStamp);
    });

    test('没有行：建行、打戳', () async {
      await db.saveMangaChapterState(
        bookUid: uid,
        chapterKey: chapter,
        lastPage: 0,
        pageCount: 20,
      );
      final MangaChapterStateRow row = await stateOf();
      expect(row.lastPage, 0);
      expect(row.pageCount, 20);
      expect(row.updatedAt, greaterThan(oldStamp));
    });
  });

  group('saveMangaChapterStates（批量）', () {
    test('没变的章不动，变了的章换同一个新戳', () async {
      await seed(chapterKey: '/c/1', lastPage: 19, readAt: 900);
      await seed(chapterKey: '/c/2', lastPage: 3);
      await seed(chapterKey: '/c/4', lastPage: 3, readAt: 900);
      await db.saveMangaChapterStates(
        bookUid: uid,
        writes: <MangaChapterStateWrite>[
          (
            chapterKey: '/c/1',
            lastPage: 19,
            pageCount: 20,
            readAt: 5000,
            clearRead: false,
          ),
          (
            chapterKey: '/c/2',
            lastPage: 19,
            pageCount: 20,
            readAt: 5000,
            clearRead: false,
          ),
          (
            chapterKey: '/c/3',
            lastPage: 19,
            pageCount: 20,
            readAt: 5000,
            clearRead: false,
          ),
          (
            chapterKey: '/c/4',
            lastPage: 19,
            pageCount: 20,
            readAt: 5000,
            clearRead: false,
          ),
        ],
      );
      final MangaChapterStateRow one = await stateOf('/c/1');
      final MangaChapterStateRow two = await stateOf('/c/2');
      final MangaChapterStateRow three = await stateOf('/c/3');
      expect(one.readAt, 900);
      expect(one.updatedAt, oldStamp);
      expect(two.readAt, 5000);
      expect(two.updatedAt, greaterThan(oldStamp));
      expect(three.updatedAt, two.updatedAt, reason: '同一批写入同一个戳');
      final MangaChapterStateRow four = await stateOf('/c/4');
      expect(four.readAt, 5000, reason: '页动过又读到头：真写，读完时刻换成这次');
      expect(four.updatedAt, two.updatedAt);
    });

    test('撤已读：已读的章写、本来就未读的章不动', () async {
      await seed(chapterKey: '/c/1', lastPage: 0, readAt: 900);
      await seed(chapterKey: '/c/2', lastPage: 0);
      await db.saveMangaChapterStates(
        bookUid: uid,
        writes: <MangaChapterStateWrite>[
          for (final String key in <String>['/c/1', '/c/2'])
            (
              chapterKey: key,
              lastPage: 0,
              pageCount: 20,
              readAt: null,
              clearRead: true,
            ),
        ],
      );
      final MangaChapterStateRow one = await stateOf('/c/1');
      final MangaChapterStateRow two = await stateOf('/c/2');
      expect(one.readAt, isNull);
      expect(one.updatedAt, greaterThan(oldStamp));
      expect(two.updatedAt, oldStamp);
    });
  });

  group('markMangaChaptersRead / clearMangaChaptersRead', () {
    test('标已读：已读过的章不动，未读的章写', () async {
      await seed(chapterKey: '/c/1', readAt: 900);
      await seed(chapterKey: '/c/2');
      await db.markMangaChaptersRead(
        bookUid: uid,
        chapterKeys: <String>['/c/1', '/c/2', '/c/3'],
      );
      final MangaChapterStateRow one = await stateOf('/c/1');
      final MangaChapterStateRow two = await stateOf('/c/2');
      final MangaChapterStateRow three = await stateOf('/c/3');
      expect(one.readAt, 900);
      expect(one.updatedAt, oldStamp);
      expect(two.readAt, isNotNull);
      expect(two.updatedAt, greaterThan(oldStamp));
      expect(three.readAt, isNotNull);
    });

    test('标未读：本来就未读的章不动，已读的章写', () async {
      await seed(chapterKey: '/c/1', readAt: 900);
      await seed(chapterKey: '/c/2');
      await db.clearMangaChaptersRead(
        bookUid: uid,
        chapterKeys: <String>['/c/1', '/c/2'],
      );
      final MangaChapterStateRow one = await stateOf('/c/1');
      final MangaChapterStateRow two = await stateOf('/c/2');
      expect(one.readAt, isNull);
      expect(one.updatedAt, greaterThan(oldStamp));
      expect(two.updatedAt, oldStamp);
    });
  });
}
