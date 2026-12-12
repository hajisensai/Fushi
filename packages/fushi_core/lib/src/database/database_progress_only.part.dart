// 互联 host 的 progress-only 记录（v187 段 9 书 / 播放位置，段 10 在线源漫画章状态；设计稿
// `docs/specs/2026-11-28-progress-only-books-design.md`）：记录表的读写与计数。
part of 'database.dart';

/// 管理页一行在线漫画章状态记录的汇总（[FushiDatabase.getProgressOnlyMangaSeriesSummaries]）：
/// 作品行加上它的章行计数。[updatedAt] = 最新一章的改动时刻（没有章行时 = [createdAt]）。
typedef ProgressOnlyMangaSeriesSummary = ({
  String bookKey,
  String title,
  int createdAt,
  int updatedAt,
  int chapterCount,
  int readChapterCount,
});

/// [ProgressOnlyPositions] 一行的条目种类。值进库（`kind` 列）与 wire，冻结。
enum ProgressOnlyPositionKind {
  audiobook('audiobook'),
  video('video');

  const ProgressOnlyPositionKind(this.wireValue);

  final String wireValue;

  /// [wireValue] 的逆；不认识的值返回 null（不猜）。
  static ProgressOnlyPositionKind? fromWire(String? value) {
    for (final ProgressOnlyPositionKind kind
        in ProgressOnlyPositionKind.values) {
      if (kind.wireValue == value) return kind;
    }
    return null;
  }
}

