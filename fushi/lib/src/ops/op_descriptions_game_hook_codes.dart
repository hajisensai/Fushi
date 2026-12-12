import 'package:fushi_cli/fushi_cli.dart';

import 'package:fushi/src/mining/galgame_hook_code_profile.dart';
import 'package:fushi/src/ops/ctl_game_hook_code_routes.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

/// Galgame Hook Code 配置导入 / 导出的操作描述；路由见 `ctl_game_hook_code_routes.dart`。
///
/// - 导入 = 整份替换：执行前给整份内容拍快照，撤销时内容还是导入后的样子（指纹相同）才
///   写回，之后被改过（手动加 / 删 Hook Code、再导入）报 superseded；
/// - 导出写用户磁盘（`overwrite` 覆盖已有文件），irreversible。
List<OpDescription> describeGameHookCodeOps(OpDescribeKit kit) {
  final GameHookCodeCtlDeps deps = gameHookCodeCtlDeps(kit.context);
  return <OpDescription>[
    OpDescription(
      id: 'game.hook-codes.list',
      method: 'GET',
      pattern: kGameHookCodeCtlRoot,
      summary:
          'Saved LunaHook hook codes (per game exe / module SHA-256, codepage, '
          'label) used to pick the text thread automatically.',
    ),
    OpDescription(
      id: 'game.hook-codes.export',
      method: 'POST',
      pattern: '$kGameHookCodeCtlRoot/export',
      summary:
          'Write the saved hook codes to a .tsv file (like "Export hook codes" '
          'on the text hook page). An existing file is only replaced with '
          'overwrite.',
      risk: OpRisk.irreversible,
      params: const <OpParam>[
        OpParam.string(
          'path',
          description: 'Absolute output .tsv path.',
          required: true,
        ),
        OpParam.userGate(
          'overwrite',
          description: 'User agreed to replace the existing file.',
        ),
      ],
    ),
    OpDescription(
      id: 'game.hook-codes.import',
      method: 'POST',
      pattern: '$kGameHookCodeCtlRoot/import',
      summary:
          'Replace the saved hook codes with a .tsv file (like "Import hook '
          'codes"; not merged). Undo restores the previous list.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.string(
          'path',
          description: 'Absolute .tsv path.',
          required: true,
        ),
      ],
      undo: opCustomUndo(
        ownedFields: const <String>{'profiles'},
        payloadOf:
            (CtlCall call, Map<String, Object?> before, Object? result) =>
                <String, Object?>{
                  if (result is Map) 'before': hookCodeBeforeImport(result),
                  if (result is Map) 'revision': result['revision'],
                  if (result is Map) 'path': result['path'],
                },
        describe: (Map<String, Object?> p) => 'hook codes from ${p['path']}',
        restore: ConditionalRestore((
          Map<String, Object?> payload,
          Set<String> fields,
        ) async {
          final Object? before = payload['before'];
          final Object? revision = payload['revision'];
          if (!fields.contains('profiles') ||
              before is! String ||
              revision is! String) {
            return const OpUndoOutcome.failed('撤销载荷里没有导入前的配置或导入指纹');
          }
          final LunaHookCodeProfileStore store = await deps.store();
          return await store.restoreIfCurrent(revision, before)
              ? const OpUndoOutcome.done()
              : const OpUndoOutcome.superseded('导入之后 Hook Code 配置又被改过，没有覆盖');
        }),
      ),
    ),
  ];
}
