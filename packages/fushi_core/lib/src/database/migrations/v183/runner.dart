/// v183 段执行器（设计 §2.2、§2.4、§2.5）。
///
/// drift 不给迁移包事务、`user_version` 在整个 `beforeOpen` 成功后才写，所以「中途崩溃
/// 可重入」靠段账本：每段一个事务，第一条语句认领账本行，崩溃回滚时账本行随事务消失，
/// 下次开库从第一个没完成的段接着跑。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
// drift/remote.dart 标了 experimental；后台 isolate 连接上迁移语句的错误只以
// DriftRemoteException 送回，还原 SQLITE_BUSY 要靠它（同 database.dart）。
// ignore: experimental_member_use
import 'package:drift/remote.dart' show DriftRemoteException;
import 'package:sqlite3/common.dart' show SqliteException;

import '../../database.dart';
import '../../database_host_context.dart';
import '../../db_disk_space.dart';
import 'ledger.dart';
import 'managed_file_triggers.dart';
import 'segment.dart';
import 'segments.dart';

/// 升级前快照文件名后缀：`fushi.db` → `fushi.db.pre-v183`（设计 §2.4）。保留到下一个
/// 正式版，由那一版的启动步骤删除。
const String kV183SnapshotSuffix = '.pre-v183';

/// SQLite 主结果码 `SQLITE_BUSY`。
const int _kSqliteBusy = 5;

/// 升级前置门：还有 [PendingSegment] 时拒绝升级真实旧库（测试上下文可放行）。
///
/// 必须在 `onUpgrade` 里**任何**迁移语句之前调用（含 182 以前的旧阶梯），库原样不动。
void checkV183Implemented(DatabaseHostContext host) {
  if (host.allowPendingV183Segments) return;
  final List<String> pending = pendingV183Segments();
  if (pending.isNotEmpty) throw Batch3IncompleteError(pending);
}

/// 跑 v183 台阶：快照 → `s00/ledger` → 登记表里的各段（按序）。
///
/// [dbFilePath] 是库文件路径（按文件开的库）；内存库为 null，不做快照。
Future<void> runV183Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required DatabaseHostContext host,
  required String? dbFilePath,
}) async {
  checkV183Implemented(host);
  if (host.snapshotBeforeV183 && dbFilePath != null) {
    await _snapshotBeforeV183(db, dbFilePath);
  }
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
    }
  }
}

/// 新装库（`onCreate`）：建受管文件触发器，并把全部 v183 段记为完成（新库没有存量可搬）。
Future<void> completeV183OnCreate(FushiDatabase db, Migrator migrator) async {
  await createManagedFileTriggers(db, migrator);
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
  final Object cause = error is DriftRemoteException
      ? error.remoteCause
      : error;
  return cause is SqliteException && (cause.resultCode & 0xff) == _kSqliteBusy;
}

/// `VACUUM INTO '<库>.pre-v183'`：先写暂存件、成功后改名，所以「快照已存在」只可能是
/// 完整的快照——上次升级中途崩溃时它是 182 形态的唯一可信副本，不重做。写失败且卷已满
/// 抛 [V183SnapshotNoSpaceException]（拒绝升级，不跳过快照）。
Future<void> _snapshotBeforeV183(FushiDatabase db, String dbFilePath) async {
  final String snapshotPath = '$dbFilePath$kV183SnapshotSuffix';
  if (File(snapshotPath).existsSync()) return;
  final File staging = File('$snapshotPath.tmp');
  if (staging.existsSync()) staging.deleteSync();
  try {
    await db.customStatement(
      "VACUUM INTO '${staging.path.replaceAll("'", "''")}'",
    );
  } on Object {
    if (staging.existsSync()) staging.deleteSync();
    if (dbVolumeIsOutOfSpace(File(dbFilePath).parent.path)) {
      throw V183SnapshotNoSpaceException(snapshotPath);
    }
    rethrow;
  }
  staging.renameSync(snapshotPath);
}
