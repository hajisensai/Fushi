import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi/src/media/download_tasks/download_source_method.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi/src/media/discovery/discovery_labels.dart';
import 'package:fushi/src/media/discovery/download_gateway_challenge_page.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart'
    show DiscoveryImportBlocker;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/media/download_tasks/download_task_card.dart';
import 'package:fushi/src/media/download_tasks/download_task_delete_confirm.dart'
    show showDownloadTaskDeleteConfirm;
import 'package:fushi/src/utils/misc/reveal_in_file_manager.dart';
import 'package:fushi/src/media/download_tasks/download_task_detail_view.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/engine_listenable.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 「下载」页任务 tab 的发现页直链下载区：渲染 [DiscoveryDownloadQueue] 的任务
/// 列表（游戏 / 小说 / 有声书等 HTTP 直链，与 torrent 任务、漫画目录队列并列，
/// 统一下载中心）。独立使用时空队列不占位；[tasksBuilder] 将任务接入统一列表。
///
/// BUG-1936：发现页点「下载」后 toast 说「已加入下载」，但这条队列此前在整个
/// app 里只有游戏库的占位卡在读，下载页任务 tab 根本没接——用户看到的就是
/// 「说加入了、哪儿都没有」。队列是这些任务此刻的唯一真相源（内存队列、app
/// 生命周期常驻），这里直接监听它，不另存一份。
///
/// 行内可取消排队/执行中的任务、重试失败/取消的任务；已结束任务经「清除已完成」
/// 批量清掉。范式与 `MangaDownloadTasksSection` 相同。
class DiscoveryDownloadTasksSection extends ConsumerWidget {
  const DiscoveryDownloadTasksSection({
    super.key,
    this.queueOverride,
    this.tasksBuilder,
    this.pathRevealer,
    this.revealHostProbe,
    this.challengeOpener,
  });

  /// Parent owns unified filtering, sorting and grouping, including empty queues.
  final DownloadTasksBuilder? tasksBuilder;

  /// 测试注入队列（null = 取 [DiscoveryHost.discoveryDownloadQueue]）。
  final DiscoveryDownloadQueue? queueOverride;

  /// 测试注入文件管理器调用（null = [revealInFileManager]）。
  final Future<bool> Function(String path)? pathRevealer;

  /// 测试注入平台探针（null = [currentRevealHost]）。移动端返回 null → 整条
  /// 「打开文件位置」入口隐藏，不画点了没反应的按钮。
  final RevealHost? Function()? revealHostProbe;

