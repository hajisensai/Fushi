// 互联 host 的 progress-only 记录（v183，设计稿
// `docs/specs/2026-11-28-progress-only-books-design.md`）：读写、计数与「真条目入库时收养」。
part of 'database.dart';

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

  /// 两张表的记录总数（host 的记录上限按它判）。
  Future<int> countProgressOnlyRecords() async {
    final QueryRow row = await customSelect(
      'SELECT (SELECT COUNT(*) FROM progress_only_books) + '
      '(SELECT COUNT(*) FROM progress_only_positions) AS n',
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        progressOnlyBooks,
        progressOnlyPositions,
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

  /// 三种收养一个事务做完（备份合并 / 覆盖恢复的 DB 阶段末尾、host 进程首次访问进度前）。
  Future<void> adoptAllProgressOnlyRecords() => transaction(() async {
    await adoptProgressOnlyBooks();
    await adoptProgressOnlyAudiobooks();
    await adoptProgressOnlyVideos();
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
