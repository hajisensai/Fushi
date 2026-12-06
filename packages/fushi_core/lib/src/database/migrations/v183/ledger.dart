/// v183 段账本的读写口（设计 §2.2）：库段与宿主文件步骤共用一张表
/// `schema_migration_segments`，只经这里写。
library;

import 'package:drift/drift.dart';

import '../../database.dart';

/// 第 3 批的 schema 台阶。若合入前又发了改 schema 的热修版，只改这里与
/// `kFushiDbSchemaVersion`；段 id 与版本号无关，段代码不用动（设计 §2.1）。
const int kBatch3SchemaVersion = 183;

/// 账本行的种类。
enum MigrationSegmentKind {
  /// 台阶内的库段（`onUpgrade` 里跑）。
  db('db'),

  /// 开库后的宿主文件步骤（启动任务表跑）。
  host('host');

  const MigrationSegmentKind(this.sqlValue);

  /// 落库值。
  final String sqlValue;
}

/// 段账本（见库文档）。
abstract final class MigrationSegmentLedger {
  /// 在**当前事务里**认领 [segmentId]：`INSERT OR IGNORE` 本段的账本行。
  ///
  /// 返回 true = 本进程拿到写锁、本段没做过（账本行随本事务提交 / 回滚）；false = 已有
  /// 已提交的账本行（只可能是做完了的），调用方整段跳过。「查是否做过」与「拿写锁」是
  /// 同一条写语句，避免 deferred 事务「先读后写」在两个进程同时升级时的锁升级冲突。
  ///
  /// 必须在 `transaction` 里、作为第一条语句调用。
  static Future<bool> claim(
    FushiDatabase db,
    String segmentId,
    MigrationSegmentKind kind, {
    int? nowMs,
  }) async {
    final int changed = await db.customUpdate(
      'INSERT OR IGNORE INTO schema_migration_segments '
      '(segment_id, schema_version, kind, completed_at) VALUES (?, ?, ?, ?)',
      variables: <Variable<Object>>[
        Variable<String>(segmentId),
        const Variable<int>(kBatch3SchemaVersion),
        Variable<String>(kind.sqlValue),
        Variable<int>(nowMs ?? DateTime.now().millisecondsSinceEpoch),
      ],
      updates: <TableInfo<Table, Object?>>{db.schemaMigrationSegments},
      updateKind: UpdateKind.insert,
    );
    return changed == 1;
  }

  /// 给本事务认领的 [segmentId] 写诊断计数（只写不读）。
  static Future<void> writeDetail(
    FushiDatabase db,
    String segmentId,
    String detailJson,
  ) async {
    await db.customUpdate(
      'UPDATE schema_migration_segments SET detail_json = ? '
      'WHERE segment_id = ?',
      variables: <Variable<Object>>[
        Variable<String>(detailJson),
        Variable<String>(segmentId),
      ],
      updates: <TableInfo<Table, Object?>>{db.schemaMigrationSegments},
      updateKind: UpdateKind.update,
    );
  }

  /// [segmentId] 是否已有账本行（只读诊断；认领一律走 [claim]）。
  static Future<bool> isRecorded(FushiDatabase db, String segmentId) async {
    final QueryRow? row = await db
        .customSelect(
          'SELECT 1 AS one FROM schema_migration_segments WHERE segment_id = ?',
          variables: <Variable<Object>>[Variable<String>(segmentId)],
          readsFrom: <ResultSetImplementation<HasResultSet, Object?>>{
            db.schemaMigrationSegments,
          },
        )
        .getSingleOrNull();
    return row != null;
  }
}
