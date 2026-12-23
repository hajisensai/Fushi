import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_archive.dart'
    show VideoArchivePlan;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/sync/deletion_disclosure.dart'
    show DeleteConfirmCheckboxRow;
import 'package:fushi/src/sync/deletion_propagation_availability.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/media/video/video_library_delete.dart'
    show unarchiveVideoBooks;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 视频归档 / 取消归档的确认框（拍板台 design-video-archive-sync-ask1，选 a）：归档标记默认
/// 只在本机，框里一个「同步到其他设备」勾选，每次都从未勾开始、不记住上次的选择。
///
/// 结构与设计系统无关：框体与勾选行都是公共组件（[showFushiConfirmDialog] /
/// [DeleteConfirmCheckboxRow] / [FushiGroupedList]），M3E 与 Cupertino 的外观由它们各自分支。

/// 归档 [plan] 到底会删什么、留什么，单条 / 批量 / 合集三个入口的确认框共用。删了就恢复不了，
/// 所以逐项照实写：有普通视频文件、有原盘各写一段；因为同一张盘被带进来的条目全部列名，不截断
/// （框体可滚动）；音乐库还在用、不会删的也列名。
/// [visibility] 是页面此刻的显示口径。
String videoArchivePlanDescription(
  VideoArchivePlan plan, {
  required MediaVisibility visibility,
}) => <String>[
  if (plan.hasFiles) t.video_archive_mode_desc,
  if (plan.hasDiscs) t.video_archive_disc_desc,
  if (plan.sameDisc.isNotEmpty)
    _entryList(
      t.video_archive_disc_companions(n: plan.sameDisc.length),
      plan.sameDisc,
      visibility,
    ),
  if (plan.musicInUse.isNotEmpty)
    _entryList(
      t.video_archive_music_in_use(n: plan.musicInUse.length),
      plan.musicInUse,
      visibility,
    ),
].join('\n\n');

/// 合集菜单「删除文件，保留记录」的确认正文。只有普通视频时一句话就说全了；带着原盘、或有
/// 音乐库在用的条目时接上 [videoArchivePlanDescription] 的完整说明。
String videoArchiveCollectionMessage(
  VideoArchivePlan plan, {
  required String collectionName,
  required MediaVisibility visibility,
}) => <String>[
  t.video_archive_confirm_message(title: collectionName),
  if (plan.hasDiscs || plan.musicInUse.isNotEmpty)
    videoArchivePlanDescription(plan, visibility: visibility),
].join('\n\n');

/// [heading] 下逐条列 [rows] 的片名；此刻被藏起来的作品（上锁未解锁）只报条数、不写片名。
String _entryList(
  String heading,
  List<VideoBookRow> rows,
  MediaVisibility visibility,
) {
  final List<VideoBookRow> shown = <VideoBookRow>[
    for (final VideoBookRow row in rows)
      if (!visibility.hidesVideo(row.bookUid)) row,
  ];
  final int locked = rows.length - shown.length;
  return <String>[
    heading,
    for (final VideoBookRow row in shown) '· ${row.title}',
    if (locked > 0) '· ${t.video_archive_locked_entries(n: locked)}',
  ].join('\n');
}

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

/// 归档并同步过标记的视频在本机重新导入后，问一句「同时取消其他设备上的归档标记？」（拍板台
/// design-video-archive-reimport，选 a）。问题记在归档标记的同步账本里
/// （`VideoArchiveMark.recallPending`，入库单一入口写），所以对话框导入、拖放、文件夹重扫、
/// 下载重登记都会问到，关掉 app 再开也不丢；这里只负责在合适的时候问。
///
/// 包在视频库页外面，只在页面真在用户眼前时问：所在 tab 没显示、被播放页盖住、上面还开着
/// 导入 / 别的对话框时先等着。一次问全部待问的条目；点「一起取消」把取消归档同步出去，点
/// 「保留标记」或关掉都算答过，不再问。没有同步通道时不问（问了也兑现不了），留着待问。
///
/// 与设计系统无关：不画任何东西，框体是公共组件 [showFushiConfirmDialog]（M3E 与 Cupertino
/// 各有分支）。
class VideoArchiveRecallPrompt extends StatefulWidget {
  const VideoArchiveRecallPrompt({
    super.key,
    required this.database,
    required this.child,
  });