/// progress-only 记录表的数据访问（只有记录表本身）。
///
/// 记录的建立 / 更新 / 收养（并进真条目的进度）都在互联 host 那一层
/// （fushi_engine `LocalProgressOnlyHost`）：收养要经各种进度的唯一写者落地（书级进度仓
/// `ReaderProgressStore`、[AudiobookStateStore]、[VideoProgressStore]、章状态仓
/// `MangaProgressStore`），那几个写者的裁决与落地广播不在本包里复制一份。
mixin _FushiDbProgressOnly on _$FushiDatabase {
  // ── 书 ──────────────────────────────────────────────────────────

  Future<ProgressOnlyBookRow?> getProgressOnlyBook(String bookKey) => (select(
    progressOnlyBooks,
  )..where((t) => t.bookKey.equals(bookKey))).getSingleOrNull();

  Future<List<ProgressOnlyBookRow>> getAllProgressOnlyBooks() =>
      select(progressOnlyBooks).get();

  Future<void> upsertProgressOnlyBook(ProgressOnlyBooksCompanion row) =>
      into(progressOnlyBooks).insertOnConflictUpdate(row);

  Future<int> deleteProgressOnlyBook(String bookKey) =>
      (delete(progressOnlyBooks)..where((t) => t.bookKey.equals(bookKey))).go();

  // ── 播放位置（有声书 / 视频）────────────────────────────────────

  Future<ProgressOnlyPositionRow?> getProgressOnlyPosition(
    ProgressOnlyPositionKind kind,
    String itemKey,
  ) =>
      (select(progressOnlyPositions)..where(
            (t) => t.kind.equals(kind.wireValue) & t.itemKey.equals(itemKey),
          ))
          .getSingleOrNull();

  Future<List<ProgressOnlyPositionRow>> getProgressOnlyPositions(
    ProgressOnlyPositionKind kind,
  ) => (select(
    progressOnlyPositions,
  )..where((t) => t.kind.equals(kind.wireValue))).get();

  Future<List<ProgressOnlyPositionRow>> getAllProgressOnlyPositions() =>
      select(progressOnlyPositions).get();

  /// 写一条播放位置记录；已有则改位置与时间戳，[createdAtMs] 只在新建时落。
  Future<void> upsertProgressOnlyPosition({
    required ProgressOnlyPositionKind kind,
    required String itemKey,
    required int positionMs,
    required int updatedAtMs,
    required int createdAtMs,
  }) => into(progressOnlyPositions).insert(
    ProgressOnlyPositionsCompanion.insert(
      kind: kind.wireValue,
      itemKey: itemKey,
      positionMs: positionMs,
      updatedAt: updatedAtMs,
      createdAt: createdAtMs,
    ),
    onConflict: DoUpdate(
      (_) => ProgressOnlyPositionsCompanion(
        positionMs: Value<int>(positionMs),
        updatedAt: Value<int>(updatedAtMs),
      ),
      target: <Column>[
        progressOnlyPositions.kind,
        progressOnlyPositions.itemKey,
      ],
    ),
  );

  Future<int> deleteProgressOnlyPosition(
    ProgressOnlyPositionKind kind,
    String itemKey,
  ) =>
      (delete(progressOnlyPositions)..where(
            (t) => t.kind.equals(kind.wireValue) & t.itemKey.equals(itemKey),
          ))
          .go();

  // ── 在线源章节式漫画的章状态（段 10）─────────────────────────────

  Future<ProgressOnlyMangaSeriesRow?> getProgressOnlyMangaSeries(
    String bookKey,
  ) => (select(
    progressOnlyMangaSeries,
  )..where((t) => t.bookKey.equals(bookKey))).getSingleOrNull();

  /// 作品 [bookKey] 记着的全部章状态，按 `chapterKey` 索引（没有记录 = 空表）。
  Future<Map<String, ProgressOnlyMangaChapterRow>> getProgressOnlyMangaChapters(
    String bookKey,
  ) async {
    if (bookKey.isEmpty) return const <String, ProgressOnlyMangaChapterRow>{};
    final List<ProgressOnlyMangaChapterRow> rows = await (select(
      progressOnlyMangaChapters,
    )..where((t) => t.bookKey.equals(bookKey))).get();
    return <String, ProgressOnlyMangaChapterRow>{
      for (final ProgressOnlyMangaChapterRow row in rows) row.chapterKey: row,
    };
  }

  /// 把 [rows] 按章合并进作品 [bookKey] 的记录（一个事务内读-比较-写）：[replaces] 判为该盖的
  /// 才整行写下（判定由调用方给：引擎用的是与 `manga_chapter_states` 同一个按章寄存器次序），
  /// 阅读时刻 `viewedAt` 与已有的取大（同 [upsertMangaChapterStatesWhere]）。返回写下的章 key。
  ///
  /// 作品行与章行同生：作品行不在、又真写下了章，就在同一事务里建作品行（[createdAtMs]）。
  /// [title] 非空且与作品行里的不同就更新（只给管理页显示）。[rows] 的 `bookKey` 一律以参数为准。
  Future<List<String>> upsertProgressOnlyMangaChaptersWhere({
    required String bookKey,
    required String title,
    required int createdAtMs,
    required List<ProgressOnlyMangaChapterRow> rows,
    required bool Function(
      ProgressOnlyMangaChapterRow? existing,
      ProgressOnlyMangaChapterRow incoming,
    )
    replaces,
  }) async {
    if (bookKey.isEmpty) return const <String>[];
    return transaction(() async {
      final Map<String, ProgressOnlyMangaChapterRow> existing =
          await getProgressOnlyMangaChapters(bookKey);
      final List<String> written = <String>[];
      for (final ProgressOnlyMangaChapterRow row in rows) {
        if (row.chapterKey.isEmpty) continue;
        final ProgressOnlyMangaChapterRow? current = existing[row.chapterKey];
        if (!replaces(current, row)) continue;
        final int? viewedAt = switch ((current?.viewedAt, row.viewedAt)) {
          (final int a, final int b) => a > b ? a : b,
          (final int? a, final int? b) => a ?? b,
        };
        await into(progressOnlyMangaChapters).insertOnConflictUpdate(
          row
              .copyWith(bookKey: bookKey, viewedAt: Value<int?>(viewedAt))
              .toCompanion(false),
        );
        written.add(row.chapterKey);
      }
      final ProgressOnlyMangaSeriesRow? series =
          await getProgressOnlyMangaSeries(bookKey);
      if (series == null) {
        if (written.isNotEmpty) {
          await into(progressOnlyMangaSeries).insert(
            ProgressOnlyMangaSeriesCompanion.insert(
              bookKey: bookKey,
              title: Value<String>(title),
              createdAt: createdAtMs,
            ),
          );
        }
      } else if (title.isNotEmpty && title != series.title) {
        await (update(
          progressOnlyMangaSeries,
        )..where((t) => t.bookKey.equals(bookKey))).write(
          ProgressOnlyMangaSeriesCompanion(title: Value<String>(title)),
        );
      }
      return written;
    });
  }

  /// 删掉作品 [bookKey] 的记录（作品行与全部章行，一个事务）；返回删掉的作品行数（章行没有
  /// 作品行时也一并删掉，但不计数）。
  Future<int> deleteProgressOnlyMangaSeries(String bookKey) =>
      transaction(() async {
        await (delete(
          progressOnlyMangaChapters,
        )..where((t) => t.bookKey.equals(bookKey))).go();
        return (delete(
          progressOnlyMangaSeries,
        )..where((t) => t.bookKey.equals(bookKey))).go();
      });

  /// 全部在线漫画章状态记录的管理页汇总（一条查询）。
  Future<List<ProgressOnlyMangaSeriesSummary>>
  getProgressOnlyMangaSeriesSummaries() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT s.book_key AS book_key, s.title AS title, '
      's.created_at AS created_at, COUNT(c.chapter_key) AS chapters, '
      'COALESCE(SUM(CASE WHEN c.read_at IS NULL THEN 0 ELSE 1 END), 0) '
      'AS read_chapters, '
      'COALESCE(MAX(c.updated_at), s.created_at) AS updated_at '
      'FROM progress_only_manga_series s '
      'LEFT JOIN progress_only_manga_chapters c ON c.book_key = s.book_key '
      'GROUP BY s.book_key',
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        progressOnlyMangaSeries,
        progressOnlyMangaChapters,
      },
    ).get();
    return <ProgressOnlyMangaSeriesSummary>[
      for (final QueryRow r in rows)
        (
          bookKey: r.read<String>('book_key'),
          title: r.read<String>('title'),
          createdAt: r.read<int>('created_at'),
          updatedAt: r.read<int>('updated_at'),
          chapterCount: r.read<int>('chapters'),
          readChapterCount: r.read<int>('read_chapters'),
        ),
    ];
  }

  /// 全部记录的条数（host 的记录上限按它判）：书一本、播放位置一条、在线漫画一部作品各算一条
  /// （章行不单独计数，一部作品的章数不设上限）。
  Future<int> countProgressOnlyRecords() async {
    final QueryRow row = await customSelect(
      'SELECT (SELECT COUNT(*) FROM progress_only_books) + '
      '(SELECT COUNT(*) FROM progress_only_positions) + '
      '(SELECT COUNT(*) FROM progress_only_manga_series) AS n',
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        progressOnlyBooks,
        progressOnlyPositions,
        progressOnlyMangaSeries,
      },
    ).getSingle();
    return row.read<int>('n');
  }

  /// 键已经对上 host 书库条目的记录（收养候选）：书 → 书键对应的书 uid；视频 → 视频
  /// bookUid；有声书 → 记录键（= 有声书身份的 `progress_key`；身份名下还有没有行由调用方
  /// 经身份读口确认）；在线漫画章状态 → 书键对应的书 uid（键取作品表与章表的并集：缺了作品行
  /// 的章行也一样收走）。四条连表读，没有逐键查询；没有记录时都是空结果。
  Future<
    ({
      Map<String, String> bookUidByKey,
      List<String> videoKeys,
      List<String> audiobookKeys,
      Map<String, String> mangaUidByKey,
    })
  >
  progressOnlyAdoptionCandidates() async {
    final List<QueryRow> manga = await customSelect(
      'SELECT k.book_key AS k, e.uid AS uid FROM ('
      'SELECT book_key FROM progress_only_manga_series UNION '
      'SELECT book_key FROM progress_only_manga_chapters) k '
      "JOIN epub_books e ON e.book_key = k.book_key WHERE e.uid != ''",
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        progressOnlyMangaSeries,
        progressOnlyMangaChapters,
        epubBooks,
      },
    ).get();
    final List<QueryRow> books = await customSelect(
      'SELECT p.book_key AS k, e.uid AS uid FROM progress_only_books p '
      "JOIN epub_books e ON e.book_key = p.book_key WHERE e.uid != ''",
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        progressOnlyBooks,
        epubBooks,
      },
    ).get();
    final List<QueryRow> videos = await customSelect(
      'SELECT p.item_key AS k FROM progress_only_positions p '
      'JOIN video_books v ON v.book_uid = p.item_key WHERE p.kind = ?',
      variables: <Variable<Object>>[
        Variable<String>(ProgressOnlyPositionKind.video.wireValue),
      ],
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        progressOnlyPositions,
        videoBooks,
      },
    ).get();
    final List<QueryRow> audiobooks = await customSelect(
      'SELECT p.item_key AS k FROM progress_only_positions p '
      'JOIN audiobook_identities i ON i.progress_key = p.item_key '
      'WHERE p.kind = ?',
      variables: <Variable<Object>>[
        Variable<String>(ProgressOnlyPositionKind.audiobook.wireValue),
      ],
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        progressOnlyPositions,
        audiobookIdentities,
      },
    ).get();
    return (
      bookUidByKey: <String, String>{
        for (final QueryRow r in books)
          r.read<String>('k'): r.read<String>('uid'),
      },
      videoKeys: <String>[for (final QueryRow r in videos) r.read<String>('k')],
      audiobookKeys: <String>[
        for (final QueryRow r in audiobooks) r.read<String>('k'),
      ],
      mangaUidByKey: <String, String>{
        for (final QueryRow r in manga)
          r.read<String>('k'): r.read<String>('uid'),
      },
    );
  }
}
