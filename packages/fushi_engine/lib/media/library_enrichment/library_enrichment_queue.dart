/// 入库后增强队列的唯一读写口（设计 `docs/specs/2026-12-01-batch3-single-migration.md` §3.4）。
///
/// 表 `library_enrichment_jobs` 是设备本地状态（备份 `alwaysStripped`、不进同步 / Profile）。
/// 作业的生命周期全部经这里：
///
/// - 入列 [enqueue]：没有就插 `pending`；已在 `pending` / `running` 只补签名；`failed` 且
///   入列方给的签名与失败时记下的不同（文件被换、补了 sidecar）才回到 `pending`——失败是
///   终态，签名不变就不再尝试（取代会话级的 `CoverBackfillLedger`，失败从此跨重启记住）。
/// - worker 认领 [claimNext] → 做完 [complete]（删行）/ 失败 [fail]（记签名与原因）/ 本轮
///   做不了 [release]（回 `pending`，见 `EnrichmentOutcome.blocked`）。
/// - worker 起动时 [resetRunning]：进程退出后不可能还在跑。
/// - 用户显式「重新获取」[retryFailed]。
///
/// 本类不缓存任何状态，`LibraryEnrichmentQueue(db)` 随建随用；作业表的变化经
/// [watchChanged] 通知 worker。
library;

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/media/library_enrichment/enrichment_job.dart';

/// 见库文档。
final class LibraryEnrichmentQueue {
  /// [clock] 只给测试注入（毫秒）。
  LibraryEnrichmentQueue(this._db, {int Function()? clock})
    : _clock = clock ?? _nowMs;

  final FushiDatabase _db;
  final int Function() _clock;

  static int _nowMs() => DateTime.now().millisecondsSinceEpoch;

  $LibraryEnrichmentJobsTable get _jobs => _db.libraryEnrichmentJobs;

  /// 入列一条作业（语义见库文档）。返回作业此刻是不是 `pending`（新插入、原本就在等、或
  /// 因签名变化从 `failed` 回到等待）。
  Future<bool> enqueue(
    EnrichmentUnit unit,
    EnrichmentJobKind kind, {
    String? inputSignature,
  }) => _db.transaction(() => _enqueueOne(unit, kind, inputSignature));

  /// 批量入列（一个事务）。返回此刻处于 `pending` 的条数。
  Future<int> enqueueAll(
    Iterable<EnrichmentUnit> units,
    EnrichmentJobKind kind, {
    String? Function(EnrichmentUnit unit)? signatureOf,
  }) => _db.transaction(() async {
    int pending = 0;
    for (final EnrichmentUnit unit in units) {
      if (await _enqueueOne(unit, kind, signatureOf?.call(unit))) pending++;
    }
    return pending;
  });

  Future<bool> _enqueueOne(
    EnrichmentUnit unit,
    EnrichmentJobKind kind,
    String? signature,
  ) async {
    final int now = _clock();
    final LibraryEnrichmentJobRow? existing = await _select(unit, kind);
    if (existing == null) {
      await _db
          .into(_jobs)
          .insert(
            LibraryEnrichmentJobsCompanion.insert(
              unitType: unit.type.dbValue,
              unitUid: unit.uid,
              jobKind: kind.dbValue,
              inputSignature: Value<String?>(signature),
              createdAt: now,
              updatedAt: now,
            ),
          );
      return true;
    }
    final EnrichmentJobState? state = EnrichmentJobState.fromDb(existing.state);
    if (state == EnrichmentJobState.failed) {
      if (signature == null || signature == existing.inputSignature) {
        return false;
      }
      await _write(
        existing.jobId,
        LibraryEnrichmentJobsCompanion(
          state: Value<String>(EnrichmentJobState.pending.dbValue),
          inputSignature: Value<String?>(signature),
          lastError: const Value<String?>(null),
          claimedBy: const Value<String?>(null),
          updatedAt: Value<int>(now),
        ),
      );
      return true;
    }
    if (signature != null && signature != existing.inputSignature) {
      await _write(
        existing.jobId,
        LibraryEnrichmentJobsCompanion(
          inputSignature: Value<String?>(signature),
          updatedAt: Value<int>(now),
        ),
      );
    }
    return state == EnrichmentJobState.pending;
  }

