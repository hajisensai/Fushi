/// 安全重建之后保留着的旧库（engine `srs_library_rebuild.dart`）与「彻底清除」：每个清除入口先问要不要一并清，没清就事后
/// 说明还有几份、在哪里删。删除（设置 › 存储）与换回（同步与历史）也在这里：不自动清理，都由用户确认。
library;

import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_library_rebuild.dart';
import 'package:fushi_engine/srs/srs_rebuild_service.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/srs/srs_rebuild_app.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 彻底清除之前：本机有保留着的旧库时说明那里仍有原文，让用户选「一并清除」或「只清除现在的库」。没有旧库就不问
/// （= [SrsPurgeKept.clear]：万一这之后才换了库，也一起清）；取消 = null，整个清除不做。
Future<SrsPurgeKept?> askSrsPurgeKept(
  BuildContext context,
  SrsDbStore store,
) async {
  final int kept = (await srsRebuildState(store)).retained.length;
  if (kept == 0) return SrsPurgeKept.clear;
  if (!context.mounted) return null;
  return showFushiChoiceDialog<SrsPurgeKept>(
    context: context,
    title: t.srs_purge_kept_title,
    message: t.srs_purge_kept_body(count: kept),
    icon: FushiIcons.delete,
    options: <FushiChoiceOption<SrsPurgeKept>>[
      FushiChoiceOption<SrsPurgeKept>(
        value: SrsPurgeKept.clear,
        label: t.srs_purge_kept_clear,
        subtitle: t.srs_purge_kept_clear_hint,
        icon: FushiIcons.deleteSweep,
      ),
      FushiChoiceOption<SrsPurgeKept>(
        value: SrsPurgeKept.leave,
        label: t.srs_purge_kept_leave,
        subtitle: t.srs_purge_kept_leave_hint,
        icon: FushiIcons.delete,
      ),
    ],
  );
}

/// 清除做完之后：还有 [kept] 份旧库没清就提示。
void noteSrsPurgeKept(int kept) {
  if (kept == 0) return;
  FushiToast.show(
    msg: t.srs_purge_kept_left(count: kept),
    severity: ToastSeverity.warning,
  );
}

/// 一份保留的旧库：笔记数、大约占用、什么时候换下来的。
String srsKeptLibraryText(BuildContext context, SrsRetainedLibrary r) {
  final int? at = r.at;
  return <String>[
    t.srs_rebuild_kept_notes(count: r.notes),
    '≈ ${FushiByteFormat.bytes(r.bytes)}',
    if (at != null)
      MaterialLocalizations.of(
        context,
      ).formatMediumDate(DateTime.fromMillisecondsSinceEpoch(at)),
    if (r.pending > 0) t.srs_rebuild_pending_status(count: r.pending),
  ].join(' · ');
}

/// 设置 › 存储那一行的副标题：几份、大约占多少。
String srsKeptLibrariesText(List<SrsRetainedLibrary> kept) {
  final int pending = kept.fold<int>(
    0,
    (int n, SrsRetainedLibrary r) => n + r.pending,
  );
  return <String>[
    t.srs_rebuild_kept_status(
      count: kept.length,
      size: FushiByteFormat.bytes(
        kept.fold<int>(0, (int n, SrsRetainedLibrary r) => n + r.bytes),
      ),
    ),
    if (pending > 0) t.srs_rebuild_pending_status(count: pending),
  ].join(' · ');
}

/// 设置 › 存储「删除保留的旧库」：说明占用与后果，确认后删掉全部。
Future<void> confirmAndDeleteSrsKeptLibraries(
  BuildContext context,
  SrsRebuildController controller,
  SrsRebuildState state,
) async {
  // 确认的是此刻看到的这几份：等同步锁期间换了配置或库，就一份都不删。
  final SrsRebuildTarget at = state.target;
  final List<SrsRetainedLibrary> kept = state.retained;
  final bool ok = await showFushiConfirmDialog(
    context: context,
    title: t.srs_rebuild_discard_title,
    message:
        '${srsKeptLibrariesText(kept)}\n\n${t.srs_rebuild_discard_confirm_body}',
    confirmLabel: t.srs_rebuild_discard_action,
    icon: FushiIcons.delete,
    destructive: true,
  );
  if (!ok) return;
  await _report(() async {
    final int n = await controller.discard(at, <String>[
      for (final SrsRetainedLibrary r in kept) r.collection,
    ]);
    return t.srs_rebuild_discard_done(count: n);
  });
}

