import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

/// 把写入版本和调用绑定，载荷不含偏好原文（可能有凭据）。
OpUndoAroundRun capturePreferenceWrites(
  OpDescribeKit kit, {
  void Function(Map<String, Object?> before, Object? result)? record,
}) => (Future<Object?> Function() run, Map<String, Object?> before) async {
  final Map<String, int?> versions = <String, int?>{};
  final Object? result = await kit.context.appModel.database
      .capturePreferenceVersions(() async {
        final Object? written = await run();
        record?.call(before, written);
        return written;
      }, versions);
  before['prefVersions'] = versions;
  return result;
};

/// 共享行才能用 [mergeFields]，且 [restore] 必须在版本已核实的当前行上比对、
/// 合并实际改动的字段。
ConditionalRestore preferenceRestore(
  OpDescribeKit kit,
  Future<OpUndoOutcome> Function(
    Map<String, Object?> payload,
    Set<String> ownedFields,
  )
  restore, {
  bool mergeFields = false,
}) => ConditionalRestore((
  Map<String, Object?> payload,
  Set<String> fields,
) async {
  final Object? raw = payload['prefVersions'];
  if (raw is! Map || raw.isEmpty) {
    return const OpUndoOutcome.superseded();
  }
  try {
    return await kit.context.appModel.database.restorePreferenceVersions(
          raw.cast<String, int?>(),
          () async {
            final OpUndoOutcome result = await restore(payload, fields);
            if (result.status != OpUndoStatus.done) {
              throw _PreferenceRollback(result);
            }
            return result;
          },
          mergeFields: mergeFields,
        ) ??
        const OpUndoOutcome.superseded();
  } on _PreferenceRollback catch (rollback) {
    return rollback.outcome;
  }
});

final class _PreferenceRollback implements Exception {
  const _PreferenceRollback(this.outcome);
  final OpUndoOutcome outcome;
}
