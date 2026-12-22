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
  static const OpParam current = OpParam.string(
    'collection',
    required: true,
    description:
        'Id of the current library (collection of the status). Refused with '
        '409 when it is not the current one.',
  );
  static const OpParam pendingReview = OpParam.string(
    'review',
    description:
        'review next to the pending count of that library, after the user has '
        'seen it: items purged in another copy of the library that have newer '
        'contents in this one. Valid only for exactly what was shown.',
  );
  static const OpParam keep = OpParam.boolean(
    'keep',
    description:
        'Keep the pending items instead of clearing them, and stop asking.',
  );
  static const OpParam found = OpParam.string(
    'collection',
    required: true,
    description:
        'Id of the rebuilt library the user looked at (found.collection of '
        'the status). Refused with 409 when another one was found meanwhile.',
  );
  static const OpParam review = OpParam.string(
    'review',
    description:
        'found.review of the status, after the user has seen found.missing '
        '(content that then exists only in the kept old library) and '
        'found.untrusted (devices this library does not trust). Valid only '
        'for exactly what was shown.',
  );
  static const OpParam confirm = OpParam.userGate(
    'confirm',
    description:
        'The user confirmed this in the app. Every caller must send it to '
        'delete a kept library or decide on pending items; the other operations need it only from the AI.',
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
        'in the rebuild status), in the background. Without review it '
        'stops and reports when this device has content the rebuilt library '
        'lacks, or when a device this library does not trust wrote in it. '
        'The old library is kept.',
    risk: OpRisk.irreversible,
    params: <OpParam>[found, review, confirm],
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
        'in the library being left, which is kept in turn. When that library '
        'has pending items (see the status) review is needed too (nothing is '
        'cleared by going back; clear them afterwards); without it '
        'this is refused with 409.',
    risk: OpRisk.irreversible,
    params: <OpParam>[requiredCollection, pendingReview, confirm],
  );
  static const OpSpec clear = OpSpec(
    id: 'srs.rebuild.clear',
    method: 'POST',
    pattern: '$_root/clear',
    summary:
        'Clear the pending items of the current library (see pending in the '
        'status): they were purged in the library this device came back from, '
        'but have newer contents here. The library is synced with every '
        'enabled location first and nothing is cleared when that fails. '
        'Without review, or when the contents changed, it answers with '
        'pending and review for the user to look at; repeat with that review. '
        'Clearing also removes them on the other devices using this library '
        'and cannot be undone. A kept library is not cleared in place: go '
        'back to it first. shared is how many of the pending items are now '
        'the same note as one that is still valid: clearing changes that note '
        'too (what cannot be told apart is replaced by the version of the '
        'library that purged it, or removed when that has none); tell the user.',
    risk: OpRisk.irreversible,
    params: <OpParam>[current, pendingReview, keep, confirm],
  );
  static const OpSpec discard = OpSpec(
    id: 'srs.rebuild.discard',
    method: 'POST',
    pattern: '$_root/discard',
    summary:
        'Delete kept old libraries from this device for good. Omit collection '
        'to delete all of them. They cannot be restored afterwards, and this '
        'device can never switch again to a rebuilt library it went back from.',
    risk: OpRisk.irreversible,
    params: <OpParam>[collection, confirm],
  );

  static const List<OpSpec> all = <OpSpec>[
    status,
    start,
    follow,
    cancel,
    revert,
    clear,
    discard,
  ];
}
