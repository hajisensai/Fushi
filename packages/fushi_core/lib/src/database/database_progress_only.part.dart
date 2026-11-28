// 互联 host 的 progress-only 记录（v183 书 / 播放位置，v184 在线漫画章状态；设计稿
// `docs/specs/2026-11-28-progress-only-books-design.md`）：读写、计数与「真条目入库时收养」。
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

/// progress-only 记录的读写与收养。
///
/// 不变式：任何已提交的事务之后，同一个键不会既是 host 库里的真条目、又是一条
/// progress-only 记录。入库单点（[FushiDatabase.insertEpubBook]、[ensureAudiobookRow]、
/// [upsertVideoBook]）在自己的事务里调对应的 `adoptProgressOnly*`；整行 SQL 搬运的批量路径
/// （备份合并 / 覆盖恢复）在 DB 阶段末尾调 [adoptAllProgressOnlyRecords]。源码扫描守卫
/// `progress_only_adoption_guard_test.dart` 钉住「新入库路径忘了收养」这一整类。
mixin _FushiDbProgressOnly
    on
        _$FushiDatabase,
        _FushiDbInfra,
        _FushiDbLibrary,
        _FushiDbTagsSync,
        _FushiDbPrefsMedia {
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

  // ── 在线漫画章状态（v184）───────────────────────────────────────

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

  /// 把 [rows] 按章合并进作品 [bookKey] 的记录：[replaces] 判为该盖的才写（与
  /// `upsertMangaChapterStatesWhere` 同一口径，判定函数由调用方给，引擎用的是同一个按章
  /// LWW）。返回写下的章 key。
  ///
  /// 作品行与章行同生：作品行不在、又真写下了章，就在同一事务里建作品行（[createdAtMs]）。
  /// [title] 非空且与作品行里的不同就更新（显示用）。[rows] 的 `bookKey` 一律以参数为准。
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
        if (!replaces(existing[row.chapterKey], row)) continue;
        await into(progressOnlyMangaChapters).insertOnConflictUpdate(
          row.copyWith(bookKey: bookKey).toCompanion(false),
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

  /// 删掉作品 [bookKey] 的记录（作品行与全部章行，一个事务）；返回删掉的作品行数。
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

  /// 全部表的记录总数（host 的记录上限按它判）：书一本、播放位置一条、在线漫画一部作品
  /// 各算一条（章行不单独计数）。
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

  // ── 收养 ────────────────────────────────────────────────────────

  /// 把书键已在 `epub_books`（uid 非空）里的书记录搬进该书的 `reader_positions` 并删掉。
  /// [bookKey] 给了只处理这一个键（入库单点），否则全部（批量路径 / 启动兜底）。
  ///
  /// 书已有位置时取 `updatedAt` 较大的一份：刚入库的书本来没有位置，这里的比较只是让
  /// 函数对任何调用时机都成立。
  Future<void> adoptProgressOnlyBooks({String? bookKey}) =>
      transaction(() async {
        final List<QueryRow> rows = await customSelect(
          'SELECT p.book_key AS book_key, e.uid AS uid '
          'FROM progress_only_books p '
          'JOIN epub_books e ON e.book_key = p.book_key '
          "WHERE e.uid != ''${bookKey == null ? '' : ' AND p.book_key = ?'}",
          variables: <Variable<Object>>[
            if (bookKey != null) Variable<String>(bookKey),
          ],
          readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
            progressOnlyBooks,
            epubBooks,
          },
        ).get();
        for (final QueryRow r in rows) {
          final String key = r.read<String>('book_key');
          final String uid = r.read<String>('uid');
          final ProgressOnlyBookRow? record = await getProgressOnlyBook(key);
          if (record == null) continue;
          final ReaderPositionRow? existing = await getReaderPosition(uid);
          if (existing == null || record.updatedAt > existing.updatedAt) {
            await upsertReaderPosition(
              ReaderPositionsCompanion(
                bookUid: Value<String>(uid),
                sectionIndex: Value<int>(record.sectionIndex),
                normCharOffset: Value<int>(record.normCharOffset),
                charOffset: Value<int>(record.charOffset),
                updatedAt: Value<int>(record.updatedAt),
              ),
            );
          }
          await deleteProgressOnlyBook(key);
        }
      });

  /// 把键已是 `audiobooks.bookKey` 的有声书记录搬进 `audiobook_pos_<bookKey>` /
  /// `audiobook_pos_at_<bookKey>` 偏好并删掉；已有偏好时取时间戳较新的一份。[bookKey]
  /// 语义同 [adoptProgressOnlyBooks]。
  @override
  Future<void> adoptProgressOnlyAudiobooks({String? bookKey}) =>
      _adoptProgressOnlyPositions(
        kind: ProgressOnlyPositionKind.audiobook,
        existingSql: 'SELECT book_key FROM audiobooks',
        existingTable: audiobooks,
        itemKey: bookKey,
        keys: audiobookPositionPrefKeys,
      );

  /// 把键已是 `video_books.bookUid` 的视频记录搬进 `video_remote_position_<uid>` /
  /// `_at_` 偏好（host 读写视频断点的同一键空间），并像 host 收下对端位置那样镜像进
  /// 该行的 `lastPositionMs` / `lastPlayedAt`（host 自己的「继续观看」读行）；已有偏好时
  /// 取时间戳较新的一份。[bookUid] 语义同 [adoptProgressOnlyBooks]。
  @override
  Future<void> adoptProgressOnlyVideos({String? bookUid}) =>
      _adoptProgressOnlyPositions(
        kind: ProgressOnlyPositionKind.video,
        existingSql: 'SELECT book_uid FROM video_books',
        existingTable: videoBooks,
        itemKey: bookUid,
        keys: videoRemotePositionPrefKeys,
        mirror: (String uid, ProgressOnlyPositionRow record) =>
            (update(videoBooks)..where((t) => t.bookUid.equals(uid))).write(
              VideoBooksCompanion(
                lastPositionMs: Value<int>(record.positionMs),
                lastPlayedAt: Value<int?>(
                  record.updatedAt > 0 ? record.updatedAt : null,
                ),
              ),
            ),
      );

  /// 把书键已在 `epub_books`（uid 非空）里的在线漫画章状态记录搬进该书的
  /// `manga_chapter_states`，再删掉这个键的作品行与章行。[bookKey] 语义同
  /// [adoptProgressOnlyBooks]。
  ///
  /// 按章一条集合式 upsert：本书没有这一章就写入，有就只在记录的 `updated_at` 更新时覆盖
  /// （同戳保留已有的一行）。键集合取作品表与章表的并集，所以就算有缺了作品行的章行也一样
  /// 收走，「一个键不会两边都有」不依赖两表同生的约定。
  Future<void> adoptProgressOnlyMangaChapters({String? bookKey}) =>
      transaction(() async {
        final List<QueryRow> rows = await customSelect(
          'SELECT k.book_key AS book_key, e.uid AS uid FROM ('
          'SELECT book_key FROM progress_only_manga_series UNION '
          'SELECT book_key FROM progress_only_manga_chapters) k '
          'JOIN epub_books e ON e.book_key = k.book_key '
          "WHERE e.uid != ''${bookKey == null ? '' : ' AND k.book_key = ?'}",
          variables: <Variable<Object>>[
            if (bookKey != null) Variable<String>(bookKey),
          ],
          readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
            progressOnlyMangaSeries,
            progressOnlyMangaChapters,
            epubBooks,
          },
        ).get();
        for (final QueryRow r in rows) {
          final String key = r.read<String>('book_key');
          final String uid = r.read<String>('uid');
          await customUpdate(
            'INSERT INTO manga_chapter_states (book_uid, chapter_key, '
            'last_page, last_fraction, page_count, read_at, updated_at) '
            'SELECT ?, chapter_key, last_page, last_fraction, page_count, '
            'read_at, updated_at FROM progress_only_manga_chapters '
            'WHERE book_key = ? '
            'ON CONFLICT (book_uid, chapter_key) DO UPDATE SET '
            'last_page = excluded.last_page, '
            'last_fraction = excluded.last_fraction, '
            'page_count = excluded.page_count, '
            'read_at = excluded.read_at, '
            'updated_at = excluded.updated_at '
            'WHERE excluded.updated_at > manga_chapter_states.updated_at',
            variables: <Variable<Object>>[
              Variable<String>(uid),
              Variable<String>(key),
            ],
            updates: <TableInfo<Table, dynamic>>{mangaChapterStates},
            updateKind: UpdateKind.update,
          );
          await deleteProgressOnlyMangaSeries(key);
        }
      });

  /// 全部收养一个事务做完（备份合并 / 覆盖恢复的 DB 阶段末尾、host 进程首次访问进度前）。
  Future<void> adoptAllProgressOnlyRecords() => transaction(() async {
    await adoptProgressOnlyBooks();
    await adoptProgressOnlyAudiobooks();
    await adoptProgressOnlyVideos();
    await adoptProgressOnlyMangaChapters();
  });

  Future<void> _adoptProgressOnlyPositions({
    required ProgressOnlyPositionKind kind,
    required String existingSql,
    required ResultSetImplementation<dynamic, dynamic> existingTable,
    required String? itemKey,
    required PositionPrefKeys keys,
    Future<Object?> Function(String itemKey, ProgressOnlyPositionRow record)?
    mirror,
  }) => transaction(() async {
    final List<ProgressOnlyPositionRow> records = await customSelect(
      'SELECT * FROM progress_only_positions '
      'WHERE kind = ? AND item_key IN ($existingSql)'
      '${itemKey == null ? '' : ' AND item_key = ?'}',
      variables: <Variable<Object>>[
        Variable<String>(kind.wireValue),
        if (itemKey != null) Variable<String>(itemKey),
      ],
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        progressOnlyPositions,
        existingTable,
      },
    ).asyncMap(progressOnlyPositions.mapFromRow).get();
    for (final ProgressOnlyPositionRow record in records) {
      final int storedAt = await getPrefTyped<int>(
        keys.atKey(record.itemKey),
        0,
      );
      if (record.updatedAt > storedAt) {
        await setPrefTyped<int>(
          keys.positionKey(record.itemKey),
          record.positionMs,
        );
        await setPrefTyped<int>(keys.atKey(record.itemKey), record.updatedAt);
        await mirror?.call(record.itemKey, record);
      }
      await deleteProgressOnlyPosition(kind, record.itemKey);
    }
  });
}
