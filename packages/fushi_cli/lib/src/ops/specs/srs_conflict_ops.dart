import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

/// Sync conflicts that need a decision (the conflict center), except pending
/// note deletions (`SrsPendingOps`).
abstract final class SrsConflictOps {
  static const String _root = '/api/admin/srs/conflicts';

  static const OpParam id = OpParam.string(
    'id',
    description: 'Held conflict id (held[].id of the conflict center).',
    required: true,
    inPath: true,
  );
  static const OpParam confirm = OpParam.userGate(
    'confirm',
    description: 'User confirmed discarding the other device\'s deletion.',
  );
  static const OpParam kind = OpParam.string(
    'kind',
    description: 'Entity kind (fields[].kind).',
    required: true,
    enumValues: <String>['profile', 'deck', 'notetype', 'note', 'card'],
  );
  static const OpParam entity = OpParam.string(
    'entity',
    description: 'Entity id (fields[].entity).',
    required: true,
  );
  static const OpParam key = OpParam.string(
    'key',
    description: 'Field key (fields[].key).',
    required: true,
  );
  static const OpParam keep = OpParam.string(
    'keep',
    description: 'current or replaced.',
    required: true,
    enumValues: <String>['current', 'replaced'],
  );

  static const OpSpec heldDelete = OpSpec(
    id: 'srs.conflict.held.delete',
    method: 'POST',
    pattern: '$_root/held/:id/delete',
    summary:
        'Resolve a held deletion in favour of deleting (the item becomes a '
        'tombstone, its content and review history stay in the log). Undo '
        'revives it.',
    risk: OpRisk.write,
    params: <OpParam>[id],
  );
  static const OpSpec heldKeep = OpSpec(
    id: 'srs.conflict.held.keep',
    method: 'POST',
    pattern: '$_root/held/:id/keep',
    summary:
        'Resolve a held deletion by keeping the item: the other device\'s '
        'deletion is discarded on all devices and the conflict cannot be '
        'reopened.',
    risk: OpRisk.irreversible,
    params: <OpParam>[id, confirm],
  );
  static const OpSpec fieldResolve = OpSpec(
    id: 'srs.conflict.field.resolve',
    method: 'POST',
    pattern: '$_root/fields/resolve',
    summary:
        'Resolve an overwritten flag / setting value (fields[] of the conflict '
        'center): keep=current confirms the value in effect, keep=replaced '
        'restores the overwritten one. Undo writes the previous value back.',
    risk: OpRisk.write,
    params: <OpParam>[kind, entity, key, keep],
  );
}

/// Likely duplicate notes (duplicates[] of the conflict center).
abstract final class SrsDuplicateOps {
  static const String _root = '/api/admin/srs/duplicates';

  static const OpParam keep = OpParam.string(
    'keep',
    description: 'Note id to keep (duplicates[].notes[0] is suggested).',
    required: true,
  );
  static const OpParam absorb = OpParam.stringList(
    'absorb',
    description: 'Note ids merged into keep.',
    required: true,
  );
  static const OpParam notes = OpParam.stringList(
    'notes',
    description: 'Two or more note ids from one duplicates[] group.',
    required: true,
  );

  static const OpSpec merge = OpSpec(
    id: 'srs.duplicates.merge',
    method: 'POST',
    pattern: '$_root/merge',
    summary:
        'Merge duplicate notes (same note type): absorbed notes\' review '
        'history joins the kept note\'s matching cards, empty fields are '
        'filled, tags are united, absorbed notes are deleted. Undo splits '
        'them again.',
    risk: OpRisk.write,
    params: <OpParam>[keep, absorb],
  );
  static const OpSpec dismiss = OpSpec(
    id: 'srs.duplicates.dismiss',
    method: 'POST',
    pattern: '$_root/dismiss',
    summary:
        'Mark notes as "not duplicates" so the merge suggestion stops '
        'appearing (syncs to all devices). Undo brings the suggestion back.',
    risk: OpRisk.write,
    params: <OpParam>[notes],
  );
}
