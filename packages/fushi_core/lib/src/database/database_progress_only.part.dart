// 互联 host 的 progress-only 记录（v187 段 9，设计稿
// `docs/specs/2026-11-28-progress-only-books-design.md`）：记录表的读写与计数。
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

/// progress-only 记录表的数据访问（只有记录表本身）。
///
/// 记录的建立 / 更新 / 收养（并进真条目的进度）都在互联 host 那一层
/// （fushi_engine `LocalProgressOnlyHost`）：收养要经各种进度的唯一写者落地（书级进度仓
/// `ReaderProgressStore`、[AudiobookStateStore]、[VideoProgressStore]），那几个写者的裁决与
/// 落地广播不在本包里复制一份。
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

  /// 全部记录的条数（host 的记录上限按它判）。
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

  /// 键已经对上 host 书库条目的记录（收养候选）：书 → 书键对应的书 uid；视频 → 视频
  /// bookUid；有声书 → 记录键（= 有声书身份的 `progress_key`；身份名下还有没有行由调用方
  /// 经身份读口确认）。三条连表读，没有逐键查询；没有记录时三条都是空结果。
  Future<
    ({
      Map<String, String> bookUidByKey,
      List<String> videoKeys,
      List<String> audiobookKeys,
    })
  >
  progressOnlyAdoptionCandidates() async {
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
    );
  }
}
