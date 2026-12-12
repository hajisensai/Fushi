/// 组合设置（拍板台 design-combo-node-split，设计 `docs/specs/2026-11-23-combo-settings-tree-design.md`
/// §5）的操作声明：读组合 / 作品的逐项继承状态与生效值，拆 / 恢复单个节点。实现在 app
/// `fushi/lib/src/ops/ctl_profile_combo_routes.dart`（`bind`，与组合编辑页 / 作品「作品配置」同一组
/// `ProfileViewModel` 方法），CLI 命令在 `commands/combo_commands.dart`，都引用这里的同一个对象。
///
/// 写操作（拆 / 恢复）都可撤销：执行前抓整份拆分快照，撤销时整份换回（恢复继承丢掉的单独设置值
/// 也回得来）。复习库归属（拆成独立复习库 / 合并进共享库）不在这里：独立库只能经合并回到共享，
/// 合并要逐条裁决冲突，留在组合编辑页由用户亲手做。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class ProfileComboOps {
  /// 组合（Profile）路由根，与 `profile` 命令组的旧路由同根。
  static const String profilesRoot = '/api/admin/profiles';

  /// 作品路由根（作品层的组合挂在作品上，不属于任何一份 Profile）。
  static const String worksRoot = '/api/admin/works';

  static const OpParam profileId = OpParam.string(
    'id',
    description: 'Profile (combo) id, see `profile ls`.',
    required: true,
    inPath: true,
  );

  static const OpParam node = OpParam.string(
    'node',
    description:
        'Settings-tree node id: a leaf (e.g. `mining.deck`) or a group '
        '(splits / restores every leaf under it), see `combo show`. The '
        'review-library node `srs.library` is not changed here.',
    required: true,
  );

  static const OpParam book = OpParam.entityRef(
    'book',
    description:
        'Work key: the book key / subtitle-book uid / video uid the reader '
        'opens it with (`library ls` keys without the kind prefix).',
    required: true,
    inPath: true,
  );

  static const OpSpec show = OpSpec(
    id: 'profile.combo.show',
    method: 'GET',
    pattern: '$profilesRoot/:id/combo',
    summary:
        'One combo’s settings tree: for every node whether it is inherited from '
        'the default combo or set separately here, whether it can be set '
        'separately, and its effective values.',
    params: <OpParam>[profileId],
  );

  static const OpSpec split = OpSpec(
    id: 'profile.combo.split',
    method: 'POST',
    pattern: '$profilesRoot/:id/combo/split',
    summary:
        'Set a node separately on a (non-default) combo, copying the values in '
        'effect now; later changes to those settings only affect this combo '
        '(like "Set separately" in the combo editor).',
    risk: OpRisk.write,
    params: <OpParam>[profileId, node],
  );

  static const OpSpec restore = OpSpec(
    id: 'profile.combo.restore',
    method: 'POST',
    pattern: '$profilesRoot/:id/combo/restore',
    summary:
        'Make a node inherit from the default combo again on a (non-default) '
        'combo, dropping its separate values (like "Restore inheritance"). '
        'Undo puts the separate values back.',
    risk: OpRisk.write,
    params: <OpParam>[profileId, node],
  );

  static const OpSpec workShow = OpSpec(
    id: 'profile.work-combo.show',
    method: 'GET',
    pattern: '$worksRoot/:book/combo',
    summary:
        'Effective settings of one work: every settings-tree leaf with its '
        'value and the layer / combo it comes from (work → media type → '
        'language → default), splits ignored at their layer, and whether the '
        'work can be edited directly (work-only combo).',
    params: <OpParam>[book],
  );

  static const OpSpec workSplit = OpSpec(
    id: 'profile.work-combo.split',
    method: 'POST',
    pattern: '$worksRoot/:book/combo/split',
    summary:
        'Set a node separately for this work only (creates the work-only combo '
        'on first use, copying the values in effect for the work now). Refused '
        'when the work is bound to a shared combo.',
    risk: OpRisk.write,
    params: <OpParam>[book, node],
  );

  static const OpSpec workRestore = OpSpec(
    id: 'profile.work-combo.restore',
    method: 'POST',
    pattern: '$worksRoot/:book/combo/restore',
    summary:
        'Make a node of this work inherit again (drops the work-only combo when '
        'nothing is set separately any more). Undo puts it back.',
    risk: OpRisk.write,
    params: <OpParam>[book, node],
  );
}
