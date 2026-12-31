import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

/// Deleted notes whose contents are still there: list, restore, erase.
abstract final class SrsTrashOps {
  static const String _root = '/api/admin/srs/trash';

  /// 一次最多列多少条。
  static const int maxLimit = 500;

  static const OpParam limit = OpParam.integer(
    'limit',
    min: 1,
    description:
        'How many to return, most recently deleted first. Default 50, at most '
        '$maxLimit.',
  );
  static const OpParam offset = OpParam.integer(
    'offset',
    min: 0,
    description: 'How many to skip. Default 0.',
  );
  static const OpParam all = OpParam.boolean(
    'all',
    description: 'Explicitly select every deleted note. Omit notes.',
  );
  static const OpParam notes = OpParam.stringList(
    'notes',
    description: 'Ids of deleted notes, from the list. Omit all.',
  );
  static const OpParam keptLibraries = OpParam.boolean(
    'keptLibraries',
    description:
        'Also erase them from the old libraries kept by a safe rebuild. '
        'Otherwise the result says how many of those still hold the text.',
  );
  static const OpParam confirm = OpParam.userGate(
    'confirm',
    description: 'The user confirmed erasing these notes for good.',
  );

  static const OpSpec list = OpSpec(
    id: 'srs.trash.list',
    method: 'GET',
    pattern: _root,
    summary:
        'List deleted notes that can still be restored: id, label, deck, '
        'deletion time, and until when the pictures and audio only they use '
        'are kept. The text itself does not expire.',
    params: <OpParam>[limit, offset],
  );
  static const OpSpec restore = OpSpec(
    id: 'srs.trash.restore',
    method: 'POST',
    pattern: '$_root/restore',
    summary:
        'Restore deleted notes with their cards and review history. Supply '
        'all=true or notes. Notes that are not in the list are skipped. Undo '
        'deletes them again.',
    risk: OpRisk.write,
    params: <OpParam>[all, notes],
  );
  static const OpSpec purge = OpSpec(
    id: 'srs.trash.purge',
    method: 'POST',
    pattern: '$_root/purge',
    summary:
        'Erase deleted notes for good on every synced device. Supply all=true '
        'or notes. Only notes in the list are erased; delete a note first. '
        'Past reviews stay in the statistics. Cannot be undone.',
    risk: OpRisk.irreversible,
    params: <OpParam>[all, notes, keptLibraries, confirm],
  );
}
