/// 自定义撤销的通用件：各域的操作描述（app 的 `op_descriptions_<域>.dart`、engine 里
/// app 与无头服务端共用的域）拼 [OpUndo] 时用同一份。纯 Dart，不懂任何域语义。
library;

import 'package:fushi_cli/src/ctl_routes.dart';
import 'package:fushi_cli/src/ops/fushi_op.dart';

/// [OpUndo.affectedFields] 的常用形态：凭据里 [changed] 为真才拥有 [fields]，否则是空集
/// （= 这次什么都没改）。
///
/// 「什么都没改」只能这样声明，不在 `restore` 里写 `if (payload['x'] == null) return
/// done`：空集由 [OpUndo.revert] 统一判——记账时冻结了字段范围的记录回 `done`，升级前
/// 没有范围键的旧记录回 `superseded`（那一代的载荷形状可能不同，读不出 `x` 不等于没
/// 改过）。守卫 `fushi/test/ops/op_undo_legacy_payload_test.dart` 逐操作查。
Set<String> Function(Map<String, Object?> payload) opUndoFieldsWhen(
  bool Function(Map<String, Object?> payload) changed,
  Set<String> fields,
) =>
    (Map<String, Object?> payload) =>
        changed(payload) ? fields : const <String>{};

/// 自定义撤销：[capture]（可空）抓前态，[payloadOf] 用前态 + 结果拼载荷，
/// [restore] 由后端在写入边界比较并还原。
OpUndo opCustomUndo({
  Future<Map<String, Object?>> Function(CtlCall call)? capture,
  required Map<String, Object?> Function(
    CtlCall call,
    Map<String, Object?> before,
    Object? result,
  )
  payloadOf,
  OpUndoAroundRun? aroundRun,
  required Set<String> ownedFields,
  Set<String> Function(Map<String, Object?> payload)? affectedFields,
  required ConditionalRestore restore,
  String? Function(Map<String, Object?> payload)? describe,
}) => OpUndo(
  capture: capture,
  aroundRun: aroundRun,
  record: (CtlCall call, Map<String, Object?> before, Object? result) {
    final Map<String, Object?> payload = payloadOf(call, before, result);
    return OpUndoRecord(payload: payload, after: describe?.call(payload));
  },
  ownedFields: ownedFields,
  affectedFields: affectedFields,
  restore: restore,
);

/// 字符串列表（JSON 往返后的 `List<dynamic>` 也认）。
List<String> opUndoStrings(Object? raw) => <String>[
  if (raw is List)
    for (final Object? item in raw)
      if (item != null) '$item',
];
