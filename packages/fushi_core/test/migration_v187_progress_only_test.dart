// v187 段 9（外部 PR #4665）：互联 host 的 progress-only 记录两表 `progress_only_books` /
// `progress_only_positions`；段 10（外部 PR #4666）：在线源漫画章状态记录两表
// `progress_only_manga_series` / `progress_only_manga_chapters`（设计稿
// docs/specs/2026-11-28-progress-only-books-design.md）。
// 纯建表：186 形状（新装库删掉两表、user_version 置 186）升上来建表、存量数据原样；表已在时
// 重跑幂等；新库 onCreate 自带。
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

const List<String> _tables = <String>[
  'progress_only_books',
  'progress_only_positions',
  'progress_only_manga_series',
  'progress_only_manga_chapters',
];

ProgressOnlyMangaChapterRow _chapter(
  String key, {
  required int at,
  int page = 0,
  int? readAt,
  int? viewedAt,
}) => ProgressOnlyMangaChapterRow(
  bookKey: 'ignored',
  chapterKey: key,
  lastPage: page,
  lastFraction: 0,
  readAt: readAt,
  updatedAt: at,
  viewedAt: viewedAt,
);

bool _newer(
  ProgressOnlyMangaChapterRow? existing,
  ProgressOnlyMangaChapterRow incoming,
) => existing == null || incoming.updatedAt > existing.updatedAt;

Future<Set<String>> _tableNames(FushiDatabase db) async => <String>{
  for (final QueryRow r
      in await db
          .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
          .get())
    r.read<String>('name'),
};

Future<int> _userVersion(FushiDatabase db) async =>
    (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
      'user_version',
    );

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v187_po_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  FushiDatabase open() =>
      FushiDatabase(tmp.path, hostContext: DatabaseHostContext.forTests());

  test('新库 onCreate 自带两表', () async {
    final FushiDatabase db = open();
    addTearDown(db.close);
    expect(await _tableNames(db), containsAll(_tables));
  });

  test('v186 → v187 建表，存量记录之外的数据原样；之后记录可读写', () async {
    final FushiDatabase seed = open();
    await seed.setPref('kept', 'v');
    for (final String t in _tables) {
      await seed.customStatement('DROP TABLE $t');
    }
    await seed.customStatement('PRAGMA user_version = 186');
    await seed.close();

    final FushiDatabase db = open();
    addTearDown(db.close);
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    expect(await _tableNames(db), containsAll(_tables));
    expect(await db.getPref('kept'), 'v');
    expect(await db.countProgressOnlyRecords(), 0);
    await db.upsertProgressOnlyPosition(
      kind: ProgressOnlyPositionKind.video,
      itemKey: 'video/x',
      positionMs: 3,
      updatedAtMs: 4,
      createdAtMs: 4,
    );
    expect(await db.countProgressOnlyRecords(), 1);
  });

  test('表已在时重跑 v187 不报错、不动记录', () async {
    final FushiDatabase seed = open();
    await seed.upsertProgressOnlyBook(
      ProgressOnlyBooksCompanion.insert(
        bookKey: 'vol 1',
        sectionIndex: 1,
        normCharOffset: 2,
        updatedAt: 3,
        createdAt: 3,
      ),
    );
    await seed.customStatement('PRAGMA user_version = 186');
    await seed.close();

    final FushiDatabase db = open();
    addTearDown(db.close);
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    expect((await db.getProgressOnlyBook('vol 1'))!.sectionIndex, 1);
  });

  group('在线漫画章状态记录（段 10）', () {
    test('作品行与写下的章同事务建；按章判定；阅读时刻取大；标题只在非空时更新', () async {
      final FushiDatabase db = open();
      addTearDown(db.close);
      expect(
        await db.upsertProgressOnlyMangaChaptersWhere(
          bookKey: 'mihon-k',
          title: 'Series',
          createdAtMs: 10,
          rows: <ProgressOnlyMangaChapterRow>[
            _chapter('c1', at: 100, page: 3, viewedAt: 90),
            _chapter('c2', at: 100, readAt: 100),
          ],
          replaces: _newer,
        ),
        <String>['c1', 'c2'],
      );
      expect((await db.getProgressOnlyMangaSeries('mihon-k'))!.title, 'Series');
      expect(await db.countProgressOnlyRecords(), 1);

      // c1 旧戳被挡，c2 新戳写下；c2 的阅读时刻比已有的（null）大就取它。
      expect(
        await db.upsertProgressOnlyMangaChaptersWhere(
          bookKey: 'mihon-k',
          title: '',
          createdAtMs: 99,
          rows: <ProgressOnlyMangaChapterRow>[
            _chapter('c1', at: 50, page: 9),
            _chapter('c2', at: 200, page: 1, viewedAt: 150),
          ],
          replaces: _newer,
        ),
        <String>['c2'],
      );
      final Map<String, ProgressOnlyMangaChapterRow> rows = await db
          .getProgressOnlyMangaChapters('mihon-k');
      expect(rows['c1']!.lastPage, 3);
      expect(rows['c1']!.bookKey, 'mihon-k');
      expect(rows['c2']!.lastPage, 1);
      expect(rows['c2']!.viewedAt, 150);
      final ProgressOnlyMangaSeriesRow series = (await db
          .getProgressOnlyMangaSeries('mihon-k'))!;
      expect(series.title, 'Series', reason: '空标题不覆盖');
      expect(series.createdAt, 10, reason: '建立时刻只在新建时落');

      final List<ProgressOnlyMangaSeriesSummary> summaries = await db
          .getProgressOnlyMangaSeriesSummaries();
      expect(summaries, hasLength(1));
      expect(summaries.single.chapterCount, 2);
      expect(summaries.single.readChapterCount, 0);
      expect(summaries.single.updatedAt, 200);

      expect(await db.deleteProgressOnlyMangaSeries('mihon-k'), 1);
      expect(await db.getProgressOnlyMangaChapters('mihon-k'), isEmpty);
      expect(await db.countProgressOnlyRecords(), 0);
    });

    test('一章都没写下时不建作品行', () async {
      final FushiDatabase db = open();
      addTearDown(db.close);
      expect(
        await db.upsertProgressOnlyMangaChaptersWhere(
          bookKey: 'web-k',
          title: 'T',
          createdAtMs: 1,
          rows: const <ProgressOnlyMangaChapterRow>[],
          replaces: _newer,
        ),
        isEmpty,
      );
      expect(await db.getProgressOnlyMangaSeries('web-k'), isNull);
    });

    test('收养候选：键对上书库里的书（作品表与章表的并集）', () async {
      final FushiDatabase db = open();
      addTearDown(db.close);
      await db.upsertProgressOnlyMangaChaptersWhere(
        bookKey: 'mihon-a',
        title: 'A',
        createdAtMs: 1,
        rows: <ProgressOnlyMangaChapterRow>[_chapter('c', at: 5)],
        replaces: _newer,
      );
      await db.upsertProgressOnlyMangaChaptersWhere(
        bookKey: 'mihon-b',
        title: 'B',
        createdAtMs: 1,
        rows: <ProgressOnlyMangaChapterRow>[_chapter('c', at: 5)],
        replaces: _newer,
      );
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'mihon-a',
          uid: const Value<String>('u-a'),
          title: 'A',
          epubPath: 'manga.json',
          extractDir: StoredPath.external('/m/a'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
        ),
      );
      const String uid = 'u-a';
      expect(
        (await db.progressOnlyAdoptionCandidates()).mangaUidByKey,
        <String, String>{'mihon-a': uid},
      );
    });
  });
}
