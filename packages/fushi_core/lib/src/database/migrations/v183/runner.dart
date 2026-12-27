/// v183 段执行器（设计 §2.2、§2.4、§2.5）。
///
/// drift 不给迁移包事务、`user_version` 在整个 `beforeOpen` 成功后才写，所以「中途崩溃
/// 可重入」靠段账本：每段一个事务，第一条语句认领账本行，崩溃回滚时账本行随事务消失，
/// 下次开库从第一个没完成的段接着跑。
library;

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:sqlite3/common.dart' show SqliteException;

import '../../database.dart';
import '../../database_host_context.dart';
import '../../db_schema_version.dart';
import '../../drift_remote_cause.dart';
import 'i1_audiobook_identity_sql.dart';
import 'ledger.dart';
import 'managed_file_triggers.dart';
import 'segment.dart';
import 'segments.dart';

/// SQLite 主结果码 `SQLITE_BUSY`。
const int _kSqliteBusy = 5;

/// 升级前置门：还有未实现的库段（[PendingSegment]）或宿主文件步骤
/// （[V183HostStepId.implemented] 为 false）时拒绝升级真实旧库（测试上下文可放行）。
///
/// 必须在 `onUpgrade` 里**任何**迁移语句之前调用（含 182 以前的旧阶梯），库原样不动。
void checkV183Implemented(DatabaseHostContext host) {
  if (host.allowPendingV183Segments) return;
  final List<String> pending =
      host.pendingV183StepsOverride ?? pendingV183Segments();
  if (pending.isNotEmpty) throw Batch3IncompleteError(pending);
}

/// 跑 v183 台阶：`s00/ledger` → 登记表里的各段（按序）。升级前还原点已由 `onUpgrade` 开头的
/// `takePreUpgradeRestorePoint` 在旧阶梯之前拍完（每次升级都拍，不只 v183）。
Future<void> runV183Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required DatabaseHostContext host,
}) async {
  checkV183Implemented(host);
  await _runSegment(
    db: db,
    migrator: migrator,
    host: host,
    segmentId: kV183LedgerSegmentId,
    body: null,
    createLedger: true,
  );
  for (final V183Step step in kV183Steps) {
    switch (step) {
      case PendingSegment():
        // 只有测试上下文能走到这里（[checkV183Implemented] 已放行）：空操作、不记账本。
        continue;
      case DbSegment():
        await _runSegment(
          db: db,
          migrator: migrator,
          host: host,
          segmentId: step.id,
          body: step.run,
        );
      case DbSegmentGroup():
        final List<DbSegment> segments = await step.expand(
          V183SegmentContext(
            db: db,
            migrator: migrator,
            host: host,
            segmentId: step.id,
          ),
        );
        for (final DbSegment segment in segments) {
          await _runSegment(
            db: db,
            migrator: migrator,
            host: host,
            segmentId: segment.id,
            body: segment.run,
          );
        }
        // 组内各段都提交后记组 id 本身：账本口径与新装库一致（登记项 id 都在账本里，
        // 见 segments.dart 库文档）。崩在这一步之前，下次开库重新展开、组内各段按账本
        // 跳过，再补记组 id。
        await _runSegment(
          db: db,
          migrator: migrator,
          host: host,
          segmentId: step.id,
          body: null,
        );
    }
  }
}

/// 新装库（`onCreate`）：建受管文件触发器，并把全部 v183 登记项记为完成（新库没有存量
/// 可搬，段组也展开不出段；口径见 segments.dart 库文档）。
Future<void> completeV183OnCreate(FushiDatabase db, Migrator migrator) async {
  await createManagedFileTriggers(
    db,
    migrator,
    schemaVersion: kFushiDbSchemaVersion,
  );
  await createAudiobookIdentityTriggers(migrator);
  final int now = DateTime.now().millisecondsSinceEpoch;
  await db.transaction(() async {
    for (final String id in <String>[
      kV183LedgerSegmentId,
      for (final V183Step step in kV183Steps) step.id,
    ]) {
      await MigrationSegmentLedger.claim(
        db,
        id,
        MigrationSegmentKind.db,
        nowMs: now,
      );
    }
  });
}

/// 一个段 = 一个事务：第一条语句认领账本行，0 行 = 已做过、整段跳过。
Future<void> _runSegment({
  required FushiDatabase db,
  required Migrator migrator,
  required DatabaseHostContext host,
  required String segmentId,
  required Future<void> Function(V183SegmentContext ctx)? body,
  bool createLedger = false,
}) async {
  bool claimed = false;
  try {
    await db.transaction(() async {
      if (createLedger) {
        // `s00/ledger`：账本表本身（drift 的 createTable 是 CREATE TABLE IF NOT EXISTS）。
        await migrator.createTable(db.schemaMigrationSegments);
      }
      claimed = await MigrationSegmentLedger.claim(
        db,
        segmentId,
        MigrationSegmentKind.db,
      );
      if (!claimed) return;
      final V183SegmentContext ctx = V183SegmentContext(
        db: db,
        migrator: migrator,
        host: host,
        segmentId: segmentId,
      );
      if (body != null) await body(ctx);
      if (ctx.detail.isNotEmpty) {
        await MigrationSegmentLedger.writeDetail(
          db,
          segmentId,
          jsonEncode(ctx.detail),
        );
      }
      host.faults?.reached(MigrationFaultPoint.beforeSegmentCommit, segmentId);
    });
  } on Object catch (error) {
    if (_isSqliteBusy(error)) throw V183UpgradeBusyException(segmentId);
    rethrow;
  }
  if (claimed) {
    host.faults?.reached(MigrationFaultPoint.afterSegmentCommit, segmentId);
  }
}

bool _isSqliteBusy(Object error) {
  final Object cause = driftRemoteRootCause(error);
  return cause is SqliteException && (cause.resultCode & 0xff) == _kSqliteBusy;
}