/// [at] 这份库换回保留的旧库 [r]：说明后果，确认后换。
Future<void> confirmAndRevertSrsLibrary(
  BuildContext context,
  SrsRebuildController controller,
  SrsRebuildTarget at,
  SrsRetainedLibrary r,
) async {
  final bool ok = await showFushiConfirmDialog(
    context: context,
    title: t.srs_rebuild_revert,
    message: <String>[
      srsKeptLibraryText(context, r),
      t.srs_rebuild_revert_confirm_body,
      if (r.pending > 0) t.srs_rebuild_pending_revert_note,
      if (r.shared > 0) t.srs_rebuild_pending_shared(count: r.shared),
    ].join('\n\n'),
    confirmLabel: t.srs_rebuild_revert_action,
    icon: FushiIcons.restoreBackup,
  );
  if (!ok) return;
  await _report(() async {
    await controller.revert(at, r.collection, reviewed: r.review);
    return t.srs_rebuild_revert_done;
  });
  if (r.pending > 0 && context.mounted) {
    await confirmAndClearSrsPending(context, controller, (
      profile: at.profile,
      collection: r.collection,
    ));
  }
}

/// [at] 这份库里等用户决定的（在换下去的那份里彻底清除过、这里有更新的内容）：先同步一轮，照最新的条数说明清楚，确认后才清掉；
/// 确认期间又同步来新的就再问一次。同步不成什么都不清。
Future<void> confirmAndClearSrsPending(
  BuildContext context,
  SrsRebuildController controller,
  SrsRebuildTarget at,
) => _report(() async {
  String? reviewed;
  while (true) {
    try {
      return t.srs_rebuild_pending_done(
        count: await controller.clearPending(at, reviewed: reviewed),
      );
    } on SrsRebuildPending catch (e) {
      if (!context.mounted) return null;
      final bool ok = await showFushiConfirmDialog(
        context: context,
        title: t.srs_rebuild_pending_title,
        message: <String>[
          t.srs_rebuild_pending_body(count: e.pending),
          if (e.shared > 0) t.srs_rebuild_pending_shared(count: e.shared),
        ].join('\n\n'),
        confirmLabel: t.srs_rebuild_pending_action,
        icon: FushiIcons.deleteSweep,
        destructive: true,
      );
      if (!ok) return null;
      reviewed = e.review;
    }
  }
});

/// [at] 这份库里等用户决定的留着、不再提醒。
Future<void> keepSrsPending(
  SrsRebuildController controller,
  SrsRebuildTarget at,
  String reviewed,
) => _report(
  () async => t.srs_rebuild_pending_kept(
    count: await controller.keepPending(at, reviewed: reviewed),
  ),
);

/// 跑一个收尾操作并把结果告诉用户。
Future<void> _report(Future<String?> Function() body) async {
  try {
    final String? done = await body();
    if (done == null) return;
    FushiToast.show(msg: done, severity: ToastSeverity.success);
  } on SrsRebuildInProgress {
    FushiToast.show(
      msg: t.srs_rebuild_running,
      severity: ToastSeverity.warning,
    );
  } on SrsRebuildUnsynced {
    FushiToast.show(
      msg: t.srs_rebuild_pending_unsynced,
      severity: ToastSeverity.warning,
    );
  } on SrsRebuildChanged {
    FushiToast.show(
      msg: t.srs_rebuild_target_changed,
      severity: ToastSeverity.warning,
    );
  } on Exception catch (e) {
    FushiToast.show(
      msg: t.srs_rebuild_failed(error: '$e'),
      severity: ToastSeverity.error,
    );
  }
}