  /// 测试注入「在浏览器中打开」（null = [openDownloadGatewayChallengeInBrowser]）。
  final Future<bool> Function(Uri url)? challengeOpener;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final DiscoveryDownloadQueue? queue =
        queueOverride ?? appQueue(ref.read(appProvider));
    final bool Function(String sourceId) external = queueOverride == null
        ? externalSourceResolver(ref.read(appProvider))
        : (String _) => true;
    if (queue == null) {
      return tasksBuilder?.call(context, const <DownloadTaskEntry>[]) ??
          const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: EngineListenable(queue),
      builder: (BuildContext context, Widget? _) {
        final List<DownloadTaskEntry> entries = entriesOf(
          queue,
          external: external,
        );
        final DownloadTasksBuilder? builder = tasksBuilder;
        if (builder != null) return builder(context, entries);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (final DownloadTaskEntry entry in entries)
              entry.builder(context),
          ],
        );
      },
    );
  }

  /// 队列此刻的任务 → 统一任务列表条目。下载页与侧栏下载速览共用这一份映射
  /// （见 `download_task_sources.dart`）。
  List<DownloadTaskEntry> entriesOf(
    DiscoveryDownloadQueue queue, {
    required bool Function(String sourceId) external,
  }) => <DownloadTaskEntry>[
    for (final DiscoveryDownloadTask task in queue.tasks)
      _buildEntry(queue, task, external: external(task.item.sourceId)),
  ];

  DownloadTaskEntry _buildEntry(
    DiscoveryDownloadQueue queue,
    DiscoveryDownloadTask task, {
    required bool external,
  }) {
    final String id = 'direct:${task.taskId}';
    final double? progress = task.status == DiscoveryDownloadStatus.done
        ? 1
        : discoveryDownloadProgress(task);
    return DownloadTaskEntry(
      id: id,
      title: task.item.title,
      createdAt: task.createdAt,
      // 直链队列同样是单跑道内存队列：无调度优先级、无暂停态（续传靠 retry 走
      // ResumableDownloader 的 Range）。删除只能移出列表——文件删除被显式关掉
      // （见本文件 offerDeleteFiles: false 处的说明），故只填 clear 不填 delete。
      actions: DownloadTaskActions(
        retry: _canRetry(task) ? () async => queue.retry(task) : null,
        clear: task.isFinished ? () async => queue.remove(task) : null,
        cancel: task.isFinished ? null : () async => queue.cancel(task),
      ),
      kind: switch (task.item.kind) {
        DiscoveryMediaKind.novel => DownloadTaskKind.novel,
        DiscoveryMediaKind.audiobook => DownloadTaskKind.audiobook,
        DiscoveryMediaKind.game => DownloadTaskKind.game,
        DiscoveryMediaKind.manga => DownloadTaskKind.manga,
      },
      status: switch (task.status) {
        DiscoveryDownloadStatus.queued => DownloadTaskStatus.queued,
        DiscoveryDownloadStatus.running => DownloadTaskStatus.active,
        DiscoveryDownloadStatus.waitingRetry => DownloadTaskStatus.queued,
        DiscoveryDownloadStatus.done => DownloadTaskStatus.completed,
        DiscoveryDownloadStatus.failed => DownloadTaskStatus.attention,
        DiscoveryDownloadStatus.cancelled => DownloadTaskStatus.cancelled,
      },
      progress: progress,
      subtitle: discoveryMediaKindLabel(task.item.kind),
      // No collection identity in direct resources: never infer it from titles.
      searchTerms: <String>[task.item.sourceId],
      builder: (BuildContext context) => DownloadTaskCard(
        key: ValueKey<String>(id),
        taskId: id,
        title: task.item.title,
        // 发现源的直链队列：HTTP(S) 从第三方站点直接下载。
        method: DownloadTransferMethod.direct,
        externalSource: external,
        status: _shortStatus(task),
        subtitle: discoveryMediaKindLabel(task.item.kind),
        progress: task.status == DiscoveryDownloadStatus.done ? 1 : progress,
        tone: switch (task.status) {
          DiscoveryDownloadStatus.running => DownloadTaskTone.active,
          DiscoveryDownloadStatus.done => DownloadTaskTone.completed,
          DiscoveryDownloadStatus.failed => DownloadTaskTone.error,
          DiscoveryDownloadStatus.cancelled => DownloadTaskTone.paused,
          DiscoveryDownloadStatus.queued ||
          DiscoveryDownloadStatus.waitingRetry => DownloadTaskTone.neutral,
        },
        leading: FushiIcon(_kindIcon(task.item.kind)),
        metrics: <DownloadTaskMetric>[
          if (_amount(task) case final String amount)
            DownloadTaskMetric(label: amount),
        ],
        problem: task.status == DiscoveryDownloadStatus.failed
            ? discoveryDownloadStatusLabel(task, queue.maxAutoRetries)
            : null,
        // 自动重试在等：说清第几次、为什么，不当成要用户处理的错。
        notice: task.status == DiscoveryDownloadStatus.waitingRetry
            ? discoveryDownloadStatusLabel(task, queue.maxAutoRetries)
            : null,
        menuActions: _menuActions(context, queue, task),
        details: DownloadTaskDetailRows(
          rows: <(String, String?)>[
            (t.anime_download_sort_size, _amount(task)),
            (
              t.download_task_stage_import,
              task.importOutcome?.deferred ?? false
                  ? t.audiobook_transcribe_status_queued_after_download
                  : task.importOutcome?.alreadyInLibrary ?? false
                  ? t.download_task_already_in_library
                  : task.importOutcome?.summary,
            ),
            (
              t.download_detail_save_path_label,
              discoveryDownloadRevealTarget(task),
            ),
          ],
        ),
      ),
    );
  }

  /// 状态列里的短状态；已收字节、错误原因各有自己的位置。
  static String _shortStatus(DiscoveryDownloadTask task) =>
      switch (task.status) {
        DiscoveryDownloadStatus.queued => t.download_status_queued,
        DiscoveryDownloadStatus.running => t.download_task_status_downloading,
        DiscoveryDownloadStatus.waitingRetry => t.download_status_queued,
        DiscoveryDownloadStatus.done =>
          task.importOutcome?.alreadyInLibrary ?? false
              ? t.download_task_already_in_library
              : t.download_task_status_completed,
        DiscoveryDownloadStatus.failed => t.download_task_status_error,
        DiscoveryDownloadStatus.cancelled => t.download_status_cancelled,
      };

  /// 「已收 / 总」；没有总大小只报已收，下完只报总大小，什么都没有为 null。
  static String? _amount(DiscoveryDownloadTask task) {
    final int received = task.receivedBytes;
    final int total = task.totalBytes ?? 0;
    if (total <= 0) return received > 0 ? formatDiscoveryBytes(received) : null;
    if (task.status == DiscoveryDownloadStatus.done) {
      return formatDiscoveryBytes(total);
    }
    return '${formatDiscoveryBytes(received)} / ${formatDiscoveryBytes(total)}';
  }

  /// 来源自己的动作；重试 / 取消由任务浏览器按条目的动作槽位补。
  List<DownloadTaskMenuAction> _menuActions(
    BuildContext context,
    DiscoveryDownloadQueue queue,
    DiscoveryDownloadTask task,
  ) {
    final String? path = discoveryDownloadRevealTarget(task);
    return <DownloadTaskMenuAction>[
      if (task.canRetryAsBook)
        DownloadTaskMenuAction(
          id: 'as-book',
          icon: FushiIcons.books,
          label: t.discovery_download_as_book,
          onSelected: () => queue.retryAsBook(task),
        ),
      if (task.challengeUrl case final Uri challengeUrl
          when task.status == DiscoveryDownloadStatus.failed)
        DownloadTaskMenuAction(
          id: 'challenge-browser',
          icon: FushiIcons.openInNew,
          label: t.discovery_download_challenge_open_browser,
          onSelected: () => unawaited(_openChallenge(context, challengeUrl)),
        ),
      if (path != null && (revealHostProbe ?? currentRevealHost)() != null)
        DownloadTaskMenuAction(
          id: 'open-location',
          icon: FushiIcons.folderOpen,
          label: t.download_task_open_location,
          onSelected: () => unawaited(_openLocation(context, path)),
        ),
      DownloadTaskMenuAction(
        id: 'delete',
        icon: FushiIcons.delete,
        label: t.download_task_delete,
        destructive: true,
        onSelected: () => unawaited(_confirmDelete(context, queue, task)),
      ),
    ];
  }

  /// 在系统文件管理器里定位这条任务的落盘物。
  ///
  /// 失败（路径已不在 / 启动失败）必须出声——与视频下载任务面板同一口径，
  /// 不能让按钮点了什么都不发生。
  Future<void> _openLocation(BuildContext context, String path) async {
    final bool revealed = await (pathRevealer ?? revealInFileManager)(path);
    if (revealed || !context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      FushiSnackBar(content: Text(t.download_task_location_open_failed)),
    );
  }

  /// 下载网关要求人机验证（BUG-4354）：交给系统浏览器解题并下载。打不开要出声。
  Future<void> _openChallenge(BuildContext context, Uri url) async {
    final bool opened =
        await (challengeOpener ?? openDownloadGatewayChallengeInBrowser)(url);
    if (opened || !context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      FushiSnackBar(content: Text(t.collection_web_page_open_failed)),
    );
  }

  /// 行内「删除任务」：确认后把这行从队列摘掉（文件不动）。
  ///
  /// 复用下载中心的删除确认框以保持两处口径一致，但 `offerDeleteFiles: false`
  /// ——直链任务完成后文件已经入库，一个列表操作不该连库里的文件一起删；
  /// 未完成任务删掉的只是任务，`.part` 留着下次续传。
  Future<void> _confirmDelete(
    BuildContext context,
    DiscoveryDownloadQueue queue,
    DiscoveryDownloadTask task,
  ) async {
    final bool? confirmed = await showDownloadTaskDeleteConfirm(
      context,
      title: task.item.title,
      keySuffix: 'discovery-${task.item.sourceId}-${task.item.id}',
      offerDeleteFiles: false,
    );
    if (confirmed == null) return;
    queue.remove(task);
  }

  /// 生产队列。与漫画目录区同一道门：BrowsePage 会在数据库打开前被轻量
  /// widget 测试 / AppModel 桩渲染，空的可选任务区不该在这个窗口里去拉组装点。
  /// app 持有的直链队列；库没就绪时为 null。
  static DiscoveryDownloadQueue? appQueue(AppModel appModel) {
    return appModel.isDatabaseReady
        ? appModel.discoveryHost.discoveryDownloadQueue
        : null;
  }

  /// 外部来源判据与发现页结果行同一个（[isExternalDiscoverySource]）。
  static bool Function(String sourceId) externalSourceResolver(
    AppModel appModel,
  ) {
    return (String sourceId) => isExternalDiscoverySource(
      appModel.discoveryHost.mediaDiscoveryService,
      sourceId,
    );
  }

  /// 手动重试可用的任务（与 [DiscoveryDownloadQueue.retry] 的受理条件同口径）。
  static bool _canRetry(DiscoveryDownloadTask task) =>
      task.status == DiscoveryDownloadStatus.failed ||
      task.status == DiscoveryDownloadStatus.cancelled;
}

