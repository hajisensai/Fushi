import 'dart:async';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/ops/op_describe_kit.dart';

/// 只用于正向路径也完全在主库内的操作。旧值与写入持同一写锁，避免把
/// 捕获后、正向写入前的手动编辑当成原始值丢掉。
OpUndoAroundRun captureDatabaseWrites(OpDescribeKit kit) =>
    (Future<Object?> Function() run, Map<String, Object?> before) =>
        kit.context.appModel.database.writeLockedTransaction(run);

/// 主库撤销的唯一事务边界。回调只碰传入的数据库，先比较本次操作拥有的字段，
/// 然后更新这些字段。即便回调在最后一步才发现冲突，也回滚先前的写入。
/// 刷新界面、写回外部服务等工作放在 [afterCommit]，避免在事务里等待其他后端。
ConditionalRestore databaseRestore(
  OpDescribeKit kit,
  Future<OpUndoOutcome> Function(
    FushiDatabase db,
    Map<String, Object?> payload,
    Set<String> ownedFields,
  )
  restore, {
  FutureOr<void> Function(Map<String, Object?> payload)? afterCommit,
}) => ConditionalRestore((
  Map<String, Object?> payload,
  Set<String> fields,
) async {
  final FushiDatabase db = kit.context.appModel.database;
  final OpUndoOutcome result;
  try {
    result = await db.writeLockedTransaction(() async {
      final OpUndoOutcome outcome = await restore(db, payload, fields);
      if (outcome.status == OpUndoStatus.failed ||
          outcome.status == OpUndoStatus.superseded) {
        throw _RollbackRestore(outcome);
      }
      return outcome;
    });
  } on _RollbackRestore catch (rollback) {
    return rollback.outcome;
  }
  await afterCommit?.call(payload);
  return result;
});

final class _RollbackRestore implements Exception {
  const _RollbackRestore(this.outcome);
  final OpUndoOutcome outcome;
}