  final FushiDatabase database;
  final Widget child;

  @override
  State<VideoArchiveRecallPrompt> createState() =>
      _VideoArchiveRecallPromptState();
}

class _VideoArchiveRecallPromptState extends State<VideoArchiveRecallPrompt>
    with
        StateResourceScope<VideoArchiveRecallPrompt>,
        MediaVisibilityDependent<VideoArchiveRecallPrompt> {
  bool _shown = false;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  /// 换库时同一个槽位重挂，旧订阅自动取消。
  void _listen() {
    ownSubscription(
      widget.database
          .watchPrefChanged(kVideoArchiveMarksPrefName)
          .listen((_) => unawaited(_askPending())),
      slot: #archiveMarks,
    );
  }

  @override
  void didUpdateWidget(VideoArchiveRecallPrompt oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.database, widget.database)) return;
    _listen();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool shown =
        TickerMode.valuesOf(context).enabled &&
        (ModalRoute.isCurrentOf(context) ?? true);
    if (shown == _shown) return;
    _shown = shown;
    if (shown) unawaited(_askPending());
  }

  /// 解锁 / 重新上锁 / 上锁标记改了：藏着的那些可能露出来了，再问一次。
  @override
  void onMediaVisibilityChanged() => unawaited(_askPending());

  Future<void> _askPending() async {
    if (_asking || !_shown) return;
    _asking = true;
    try {
      while (mounted && _shown && await _askOnce()) {}
    } catch (error, stack) {
      // 问不成不影响导入本身；待问还在账本里，下次页面回到眼前再问。
      ErrorLogService.instance.log('videoArchive.recallPrompt', error, stack);
    } finally {
      _asking = false;
    }
  }

  /// 问一次当前待问的全部条目；没有要问的 / 现在不能问返回 false。
  ///
  /// 此刻被藏起来的作品（上锁未解锁，[MediaVisibility.hidesVideo]）不问：框里会写出片名，
  /// 也不该由没解锁的人替它决定。它们留在账本里，解锁后 [onMediaVisibilityChanged] 再问。
  Future<bool> _askOnce() async {
    final FushiDatabase database = widget.database;
    final List<({String bookUid, String title})> recalled = await database
        .videoArchiveRecallPending();
    if (recalled.isEmpty ||
        !await hasDeletionPropagationChannel(SyncRepository(database))) {
      return false;
    }
    if (!mounted || !_shown) return false;
    // 等完上面两次读库才看口径：期间重新上锁的以此刻为准。
    final List<({String bookUid, String title})> pending =
        <({String bookUid, String title})>[
          for (final ({String bookUid, String title}) e in recalled)
            if (!mediaVisibility.hidesVideo(e.bookUid)) e,
        ];
    if (pending.isEmpty) return false;
    final bool recall = await showFushiConfirmDialog(
      context: context,
      title: t.video_archive_recall_title,
      message: pending.length == 1
          ? t.video_archive_recall_message(title: pending.single.title)
          : t.video_archive_recall_message_many(n: pending.length),
      confirmLabel: t.video_archive_recall_confirm,
      cancelLabel: t.video_archive_recall_keep,
      icon: FushiIcons.undo,
    );
    final List<String> uids = <String>[
      for (final ({String bookUid, String title}) e in pending) e.bookUid,
    ];
    if (recall) {
      await unarchiveVideoBooks(
        database: database,
        bookUids: uids,
        syncMark: true,
      );
    } else {
      await database.dismissVideoArchiveRecall(uids);
    }
    return true;
  }

  @override
  Widget build(BuildContext context) => widget.child;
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
