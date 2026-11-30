import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:test/test.dart';

/// v184：在线漫画章状态的 progress-only 记录两表 `progress_only_manga_series` /
/// `progress_only_manga_chapters`（设计稿 docs/specs/2026-11-28-progress-only-books-design.md
/// §7.4 / §7.5）：迁移建表、读写与计数、入库单点与批量收养。
void main() {
  late Directory tmp;
  late String path;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('fushi_v184_');
    path = p.join(tmp.path, 'fushi.db');
    final FushiDatabase db = FushiDatabase.atFile(path, isMainProcess: false);
    await db.getAllTags(); // 触发建库
    await db.close();
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  Set<String> tables(sqlite.Database raw) => <String>{
    for (final sqlite.Row r in raw.select(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    ))
      r['name'] as String,
  };

  ProgressOnlyMangaChapterRow chapter(
    String key, {
    int page = 0,
    int? readAt,
    required int at,
  }) => ProgressOnlyMangaChapterRow(
    bookKey: '',
    chapterKey: key,
    lastPage: page,
    lastFraction: -1,
    pageCount: null,
    readAt: readAt,
    updatedAt: at,
  );

  bool newer(
    ProgressOnlyMangaChapterRow? existing,
    ProgressOnlyMangaChapterRow incoming,
  ) => existing == null || incoming.updatedAt > existing.updatedAt;

  Future<String> insertMangaRow(FushiDatabase db, String bookKey) async {
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: bookKey,
        title: 'Series',
        epubPath: 'manga.json',
        extractDir: '/tmp/$bookKey',
        chapterCount: 2,
        chaptersJson: '[]',
        importedAt: 1,
        format: const Value<String>('manga'),
      ),
    );
    return (await db.getEpubBook(bookKey))!.uid;
  }

  test('新库 onCreate 自带两表', () {
    final sqlite.Database raw = sqlite.sqlite3.open(path);
    addTearDown(raw.dispose);
    expect(
      tables(raw),
      containsAll(<String>[
        'progress_only_manga_series',
        'progress_only_manga_chapters',
      ]),
    );
  });

  test('v183 → v184 建表；重跑幂等、不动数据', () async {
    sqlite.Database raw = sqlite.sqlite3.open(path);
    raw.execute('DROP TABLE progress_only_manga_series');
    raw.execute('DROP TABLE progress_only_manga_chapters');
    raw.execute('PRAGMA user_version = 183');
    raw.dispose();

    FushiDatabase db = FushiDatabase.atFile(path, isMainProcess: false);
    expect(db.schemaVersion, kFushiDbSchemaVersion);
    await db.upsertProgressOnlyMangaChaptersWhere(
      bookKey: 'mihon-a',
      title: 'A',
      createdAtMs: 5,
      rows: <ProgressOnlyMangaChapterRow>[chapter('c1', page: 3, at: 5)],
      replaces: newer,
    );
    await db.close();

    raw = sqlite.sqlite3.open(path);
    raw.execute('PRAGMA user_version = 183');
    raw.dispose();
    db = FushiDatabase.atFile(path, isMainProcess: false);
    addTearDown(db.close);
    expect(
      (await db.getProgressOnlyMangaChapters('mihon-a'))['c1']!.lastPage,
      3,
    );
    final sqlite.Database probe = sqlite.sqlite3.open(path);
    addTearDown(probe.dispose);
    expect(
      probe.select('PRAGMA user_version').first.values.first,
      kFushiDbSchemaVersion,
    );
  });

  group('读写与计数', () {
    late FushiDatabase db;
    setUp(() {
      db = FushiDatabase.atFile(path, isMainProcess: false);
    });
    tearDown(() => db.close());

    test('首次写下章时同事务建作品行；一部作品只算一条记录', () async {
      final List<String> written = await db
          .upsertProgressOnlyMangaChaptersWhere(
            bookKey: 'mihon-a',
            title: 'A',
            createdAtMs: 10,
            rows: <ProgressOnlyMangaChapterRow>[
              chapter('c1', page: 2, at: 10),
              chapter('c2', readAt: 11, at: 11),
              chapter('', at: 12),
            ],
            replaces: newer,
          );
      expect(written, <String>['c1', 'c2']);
      final ProgressOnlyMangaSeriesRow series = (await db
          .getProgressOnlyMangaSeries('mihon-a'))!;
      expect(series.title, 'A');
      expect(series.createdAt, 10);
      expect(await db.countProgressOnlyRecords(), 1);

      final List<ProgressOnlyMangaSeriesSummary> summaries = await db
          .getProgressOnlyMangaSeriesSummaries();
      expect(summaries.single.chapterCount, 2);
      expect(summaries.single.readChapterCount, 1);
      expect(summaries.single.updatedAt, 11);
      expect(summaries.single.createdAt, 10);
    });

    test('一章都没写下时不建作品行', () async {
      await db.upsertProgressOnlyMangaChaptersWhere(
        bookKey: 'mihon-a',
        title: 'A',
        createdAtMs: 10,
        rows: <ProgressOnlyMangaChapterRow>[chapter('c1', at: 10)],
        replaces: (_, _) => false,
      );
      expect(await db.getProgressOnlyMangaSeries('mihon-a'), isNull);
      expect(await db.countProgressOnlyRecords(), 0);
    });

    test('按章判定：较旧的不盖；作品名非空且变了才更新，建立时刻不变', () async {
      await db.upsertProgressOnlyMangaChaptersWhere(
        bookKey: 'mihon-a',
        title: 'A',
        createdAtMs: 10,
        rows: <ProgressOnlyMangaChapterRow>[chapter('c1', page: 5, at: 20)],
        replaces: newer,
      );
      await db.upsertProgressOnlyMangaChaptersWhere(
        bookKey: 'mihon-a',
        title: '',
        createdAtMs: 99,
        rows: <ProgressOnlyMangaChapterRow>[chapter('c1', page: 1, at: 15)],
        replaces: newer,
      );
      expect(
        (await db.getProgressOnlyMangaChapters('mihon-a'))['c1']!.lastPage,
        5,
      );
      expect((await db.getProgressOnlyMangaSeries('mihon-a'))!.title, 'A');
      await db.upsertProgressOnlyMangaChaptersWhere(
        bookKey: 'mihon-a',
        title: 'A (renamed)',
        createdAtMs: 99,
        rows: const <ProgressOnlyMangaChapterRow>[],
        replaces: newer,
      );
      final ProgressOnlyMangaSeriesRow series = (await db
          .getProgressOnlyMangaSeries('mihon-a'))!;
      expect(series.title, 'A (renamed)');
      expect(series.createdAt, 10);
    });

    test('删除作品记录连同全部章行', () async {
      await db.upsertProgressOnlyMangaChaptersWhere(
        bookKey: 'mihon-a',
        title: 'A',
        createdAtMs: 10,
        rows: <ProgressOnlyMangaChapterRow>[
          chapter('c1', at: 10),
          chapter('c2', at: 10),
        ],
        replaces: newer,
      );
      expect(await db.deleteProgressOnlyMangaSeries('mihon-a'), 1);
      expect(await db.getProgressOnlyMangaChapters('mihon-a'), isEmpty);
      expect(await db.deleteProgressOnlyMangaSeries('mihon-a'), 0);
    });

    test('上限计数把三类记录加在一起', () async {
      await db.upsertProgressOnlyBook(
        ProgressOnlyBooksCompanion.insert(
          bookKey: 'vol 1',
          sectionIndex: 0,
          normCharOffset: 0,
          updatedAt: 1,
          createdAt: 1,
        ),
      );
      await db.upsertProgressOnlyPosition(
        kind: ProgressOnlyPositionKind.video,
        itemKey: 'video/x',
        positionMs: 1,
        updatedAtMs: 1,
        createdAtMs: 1,
      );
      for (final String key in <String>['mihon-a', 'web-b']) {
        await db.upsertProgressOnlyMangaChaptersWhere(
          bookKey: key,
          title: key,
          createdAtMs: 1,
          rows: <ProgressOnlyMangaChapterRow>[
            chapter('c1', at: 1),
            chapter('c2', at: 1),
          ],
          replaces: newer,
        );
      }
      expect(await db.countProgressOnlyRecords(), 4);
    });
  });

  group('收养', () {
    late FushiDatabase db;
    setUp(() {
      db = FushiDatabase.atFile(path, isMainProcess: false);
    });
    tearDown(() => db.close());

    test('insertEpubBook 同事务把章行搬进 manga_chapter_states，记录消失', () async {
      await db.upsertProgressOnlyMangaChaptersWhere(
        bookKey: 'mihon-a',
        title: 'A',
        createdAtMs: 10,
        rows: <ProgressOnlyMangaChapterRow>[
          chapter('c1', page: 7, readAt: 30, at: 30),
          chapter('c2', page: 2, at: 31),
        ],
        replaces: newer,
      );
      final String uid = await insertMangaRow(db, 'mihon-a');
      final Map<String, MangaChapterStateRow> states = await db
          .getMangaChapterStates(uid);
      expect(states['c1']!.lastPage, 7);
      expect(states['c1']!.readAt, 30);
      expect(states['c1']!.updatedAt, 30);
      expect(states['c2']!.lastPage, 2);
      expect(await db.getProgressOnlyMangaSeries('mihon-a'), isNull);
      expect(await db.getProgressOnlyMangaChapters('mihon-a'), isEmpty);
      expect(await db.countProgressOnlyRecords(), 0);
    });

    test('批量收养按章取较新的一份，同戳保留已有行', () async {
      final String uid = await insertMangaRow(db, 'mihon-a');
      await db.upsertMangaChapterStatesWhere(
        bookUid: uid,
        rows: <MangaChapterStateRow>[
          MangaChapterStateRow(
            bookUid: uid,
            chapterKey: 'older-local',
            lastPage: 1,
            lastFraction: -1,
            readAt: null,
            updatedAt: 10,
          ),
          MangaChapterStateRow(
            bookUid: uid,
            chapterKey: 'newer-local',
            lastPage: 9,
            lastFraction: -1,
            readAt: null,
            updatedAt: 50,
          ),
          MangaChapterStateRow(
            bookUid: uid,
            chapterKey: 'tie',
            lastPage: 4,
            lastFraction: -1,
            readAt: null,
            updatedAt: 40,
          ),
        ],
        replaces: (_, _) => true,
      );
      // 绕过入库单点（整行 SQL，同备份合并）种下同键记录，再走批量收养。
      final sqlite.Database raw = sqlite.sqlite3.open(path);
      raw.execute(
        'INSERT INTO progress_only_manga_series (book_key, title, created_at) '
        "VALUES ('mihon-a', 'A', 1)",
      );
      for (final (String key, int page, int at) in <(String, int, int)>[
        ('older-local', 5, 20),
        ('newer-local', 3, 30),
        ('tie', 8, 40),
        ('only-record', 6, 25),
      ]) {
        raw.execute(
          'INSERT INTO progress_only_manga_chapters (book_key, chapter_key, '
          "last_page, updated_at) VALUES ('mihon-a', '$key', $page, $at)",
        );
      }
      // 没有对应书的记录不动。
      raw.execute(
        'INSERT INTO progress_only_manga_series (book_key, title, created_at) '
        "VALUES ('web-b', 'B', 1)",
      );
      raw.execute(
        'INSERT INTO progress_only_manga_chapters (book_key, chapter_key, '
        "last_page, updated_at) VALUES ('web-b', 'x', 1, 1)",
      );
      raw.dispose();

      await db.adoptAllProgressOnlyRecords();
      final Map<String, MangaChapterStateRow> states = await db
          .getMangaChapterStates(uid);
      expect(states['older-local']!.lastPage, 5);
      expect(states['older-local']!.updatedAt, 20);
      expect(states['newer-local']!.lastPage, 9);
      expect(states['tie']!.lastPage, 4);
      expect(states['only-record']!.lastPage, 6);
      expect(await db.getProgressOnlyMangaSeries('mihon-a'), isNull);
      expect(await db.getProgressOnlyMangaChapters('mihon-a'), isEmpty);
      expect(await db.getProgressOnlyMangaSeries('web-b'), isNotNull);
      expect(await db.countProgressOnlyRecords(), 1);
    });
  });
}
