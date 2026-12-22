import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

/// Safe rebuild of the review library. The current library keeps working until
/// the switch, and the old one is always kept until discarded explicitly.
abstract final class SrsRebuildOps {
  static const String _root = '/api/admin/srs/rebuild';

  static const OpParam collection = OpParam.string(
    'collection',
    description: 'Id of a kept library, from the retained list of the status.',
  );
  static const OpParam requiredCollection = OpParam.string(
    'collection',
    required: true,
    description: 'Id of a kept library with revertable=true, from the status.',
  );
  static const OpParam allowMissing = OpParam.boolean(
    'allowMissing',
    description:
        'Switch although this device has content the rebuilt library lacks. '
        'Only after the user has seen the counts in found.missing; that '
        'content then exists only in the kept old library.',
  );
  static const OpParam confirm = OpParam.userGate(
    'confirm',
    description:
        'The user confirmed this in the app. Every caller must send it to '
        'delete a kept library; the other operations need it only from the AI.',
  );

  static const OpSpec status = OpSpec(
    id: 'srs.rebuild.status',
    method: 'GET',
    pattern: _root,
    summary:
        'Safe rebuild of the review library: the running task and its '
        'progress, the last result (blocked locations, media whose file is '
        'missing), a rebuilt library found from another device, and the old '
        'libraries kept on this device with their size.',
  );
  static const OpSpec start = OpSpec(
    id: 'srs.rebuild.start',
    method: 'POST',
    pattern: '$_root/start',
    summary:
        'Start or resume a safe rebuild in the background: build a clean copy '
        'of the current content, upload it to every enabled sync location, '
        'read it back, then switch. Every location must be reachable. Reviews '
        'keep working meanwhile and the old library is kept. Poll the rebuild '
        'status for progress and the result.',
    risk: OpRisk.irreversible,
    params: <OpParam>[confirm],
  );
  static const OpSpec follow = OpSpec(
    id: 'srs.rebuild.follow',
    method: 'POST',
    pattern: '$_root/follow',
    summary:
        'Switch to the rebuilt library found from another device (see found '
        'in the rebuild status), in the background. Without allowMissing it '
        'stops and reports counts when this device has content the rebuilt '
        'library lacks. The old library is kept.',
    risk: OpRisk.irreversible,
    params: <OpParam>[allowMissing, confirm],
  );
  static const OpSpec cancel = OpSpec(
    id: 'srs.rebuild.cancel',
    method: 'POST',
    pattern: '$_root/cancel',
    summary:
        'Cancel the running rebuild, or drop an unfinished one. The current '
        'library is not affected.',
    risk: OpRisk.irreversible,
    params: <OpParam>[confirm],
  );
  static const OpSpec revert = OpSpec(
    id: 'srs.rebuild.revert',
    method: 'POST',
    pattern: '$_root/revert',
    summary:
        'Go back to a kept old library. Reviews made since the switch stay '
        'in the library being left, which is kept in turn.',
    risk: OpRisk.irreversible,
    params: <OpParam>[requiredCollection, confirm],
  );
  static const OpSpec discard = OpSpec(
    id: 'srs.rebuild.discard',
    method: 'POST',
    pattern: '$_root/discard',
    summary:
        'Delete kept old libraries from this device for good. Omit collection '
        'to delete all of them. They cannot be restored afterwards.',
    risk: OpRisk.irreversible,
    params: <OpParam>[collection, confirm],
  );

  static const List<OpSpec> all = <OpSpec>[
    status,
    start,
    follow,
    cancel,
    revert,
    discard,
  ];
}
