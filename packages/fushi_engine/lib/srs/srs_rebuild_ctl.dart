/// 复习库安全重建的控制通道操作（`SrsRebuildOps`）：app 与无头服务端同一份，真正做事的是宿主给的 [SrsRebuildService]。
///
/// 重建 / 跟过去在后台跑，命令立刻返回，进度与结果由 `srs.rebuild.status` 读。
library;

import 'dart:async';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/srs/srs_ctl_ops.dart';
import 'package:fushi_engine/srs/srs_ctl_routes.dart';
import 'package:fushi_engine/srs/srs_library_rebuild.dart';
import 'package:fushi_engine/srs/srs_rebuild_service.dart';

Iterable<FushiOp> srsRebuildOps(
  SrsCtlHost host, {
  required String idPrefix,
  required List<OpParam> scopeParams,
  OpAvailability Function()? availability,
}) {
  FushiOp bind(
    OpSpec spec,
    Future<Object?> Function(
      OpArgs args,
      SrsCtlTarget target,
      SrsRebuildService service,
    )
    body,
  ) => srsScopedSpec(spec, idPrefix, scopeParams).bind(
    availability: availability,
    gates: <OpParam, OpGateRule>{
      if (spec.params.contains(SrsRebuildOps.confirm))
        SrsRebuildOps.confirm: OpGateRule(
          // 用户自己发起的重建 / 切换就是用户的意图，旧库都还在；删旧库收不回来，谁发起都要明说。
          modelOnly: !spec.irreversibleDelete,
          refusal: () => const CtlFailure.rejected(
            'confirmation_required: the user has to confirm this (confirm: true)',
          ),
        ),
    },
    handler: (OpArgs args) async {
      final SrsCtlTarget target = await srsCtlOpen(host, args);
      final SrsRebuildService? service = host.rebuild?.call(target);
      if (service == null) {
        throw const CtlFailure.rejected(
          'the review library cannot be rebuilt here',
        );
      }
      try {
        return await body(args, target, service);
      } on SrsRebuildInProgress catch (e) {
        throw CtlFailure.conflict('$e');
      } on SrsRebuildChanged catch (e) {
        throw CtlFailure.conflict('$e');
      } on SrsRebuildUnsynced catch (e) {
        throw CtlFailure.conflict('$e');
      } on SrsRebuildNothingFound catch (e) {
        throw CtlFailure.notFound('$e');
      }
    },
  );

  /// 点名的旧库不在（或换不回去）= 404，不落成内核的原文错误。
  Future<void> requireKept(
    SrsCtlTarget target,
    String collection, {
    bool revertable = false,
  }) async {
    final SrsRebuildState s = await srsRebuildState(target.store);
    if (!s.retained.any(
      (SrsRetainedLibrary r) =>
          r.collection == collection && (!revertable || r.revertable),
    )) {
      throw CtlFailure.notFound('no such kept library: $collection');
    }
  }

  return <FushiOp>[
    bind(
      SrsRebuildOps.status,
      (OpArgs _, SrsCtlTarget target, SrsRebuildService s) =>
          s.statusJson(target.store),
    ),
    bind(SrsRebuildOps.start, (
      OpArgs _,
      SrsCtlTarget target,
      SrsRebuildService s,
    ) async {
      unawaited(s.start(srsRebuildTargetOf(target.store)));
      return s.job.toJson();
    }),
    bind(SrsRebuildOps.follow, (
      OpArgs args,
      SrsCtlTarget target,
      SrsRebuildService s,
    ) async {
      unawaited(
        s.follow(
          srsRebuildTargetOf(target.store),
          args.requiredText(SrsRebuildOps.found),
          reviewed: args.text(SrsRebuildOps.review),
        ),
      );
      return s.job.toJson();
    }),
    bind(SrsRebuildOps.cancel, (
      OpArgs _,
      SrsCtlTarget target,
      SrsRebuildService s,
    ) async {
      await s.cancel(srsRebuildTargetOf(target.store));
      return s.statusJson(target.store);
    }),
    bind(SrsRebuildOps.revert, (
      OpArgs args,
      SrsCtlTarget target,
      SrsRebuildService s,
    ) async {
      final String id = args.requiredText(SrsRebuildOps.requiredCollection);
      await requireKept(target, id, revertable: true);
      await s.revert(
        srsRebuildTargetOf(target.store),
        id,
        reviewed: args.text(SrsRebuildOps.pendingReview),
      );
      return s.statusJson(target.store);
    }),
    bind(SrsRebuildOps.clear, (
      OpArgs args,
      SrsCtlTarget target,
      SrsRebuildService s,
    ) async {
      final SrsRebuildTarget at = srsRebuildTargetOf(target.store);
      if (args.requiredText(SrsRebuildOps.current) != at.collection) {
        throw const SrsRebuildChanged();
      }
      final String? review = args.text(SrsRebuildOps.pendingReview);
      try {
        if (args.boolean(SrsRebuildOps.keep) == true) {
          return <String, Object?>{
            'kept': await s.keepPending(at, reviewed: review ?? ''),
          };
        }
        return <String, Object?>{
          'cleared': await s.clearPending(at, reviewed: review),
        };
      } on SrsRebuildPending catch (e) {
        // 要先给用户看：什么都没改，带着这个 review 再来。
        return <String, Object?>{
          'pending': e.pending,
          if (e.shared > 0) 'shared': e.shared,
          'review': e.review,
        };
      }
    }),
    bind(SrsRebuildOps.discard, (
      OpArgs args,
      SrsCtlTarget target,
      SrsRebuildService s,
    ) async {
      final String? id = args.text(SrsRebuildOps.collection);
      if (id != null) await requireKept(target, id);
      // 「全部」= 收到请求这一刻保留着的那些：等同步锁期间又多出来的不算。
      final SrsRebuildState now = await srsRebuildState(target.store);
      return <String, Object?>{
        'discarded': await s.discard(now.target, <String>[
          if (id != null)
            id
          else
            for (final SrsRetainedLibrary r in now.retained) r.collection,
        ]),
      };
    }),
  ];
}
