import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

/// Pending note deletions only. Field choices and held deletions have separate semantics.
abstract final class SrsPendingOps {
  static const OpParam decision = OpParam.string(
    'decision',
    required: true,
    enumValues: <String>['keep', 'delete'],
    description: 'Keep restores the notes. Delete confirms the deletion.',
  );
  static const OpParam all = OpParam.boolean(
    'all',
    description: 'Explicitly select all pending note deletions. Omit notes.',
  );
  static const OpParam notes = OpParam.stringList(
    'notes',
    description: 'Selected pending note IDs. Omit all.',
  );
  static const OpSpec resolve = OpSpec(
    id: 'srs.conflict.pending.resolve',
    method: 'POST',
    pattern: '/api/admin/srs/conflicts/pending/resolve',
    summary:
        'Resolve pendingNotes with reason=delete. Supply all=true or notes. '
        'Already resolved notes and field conflicts are skipped. Undo applies '
        'the opposite visibility without reopening the conflict.',
    risk: OpRisk.write,
    params: <OpParam>[decision, all, notes],
  );
}
