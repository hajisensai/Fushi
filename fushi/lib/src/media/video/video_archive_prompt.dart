import 'package:material_ui/material_ui.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/sync/deletion_disclosure.dart'
    show DeleteConfirmCheckboxRow;
import 'package:fushi/src/sync/deletion_propagation_availability.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 视频归档 / 取消归档的确认框（拍板台 design-video-archive-sync-ask1，选 a）：归档标记默认
/// 只在本机，框里一个「同步到其他设备」勾选，每次都从未勾开始、不记住上次的选择。
///
/// 结构与设计系统无关：框体与勾选行都是公共组件（[showFushiConfirmDialog] /
/// [DeleteConfirmCheckboxRow] / [FushiGroupedList]），M3E 与 Cupertino 的外观由它们各自分支。

/// 归档确认（合集菜单「删除文件，保留记录」）。返回是否把标记同步到其他设备；取消返回 null。
/// 本机没有任何同步通道时不摆勾选（兑现不了就不摆），确认即返回 false。
Future<bool?> showVideoArchiveConfirm(
  BuildContext context, {
  required FushiDatabase database,
  required String message,
}) async {
  final bool canSync = await hasDeletionPropagationChannel(
    SyncRepository(database),
  );
  if (!context.mounted) return null;
  return _confirmWithSyncOption(
    context,
    title: t.video_archive_action,
    message: message,
    confirmLabel: t.video_archive_confirm_action,
    icon: FushiIcons.bookmarks,
    destructive: true,
    syncLabel: canSync ? t.video_archive_sync_option : null,
    syncDescription: t.video_archive_sync_option_desc,
  );
}

/// 取消归档前问「其他设备上的标记要不要一起取消」。只在真有得问时弹：[bookUids] 里有条目的
/// 「已归档」标记同步过，且本机有同步通道；否则直接返回 false（只清本机标记，与原来一样
/// 点了就生效）。取消返回 null。
Future<bool?> resolveVideoUnarchiveSync(
  BuildContext context, {
  required FushiDatabase database,
  required Iterable<String> bookUids,
}) async {
  final Map<String, VideoArchiveMark> marks = await database
      .videoArchiveMarks();
  final bool shared = bookUids.any(
    (String uid) => marks[uid]?.isSharedArchived ?? false,
  );
  if (!shared ||
      !await hasDeletionPropagationChannel(SyncRepository(database))) {
    return false;
  }
  if (!context.mounted) return null;
  return _confirmWithSyncOption(
    context,
    title: t.video_unarchive_action,
    message: t.video_unarchive_sync_message,
    confirmLabel: t.video_unarchive_action,
    icon: FushiIcons.undo,
    destructive: false,
    syncLabel: t.video_unarchive_sync_option,
  );
}

Future<bool?> _confirmWithSyncOption(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  required IconData icon,
  required bool destructive,
  required String? syncLabel,
  String? syncDescription,
}) async {
  bool sync = false;
  final bool ok = await showFushiConfirmDialog(
    context: context,
    title: title,
    message: syncLabel == null ? message : null,
    content: syncLabel == null
        ? null
        : StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(message),
                SizedBox(height: FushiDesignTokens.of(context).spacing.gap),
                FushiGroupedList(
                  children: <Widget>[
                    DeleteConfirmCheckboxRow(
                      key: const ValueKey<String>('video-archive-sync-option'),
                      title: syncLabel,
                      subtitle: syncDescription,
                      value: sync,
                      onChanged: (bool v) => setState(() => sync = v),
                    ),
                  ],
                ),
              ],
            ),
          ),
    confirmLabel: confirmLabel,
    icon: icon,
    destructive: destructive,
  );
  return ok ? sync : null;
}