  /// 认领最早入列的一条 `pending` 作业（只认 [handled] 里的「单元类型 × 种类」）并标成
  /// `running`。没有可认领的返回 null。
  Future<EnrichmentJob?> claimNext(
    String workerId,
    Set<(EnrichmentUnitType, EnrichmentJobKind)> handled,
  ) {
    if (handled.isEmpty) return Future<EnrichmentJob?>.value();
    return _db.transaction(() async {
      Expression<bool> accepted = const Constant<bool>(false);
      for (final (EnrichmentUnitType type, EnrichmentJobKind kind) in handled) {
        accepted =
            accepted |
            (_jobs.unitType.equals(type.dbValue) &
                _jobs.jobKind.equals(kind.dbValue));
      }
      final LibraryEnrichmentJobRow? row =
          await (_db.select(_jobs)
                ..where(
                  (_) =>
                      _jobs.state.equals(EnrichmentJobState.pending.dbValue) &
                      accepted,
                )
                ..orderBy(<OrderingTerm Function($LibraryEnrichmentJobsTable)>[
                  (_) => OrderingTerm.asc(_jobs.jobId),
                ])
                ..limit(1))
              .getSingleOrNull();
      if (row == null) return null;
      await _write(
        row.jobId,
        LibraryEnrichmentJobsCompanion(
          state: Value<String>(EnrichmentJobState.running.dbValue),
          claimedBy: Value<String?>(workerId),
          updatedAt: Value<int>(_clock()),
        ),
      );
      return EnrichmentJob.fromRow(
        row.copyWith(
          state: EnrichmentJobState.running.dbValue,
          claimedBy: Value<String?>(workerId),
        ),
      );
    });
  }

  /// 做完：删行。
  Future<void> complete(EnrichmentJob job) =>
      (_db.delete(_jobs)..where((_) => _jobs.jobId.equals(job.jobId))).go();

  /// 失败：记原因与失败时归组单元的签名（[signature]，null = 拿不到），转 `failed`。
  Future<void> fail(
    EnrichmentJob job, {
    required String error,
    required String? signature,
  }) => _write(
    job.jobId,
    LibraryEnrichmentJobsCompanion(
      state: Value<String>(EnrichmentJobState.failed.dbValue),
      attempts: Value<int>(job.attempts + 1),
      lastError: Value<String?>(error),
      inputSignature: Value<String?>(signature),
      claimedBy: const Value<String?>(null),
      updatedAt: Value<int>(_clock()),
    ),
  );

  /// 本轮做不了（不是失败）：放回 `pending`。
  Future<void> release(EnrichmentJob job) =>
      (_db.update(_jobs)..where(
            (_) =>
                _jobs.jobId.equals(job.jobId) &
                _jobs.state.equals(EnrichmentJobState.running.dbValue),
          ))
          .write(
            LibraryEnrichmentJobsCompanion(
              state: Value<String>(EnrichmentJobState.pending.dbValue),
              claimedBy: const Value<String?>(null),
              updatedAt: Value<int>(_clock()),
            ),
          );

  /// 把全部 `running` 复位成 `pending`（worker 起动时：上一个进程留下的认领不可能还在跑）。
  /// 返回复位的条数。
  Future<int> resetRunning() =>
      (_db.update(_jobs)..where(
            (_) => _jobs.state.equals(EnrichmentJobState.running.dbValue),
          ))
          .write(
            LibraryEnrichmentJobsCompanion(
              state: Value<String>(EnrichmentJobState.pending.dbValue),
              claimedBy: const Value<String?>(null),
              updatedAt: Value<int>(_clock()),
            ),
          );

  /// 用户显式「重新获取」：把 `failed` 放回 `pending`（可按单元类型 / 种类收窄）。返回条数。
  Future<int> retryFailed({
    EnrichmentUnitType? unitType,
    EnrichmentJobKind? kind,
  }) =>
      (_db.update(
        _jobs,
      )..where((_) => _failedFilter(unitType: unitType, kind: kind))).write(
        LibraryEnrichmentJobsCompanion(
          state: Value<String>(EnrichmentJobState.pending.dbValue),
          lastError: const Value<String?>(null),
          updatedAt: Value<int>(_clock()),
        ),
      );