/// 「打开文件位置」的目标路径（纯函数，供测试直接断言）。
///
/// 已下完的取落盘文件本身（文件管理器会选中它），否则退回目标目录；两者都没有
/// （目录未定 / 测试桩）返回 null —— 调用方据此整条隐藏按钮，不画点了没反应的入口。
String? discoveryDownloadRevealTarget(DiscoveryDownloadTask task) {
  final String file = task.filePath?.trim() ?? '';
  if (file.isNotEmpty) return file;
  final String dir = task.destinationDir.trim();
  return dir.isEmpty ? null : dir;
}

/// 任务进度 0..1；总大小未知（服务端没给 Content-Length）返回 null → 不定进度。
double? discoveryDownloadProgress(DiscoveryDownloadTask task) {
  final int? total = task.totalBytes;
  if (total == null || total <= 0) return null;
  return (task.receivedBytes / total).clamp(0.0, 1.0);
}

/// 任务行的状态一句话（纯函数，供测试直接断言）。
///
/// 下载中：有总大小给「已收/总 (百分比)」，没有只给已收字节；完成：入库摘要
/// 优先（用户点名的是「入库了什么」，不是「下完了」），没有新条目就说「已在库」；失败：有
/// 稳定原因码的翻译成用户文案，其余与退避一样带错误原文。
String discoveryDownloadStatusLabel(
  DiscoveryDownloadTask task,
  int maxAutoRetries,
) {
  switch (task.status) {
    case DiscoveryDownloadStatus.queued:
      return t.download_status_queued;
    case DiscoveryDownloadStatus.running:
      final int? total = task.totalBytes;
      final String received = formatDiscoveryBytes(task.receivedBytes);
      if (total == null || total <= 0) {
        return '${t.download_task_status_downloading} · $received';
      }
      final int percent = ((task.receivedBytes / total).clamp(0.0, 1.0) * 100)
          .round();
      return '${t.download_task_status_downloading} · '
          '$received / ${formatDiscoveryBytes(total)} ($percent%)';
    case DiscoveryDownloadStatus.done:
      // 只有音频的有声书：下载完成、入库交给了转录队列（那条任务另有一行）。
      // 不能说「已完成 · <书名>」——书此刻还不在库里。
      if (task.importOutcome?.deferred ?? false) {
        return '${t.download_task_status_completed} · '
            '${t.audiobook_transcribe_status_queued_after_download}';
      }
      if (task.importOutcome?.alreadyInLibrary ?? false) {
        return t.download_task_already_in_library;
      }
      final String? summary = task.importOutcome?.summary?.trim();
      return summary == null || summary.isEmpty
          ? t.download_task_status_completed
          : '${t.download_task_status_completed} · $summary';
    case DiscoveryDownloadStatus.cancelled:
      return t.download_status_cancelled;
    case DiscoveryDownloadStatus.failed:
      // 网关人机验证没过（BUG-4354）：说人话，不甩一串异常文本。
      if (task.challengeUrl != null) {
        return '${t.manga_online_failed}: '
            '${t.discovery_download_challenge_required}';
      }
      if (task.importBlocker case final DiscoveryImportBlocker blocker) {
        return discoveryImportBlockerLabel(blocker);
      }
      return '${t.manga_online_failed}: ${task.error ?? ''}';
    case DiscoveryDownloadStatus.waitingRetry:
      return '${t.manga_online_retry_waiting(attempt: task.autoRetries, total: maxAutoRetries)}: ${task.error ?? ''}';
  }
}

IconData _kindIcon(DiscoveryMediaKind kind) => switch (kind) {
  DiscoveryMediaKind.novel => FushiIcons.books,
  DiscoveryMediaKind.manga => FushiIcons.manga,
  DiscoveryMediaKind.audiobook => FushiIcons.audiobook,
  DiscoveryMediaKind.game => FushiIcons.games,
};
