part of '../local_library_host_service.dart';

/// [LocalProgressOnlyHost._creation] 的结论：host 库里没有这个条目、
/// 也没有它的记录时，能不能新建一条 progress-only 记录。
enum _ProgressOnlyCreation {
  /// client 要求建、上限未到。
  allowed,

  /// client 没要求建（旧 client / 不合格条目）：照旧 missing。
  notRequested,

  /// client 要求建，但记录数已到 [kProgressOnlyRecordLimit]。
  limitReached,
}

/// progress-only 记录（[ProgressOnlyHost]，设计稿
/// `docs/specs/2026-11-28-progress-only-books-design.md`）：书 / 有声书 / 视频 / 在线源漫画章状态
/// 写入路径共用的「建不建、写记录」判定，记录的收养，以及管理页的列出 / 删除。
///
/// ## 收养
///
/// 记录的键一旦对上 host 书库里的真条目（host 自己导入 / 扫描到 / 对端推来了同一本书），记录
/// 就经该种进度的**唯一写者**按「严格较新者胜」并进真条目的进度并删掉：书 →
/// [ReaderProgressStore]（[SourceNewer]，单卷漫画由数据层落到它那一章的章状态，落地照常广播
/// 给开着的阅读器）；有声书 → [AudiobookStateStore]；视频 → [VideoProgressStore]；在线源漫画章状态 →
/// 章状态仓 `MangaProgressStore`（[landMangaChapterStates]，按章「较新者胜」，写下的章广播给开着的
/// 章会话；单卷作品落不进章状态，记录直接删掉）。不在 fushi_core
/// 的入库点里搬：那几个写者的裁决与落地广播只在它们自己那里（书级进度的单一写口，BUG-5655），
/// 入库点也有好几十处（导入、扫描、互联推送、备份合并的整行 SQL……），逐处挂钩迟早漏。
///
/// 触发点（同一个收养函数）：
/// - host 读写某个键的进度时，书库里有这个条目 → 先收养这一个键（同一事务），对端读写看到的
///   永远是并过之后的值；
/// - 本连接第一次碰进度前全量收养一次（旧库、host 停着时入库的条目）；
/// - 本连接存活期间书库表（书 / 有声书 / 字幕书 / 有声书身份 / 视频）有写入后全量收养一次
///   （本机作 host 时用户在本机导入了同一本书、把同一部在线漫画加进书架，打开它就是对端读到的
///   位置）。
///
/// 后两者经 [LibraryHostContext.bind] 绑在当前这条连接上：库换代（恢复备份等）后对着新库
/// 重建，表写入订阅随旧连接一起收掉。
///
/// 书 / 有声书 / 视频 / 漫画四个模块（[LocalBookLibraryHost] / [LocalAudiobookLibraryHost] /
/// [LocalVideoLibraryHost] / [LocalMangaLibraryHost]）持有同一个实例，写入路径调它的库内私有方法；
/// 对端看到的是模块表里的 `progressOnly`（书 / 有声书 / 视频）与 `progressOnlyMangaChapters`
/// （在线源漫画章状态，由漫画模块实现）两个能力。
@hostAssembly
final class LocalProgressOnlyHost extends _LibraryHostModule
    implements ProgressOnlyHost {
  LocalProgressOnlyHost({required LibraryHostContext context}) : super(context);

  /// 当前连接的全量收养（建它时跑一次，之后书库表每有写入再跑一次）。
  late final LibraryBound<FushiDatabase, _ProgressOnlyAdopter> _adopter =
      _context.bind(
        build: (FushiDatabase db) => _ProgressOnlyAdopter(
          db: db,
          adoptAll: () => _runSyncStateExclusive(
            () => db.transaction(() => _adoptAllIn(db)),
          ),
        ),
        retire: (_ProgressOnlyAdopter stale) => stale.close(),
      );

  @override
  int get progressOnlyRecordLimit => kProgressOnlyRecordLimit;

  /// 本连接第一次碰进度之前的全量收养（之后是空等一个已完成的 future）。失败照抛，下次重试。
  Future<void> _ensureAdopted() => _adopter.value.initial();

  /// 测试入口：等首趟收养与当前这一趟（书库表写入触发的）后台收养跑完。调用方先让书库写入
  /// 的表更新事件送达（`pumpEventQueue`）。
  @visibleForTesting
  Future<void> adoptionSettledForTest() async {
    final _ProgressOnlyAdopter adopter = _adopter.value;
    await adopter.initial();
    await adopter._running;
  }

  /// 没有条目也没有记录时能否新建记录。须在调用方的事务里调（上限判定与插入原子）。
  Future<_ProgressOnlyCreation> _creation({required bool requested}) async {
    if (!requested) return _ProgressOnlyCreation.notRequested;
    return await _db.countProgressOnlyRecords() >= progressOnlyRecordLimit
        ? _ProgressOnlyCreation.limitReached
        : _ProgressOnlyCreation.allowed;
  }

  // ── 写入 ─────────────────────────────────────────────────────────

  /// 书不在库时写书进度记录（须在调用方的事务与窄锁内）。判定与真条目同一个寄存器语义。
  Future<LiveBookProgressWriteOutcome> _putBook(
    String bookKey,
    RemoteBookProgress progress, {
    required List<BookProgressBaseline>? expected,
    required bool createProgressOnly,
  }) async {
    final ProgressOnlyBookRow? record = await _db.getProgressOnlyBook(bookKey);
    if (record == null) {
      final _ProgressOnlyCreation creation = await _creation(
        requested: createProgressOnly,
      );
      if (creation != _ProgressOnlyCreation.allowed) {
        return LiveBookProgressWriteOutcome(
          result: LiveWriteResult.missing,
          current: RemoteBookProgress.empty,
          progressOnlyLimitReached:
              creation == _ProgressOnlyCreation.limitReached,
        );
      }
    }
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final ({LiveWriteResult result, RemoteBookProgress next}) decision =
        resolveRegisterWrite(
          kBookProgressRegister,
          current: record == null
              ? RemoteBookProgress.empty
              : _bookProgressOfRecord(record),
          incoming: progress,
          expected: expected,
          nowMs: nowMs,
        );
    if (decision.result == LiveWriteResult.applied) {
      final RemoteBookProgress next = decision.next;
      await _db.upsertProgressOnlyBook(
        ProgressOnlyBooksCompanion.insert(
          bookKey: bookKey,
          sectionIndex: next.sectionIndex,
          normCharOffset: next.normCharOffset,
          charOffset: Value<int>(next.charOffset),
          updatedAt: next.updatedAtMs,
          createdAt: record?.createdAt ?? nowMs,
        ),
      );
    }
    return LiveBookProgressWriteOutcome(
      result: decision.result,
      current: decision.next,
    );
  }

  /// 有声书 / 视频不在库时写位置记录（须在调用方的事务与窄锁内）。
  Future<LivePositionWriteOutcome> _putPosition(
    ProgressOnlyPositionKind kind,
    String key, {
    required int positionMs,
    required int updatedAtMs,
    required List<int>? expectedPositionsMs,
    required bool createProgressOnly,
  }) async {
    final ProgressOnlyPositionRow? record = await _db.getProgressOnlyPosition(
      kind,
      key,
    );
    if (record == null) {
      final _ProgressOnlyCreation creation = await _creation(
        requested: createProgressOnly,
      );
      if (creation != _ProgressOnlyCreation.allowed) {
        return LivePositionWriteOutcome(
          result: LiveWriteResult.missing,
          positionMs: 0,
          updatedAtMs: 0,
          progressOnlyLimitReached:
              creation == _ProgressOnlyCreation.limitReached,
        );
      }
    }
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    // 与真条目同一个判定函数：未来戳截短、前置条件、LWW 全照旧。
    final ({LiveWriteResult result, ({int positionMs, int updatedAtMs}) next})
    decision = resolveRegisterWrite(
      kPlaybackPositionRegister,
      current: (
        positionMs: record?.positionMs ?? 0,
        updatedAtMs: record?.updatedAt ?? 0,
      ),
      incoming: (positionMs: positionMs, updatedAtMs: updatedAtMs),
      expected: expectedPositionsMs,
      nowMs: nowMs,
    );
    if (decision.result == LiveWriteResult.applied) {
      await _db.upsertProgressOnlyPosition(
        kind: kind,
        itemKey: key,
        positionMs: decision.next.positionMs,
        updatedAtMs: decision.next.updatedAtMs,
        createdAtMs: record?.createdAt ?? nowMs,
      );
    }
    return LivePositionWriteOutcome(
      result: decision.result,
      positionMs: decision.next.positionMs,
      updatedAtMs: decision.next.updatedAtMs,
    );
  }

  /// 在线源漫画 [bookKey] 不在库时把 [incoming] 按章写进它的记录（须在调用方的事务与窄锁内）。
  /// 记录已有就照常按章合并；没有时只在 [createProgressOnly]、[incoming] 非空且未到上限时新建。
  Future<MangaChapterProgressMerge> _putMangaChapters(
    String bookKey,
    Map<String, RemoteMangaChapterState> incoming, {
    required bool createProgressOnly,
    required String title,
  }) async {
    if (await _db.getProgressOnlyMangaSeries(bookKey) == null) {
      if (incoming.isEmpty) return const MangaChapterProgressMerge.missing();
      switch (await _creation(requested: createProgressOnly)) {
        case _ProgressOnlyCreation.allowed:
          break;
        case _ProgressOnlyCreation.notRequested:
          return const MangaChapterProgressMerge.missing();
        case _ProgressOnlyCreation.limitReached:
          return const MangaChapterProgressMerge.limitReached();
      }
    }
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    await landProgressOnlyMangaChapters(
      _db,
      bookKey: bookKey,
      title: title,
      incoming: incoming,
      nowMs: nowMs,
      createdAtMs: nowMs,
    );
    final Map<String, RemoteMangaChapterState>? record =
        await _mangaChapterRecord(bookKey);
    return record == null
        ? const MangaChapterProgressMerge.missing()
        : MangaChapterProgressMerge.merged(record);
  }

  // ── 收养 ─────────────────────────────────────────────────────────

  /// 书键 [bookKey] 的记录并进书库里的书 [book]（须在调用方的事务里；没有记录是空操作）。
  ///
  /// 章节式漫画没有书级进度（设计 §3.9），记录落不进任何地方：直接删掉（host 对这个键的书级
  /// 读写也一律当它不在库）。
  Future<void> _adoptBook(String bookKey, EpubBookRow book) =>
      _adoptBookIn(_db, bookKey, book.uid, book.progressShape);

  /// 有声书记录 [identity]（wire 身份）并进身份 [resolved] 的位置（须在调用方的事务里）。
  Future<void> _adoptAudiobook(String identity, AudiobookIdentity resolved) =>
      _adoptAudiobookIn(_db, identity, resolved);

  /// 视频记录 [bookUid] 并进书库里这条视频的整条（第 0 集）位置（须在调用方的事务里）。
  Future<void> _adoptVideo(String bookUid) => _adoptVideoIn(_db, bookUid);

  /// 在线漫画记录 [bookKey] 并进书库里这部作品（uid [bookUid]）的章状态（须在调用方的事务里；
  /// 没有记录是空操作）。
  Future<void> _adoptMangaChapters(String bookKey, String bookUid) =>
      _adoptMangaChaptersIn(_db, bookKey, bookUid);

  /// 全量收养：键已对上书库条目的记录全部并进去。
  Future<void> _adoptAllIn(FushiDatabase db) async {
    final ({
      Map<String, String> bookUidByKey,
      List<String> videoKeys,
      List<String> audiobookKeys,
      Map<String, String> mangaUidByKey,
    })
    candidates = await db.progressOnlyAdoptionCandidates();
    for (final MapEntry<String, String> e in candidates.bookUidByKey.entries) {
      final EpubBookRow? book = await db.getEpubBook(e.key);
      if (book == null || book.uid != e.value) continue;
      await _adoptBookIn(db, e.key, book.uid, book.progressShape);
    }
    for (final String key in candidates.audiobookKeys) {
      final AudiobookIdentityRows? rows =
          await loadAudiobookIdentityRowsByWireIdentity(db, key);
      if (rows == null || !rows.exists) continue;
      await _adoptAudiobookIn(db, key, rows.identity);
    }
    for (final String key in candidates.videoKeys) {
      await _adoptVideoIn(db, key);
    }
    for (final MapEntry<String, String> e in candidates.mangaUidByKey.entries) {
      await _adoptMangaChaptersIn(db, e.key, e.value);
    }
  }

  static Future<void> _adoptMangaChaptersIn(
    FushiDatabase db,
    String bookKey,
    String bookUid,
  ) async {
    final Map<String, RemoteMangaChapterState> record =
        await readProgressOnlyMangaChapterStates(db, bookKey);
    if (record.isEmpty &&
        await db.getProgressOnlyMangaSeries(bookKey) == null) {
      return;
    }
    // 经章状态仓按章「较新者胜」落地（同一个寄存器次序，写下的章广播给开着的章会话）；单卷作品
    // 的那一章是书级进度，章状态仓不收（返回空），记录落不进任何地方，照样删掉。
    await landMangaChapterStates(
      db,
      bookUid: bookUid,
      incoming: record,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    await db.deleteProgressOnlyMangaSeries(bookKey);
  }

  static Future<void> _adoptBookIn(
    FushiDatabase db,
    String bookKey,
    String bookUid,
    BookProgressShape shape,
  ) async {
    final ProgressOnlyBookRow? record = await db.getProgressOnlyBook(bookKey);
    if (record == null) return;
    if (shape.hasBookLevel) {
      // 经 host 书级进度的唯一提交点、按「来源严格较新才写」：书本来没有进度就落记录，已有
      // 就比戳。落地照常广播。
      await _commitHostBookProgress(
        db,
        bookUid: bookUid,
        progress: _bookProgressOfRecord(record),
        guard: const SourceNewer(),
      );
    }
    await db.deleteProgressOnlyBook(bookKey);
  }

  static Future<void> _adoptAudiobookIn(
    FushiDatabase db,
    String identity,
    AudiobookIdentity resolved,
  ) async {
    final ProgressOnlyPositionRow? record = await db.getProgressOnlyPosition(
      ProgressOnlyPositionKind.audiobook,
      identity,
    );
    if (record == null) return;
    final AudiobookStateStore store = AudiobookStateStore(db);
    final ({int positionMs, int updatedAtMs}) current = await store.position(
      resolved.progressKey,
    );
    final ({int positionMs, int updatedAtMs}) incoming = (
      positionMs: record.positionMs,
      updatedAtMs: record.updatedAt,
    );
    if (registerLwwReplaces(
      kPlaybackPositionRegister,
      current: current,
      incoming: incoming,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    )) {
      await store.putPosition(
        resolved.progressKey,
        positionMs: incoming.positionMs,
        stampMs: incoming.updatedAtMs,
      );
    }
    await db.deleteProgressOnlyPosition(
      ProgressOnlyPositionKind.audiobook,
      identity,
    );
  }

  static Future<void> _adoptVideoIn(FushiDatabase db, String bookUid) async {
    final ProgressOnlyPositionRow? record = await db.getProgressOnlyPosition(
      ProgressOnlyPositionKind.video,
      bookUid,
    );
    if (record == null) return;
    final VideoProgressStore store = VideoProgressStore.of(db);
    final VideoProgressKey key = VideoProgressKey(bookUid);
    final ({int positionMs, int updatedAtMs}) incoming = (
      positionMs: record.positionMs,
      updatedAtMs: record.updatedAt,
    );
    if (registerLwwReplaces(
      kPlaybackPositionRegister,
      current: (await store.read(key)).position,
      incoming: incoming,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    )) {
      await store.putPosition(
        key,
        positionMs: incoming.positionMs,
        at: incoming.updatedAtMs,
      );
    }
    await db.deleteProgressOnlyPosition(
      ProgressOnlyPositionKind.video,
      bookUid,
    );
  }

  // ── 读 / 管理 ────────────────────────────────────────────────────

  @override
  Future<Map<String, ({int positionMs, int updatedAtMs})>>
  getProgressOnlyPositions(ProgressOnlyPositionKind kind) async {
    await _ensureAdopted();
    return <String, ({int positionMs, int updatedAtMs})>{
      for (final ProgressOnlyPositionRow r
          in await _db.getProgressOnlyPositions(kind))
        r.itemKey: (positionMs: r.positionMs, updatedAtMs: r.updatedAt),
    };
  }

  @override
  Future<({int positionMs, int updatedAtMs})?> getProgressOnlyPosition(
    ProgressOnlyPositionKind kind,
    String key,
  ) async {
    await _ensureAdopted();
    final ProgressOnlyPositionRow? r = await _db.getProgressOnlyPosition(
      kind,
      key,
    );
    return r == null
        ? null
        : (positionMs: r.positionMs, updatedAtMs: r.updatedAt);
  }

  /// 书键 [bookKey] 的书记录（书不在库时 host 的书进度读口用）。
  Future<RemoteBookProgress?> _bookRecord(String bookKey) async {
    final ProgressOnlyBookRow? r = await _db.getProgressOnlyBook(bookKey);
    return r == null ? null : _bookProgressOfRecord(r);
  }

  /// 在线漫画 [bookKey] 的章记录；没有 → null（作品不在库时 host 的章进度读口用）。
  Future<Map<String, RemoteMangaChapterState>?> _mangaChapterRecord(
    String bookKey,
  ) async {
    final Map<String, RemoteMangaChapterState> record =
        await readProgressOnlyMangaChapterStates(_db, bookKey);
    return record.isEmpty ? null : record;
  }

  /// 全部书记录：书键 → 进度（批量书进度读口合进书库的书之前用）。
  Future<Map<String, RemoteBookProgress>> _allBookRecords() async =>
      <String, RemoteBookProgress>{
        for (final ProgressOnlyBookRow r in await _db.getAllProgressOnlyBooks())
          r.bookKey: _bookProgressOfRecord(r),
      };

  @override
  Future<List<ProgressOnlyRecordInfo>> listProgressOnlyRecords() async {
    await _ensureAdopted();
    final List<ProgressOnlyRecordInfo> out = <ProgressOnlyRecordInfo>[
      for (final ProgressOnlyBookRow r in await _db.getAllProgressOnlyBooks())
        ProgressOnlyRecordInfo(
          kind: ProgressOnlyRecordKind.book,
          key: r.bookKey,
          updatedAtMs: r.updatedAt,
          createdAtMs: r.createdAt,
          sectionIndex: r.sectionIndex,
          normCharOffset: r.normCharOffset,
        ),
      for (final ProgressOnlyPositionRow r
          in await _db.getAllProgressOnlyPositions())
        if (ProgressOnlyPositionKind.fromWire(r.kind)
            case final ProgressOnlyPositionKind kind)
          ProgressOnlyRecordInfo(
            kind: switch (kind) {
              ProgressOnlyPositionKind.audiobook =>
                ProgressOnlyRecordKind.audiobook,
              ProgressOnlyPositionKind.video => ProgressOnlyRecordKind.video,
            },
            key: r.itemKey,
            updatedAtMs: r.updatedAt,
            createdAtMs: r.createdAt,
            positionMs: r.positionMs,
          ),
      for (final ProgressOnlyMangaSeriesSummary m
          in await _db.getProgressOnlyMangaSeriesSummaries())
        ProgressOnlyRecordInfo(
          kind: ProgressOnlyRecordKind.mangaChapters,
          key: m.bookKey,
          updatedAtMs: m.updatedAt,
          createdAtMs: m.createdAt,
          title: m.title,
          chapterCount: m.chapterCount,
          readChapterCount: m.readChapterCount,
        ),
    ];
    out.sort(
      (ProgressOnlyRecordInfo a, ProgressOnlyRecordInfo b) =>
          b.updatedAtMs.compareTo(a.updatedAtMs),
    );
    return out;
  }

  @override
  Future<bool> deleteProgressOnlyRecord(
    ProgressOnlyRecordKind kind,
    String key,
  ) async {
    late int deleted;
    // 与写入同一把窄锁：删除不插进某条 PUT 的读-比较-写中间。
    await _runSyncStateExclusive(() async {
      deleted = switch (kind) {
        ProgressOnlyRecordKind.book => await _db.deleteProgressOnlyBook(key),
        ProgressOnlyRecordKind.audiobook =>
          await _db.deleteProgressOnlyPosition(
            ProgressOnlyPositionKind.audiobook,
            key,
          ),
        ProgressOnlyRecordKind.video => await _db.deleteProgressOnlyPosition(
          ProgressOnlyPositionKind.video,
          key,
        ),
        ProgressOnlyRecordKind.mangaChapters =>
          await _db.deleteProgressOnlyMangaSeries(key),
      };
    });
    return deleted > 0;
  }
}

RemoteBookProgress _bookProgressOfRecord(ProgressOnlyBookRow r) =>
    RemoteBookProgress(
      sectionIndex: r.sectionIndex,
      normCharOffset: r.normCharOffset,
      charOffset: r.charOffset,
      updatedAtMs: r.updatedAt,
    );

/// 一条连接上的全量收养：建时跑一次（[initial]），之后书库表每有写入再跑一次；同一时刻
/// 最多一趟，跑的期间又有写入就在这趟之后再补一趟（不排长队、不漏）。视频库行走书库行
/// 读缓存（[VideoLibraryProjection.changes]）：`video_books` 只许读缓存一家挂表级监听；
/// 收养条件是「库里有这个 uid」，所以只认新增的行，每秒一次的断点写入不触发。
final class _ProgressOnlyAdopter {
  _ProgressOnlyAdopter({
    required FushiDatabase db,
    required Future<void> Function() adoptAll,
  }) : _adoptAll = adoptAll {
    _updates = db
        .tableUpdates(
          TableUpdateQuery.onAllTables(
            <ResultSetImplementation<dynamic, dynamic>>[
              db.epubBooks,
              db.audiobooks,
              db.srtBooks,
              db.audiobookIdentities,
            ],
          ),
        )
        .listen((_) => _schedule());
    _videoRows = VideoLibraryProjection.of(
      db,
    ).changes(differs: videoBookAdded).listen((_) => _schedule());
  }

  final Future<void> Function() _adoptAll;
  late final StreamSubscription<Set<TableUpdate>> _updates;
  late final StreamSubscription<VideoLibrarySnapshot> _videoRows;

  Future<void>? _initial;
  Future<void>? _running;
  bool _again = false;
  bool _closed = false;

  /// 首趟全量收养；失败清掉，下次调用重试。
  Future<void> initial() => _initial ??= _adoptAll().then<void>(
    (_) {},
    onError: (Object e, StackTrace st) {
      _initial = null;
      Error.throwWithStackTrace(e, st);
    },
  );

  void _schedule() {
    if (_closed) return;
    if (_running != null) {
      _again = true;
      return;
    }
    _running = _drain();
  }

  Future<void> _drain() async {
    try {
      do {
        _again = false;
        try {
          await _adoptAll();
        } on Object catch (e, st) {
          // 后台补收养失败不影响任何请求：host 读写这个键时还会在自己的事务里先收养，
          // 下一次书库写入也会再触发一趟。记下来，不吞成「成功」。
          engineLog.log('LocalProgressOnlyHost.adoptionSweep', e, st);
        }
      } while (_again && !_closed);
    } finally {
      _running = null;
    }
  }

  void close() {
    _closed = true;
    unawaited(_updates.cancel());
    unawaited(_videoRows.cancel());
  }
}