  /// 某一类的全部 `failed` 作业（签名复查用）。
  Future<List<EnrichmentJob>> failedJobs({
    required EnrichmentUnitType unitType,
    required EnrichmentJobKind kind,
  }) async {
    final List<LibraryEnrichmentJobRow> rows = await (_db.select(
      _jobs,
    )..where((_) => _failedFilter(unitType: unitType, kind: kind))).get();
    return <EnrichmentJob>[
      for (final LibraryEnrichmentJobRow row in rows)
        if (EnrichmentJob.fromRow(row) case final EnrichmentJob job) job,
    ];
  }

  /// [unit] 的 [kind] 作业（没有返回 null）。
  Future<EnrichmentJob?> jobFor(
    EnrichmentUnit unit,
    EnrichmentJobKind kind,
  ) async {
    final LibraryEnrichmentJobRow? row = await _select(unit, kind);
    return row == null ? null : EnrichmentJob.fromRow(row);
  }

  /// 等着被认领（`pending`）的作业条数，可按 [handled] 收窄。不数 `running`：那是已被
  /// 某个 worker 认领的，等它的人自己认领不到。
  Future<int> pendingCount({
    Set<(EnrichmentUnitType, EnrichmentJobKind)>? handled,
  }) async {
    Expression<bool> filter = _jobs.state.equals(
      EnrichmentJobState.pending.dbValue,
    );
    if (handled != null) {
      Expression<bool> accepted = const Constant<bool>(false);
      for (final (EnrichmentUnitType type, EnrichmentJobKind kind) in handled) {
        accepted =
            accepted |
            (_jobs.unitType.equals(type.dbValue) &
                _jobs.jobKind.equals(kind.dbValue));
      }
      filter = filter & accepted;
    }
    final Expression<int> count = _jobs.jobId.count();
    final TypedResult row =
        await (_db.selectOnly(_jobs)
              ..addColumns(<Expression<Object>>[count])
              ..where(filter))
            .getSingle();
    return row.read(count) ?? 0;
  }

  /// 删掉某一类里单元已不在库中的作业：[liveUnitsSql] 是返回该类全部现存单元 uid 的
  /// 子查询（单列）。返回删掉的条数。
  Future<int> pruneOrphans({
    required EnrichmentUnitType unitType,
    required String liveUnitsSql,
  }) => _db.customUpdate(
    'DELETE FROM library_enrichment_jobs '
    'WHERE unit_type = ? AND unit_uid NOT IN ($liveUnitsSql)',
    variables: <Variable<Object>>[Variable<String>(unitType.dbValue)],
    updates: <TableInfo<Table, Object?>>{_jobs},
    updateKind: UpdateKind.delete,
  );

  /// 作业表有任何写入时发一次（worker 据此醒来认领）。
  Stream<void> watchChanged() =>
      _db.tableUpdates(TableUpdateQuery.onTable(_jobs)).map((_) {});

  Expression<bool> _failedFilter({
    EnrichmentUnitType? unitType,
    EnrichmentJobKind? kind,
  }) {
    Expression<bool> filter = _jobs.state.equals(
      EnrichmentJobState.failed.dbValue,
    );
    if (unitType != null) {
      filter = filter & _jobs.unitType.equals(unitType.dbValue);
    }
    if (kind != null) filter = filter & _jobs.jobKind.equals(kind.dbValue);
    return filter;
  }

  Future<LibraryEnrichmentJobRow?> _select(
    EnrichmentUnit unit,
    EnrichmentJobKind kind,
  ) =>
      (_db.select(_jobs)..where(
            (_) =>
                _jobs.unitType.equals(unit.type.dbValue) &
                _jobs.unitUid.equals(unit.uid) &
                _jobs.jobKind.equals(kind.dbValue),
          ))
          .getSingleOrNull();

  Future<void> _write(int jobId, LibraryEnrichmentJobsCompanion patch) =>
      (_db.update(_jobs)..where((_) => _jobs.jobId.equals(jobId))).write(patch);
}
