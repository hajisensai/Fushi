part of '../local_library_host_service.dart';

/// [_LocalLibraryHostProgressOnly._progressOnlyCreation] 的结论：host 库里没有这个条目、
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
/// `docs/specs/2026-11-28-progress-only-books-design.md`）：书 / 有声书 / 视频写入路径共用的
/// 「建不建、写记录」判定，启动后一次的收养兜底，以及管理页的列出 / 删除。
mixin _LocalLibraryHostProgressOnly on _LocalLibraryHostBase {
  /// 本进程第一次碰进度之前做一次的全量收养（[FushiDatabase.adoptAllProgressOnlyRecords]）：
  /// 兜住旧版本写下的库、以及守卫看不见的入库路径。失败不吞：本次调用照抛，下次重试。
  Future<void>? _progressOnlyAdoption;

  @override
  int get progressOnlyRecordLimit => kProgressOnlyRecordLimit;

  @override
  Future<void> _ensureProgressOnlyAdopted() =>
      _progressOnlyAdoption ??= _db.adoptAllProgressOnlyRecords().then<void>(
        (_) {},
        onError: (Object e, StackTrace st) {
          _progressOnlyAdoption = null;
          Error.throwWithStackTrace(e, st);
        },
      );

  @override
  Future<_ProgressOnlyCreation> _progressOnlyCreation({
    required bool requested,
  }) async {
    if (!requested) return _ProgressOnlyCreation.notRequested;
    return await _db.countProgressOnlyRecords() >= progressOnlyRecordLimit
        ? _ProgressOnlyCreation.limitReached
        : _ProgressOnlyCreation.allowed;
  }

  @override
  Future<LivePositionWriteOutcome> _putProgressOnlyPosition(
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
      final _ProgressOnlyCreation creation = await _progressOnlyCreation(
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
    decision = resolveLivePositionWrite(
      current: (
        positionMs: record?.positionMs ?? 0,
        updatedAtMs: record?.updatedAt ?? 0,
      ),
      positionMs: positionMs,
      updatedAtMs: updatedAtMs,
      expectedPositionsMs: expectedPositionsMs,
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

  @override
  Future<Map<String, ({int positionMs, int updatedAtMs})>>
  getProgressOnlyPositions(ProgressOnlyPositionKind kind) async {
    await _ensureProgressOnlyAdopted();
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
    await _ensureProgressOnlyAdopted();
    final ProgressOnlyPositionRow? r = await _db.getProgressOnlyPosition(
      kind,
      key,
    );
    return r == null
        ? null
        : (positionMs: r.positionMs, updatedAtMs: r.updatedAt);
  }

  @override
  Future<List<ProgressOnlyRecordInfo>> listProgressOnlyRecords() async {
    await _ensureProgressOnlyAdopted();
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
        if (ProgressOnlyPositionKind.fromWire(r.kind) case final kind?)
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
      for (final ProgressOnlyMangaSeriesSummary s
          in await _db.getProgressOnlyMangaSeriesSummaries())
        ProgressOnlyRecordInfo(
          kind: ProgressOnlyRecordKind.mangaChapters,
          key: s.bookKey,
          updatedAtMs: s.updatedAt,
          createdAtMs: s.createdAt,
          title: s.title,
          chapterCount: s.chapterCount,
          readChapterCount: s.readChapterCount,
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
