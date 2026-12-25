export 'package:fushi_engine/sync/downloads/host_download_host.dart'
    show videoDownloadJobCanResume, videoDownloadJobCanSetPriority;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, setEquals;

import 'package:fushi/src/utils/state_resource_scope.dart';

import 'package:fushi/src/media/download_tasks/download_batch.dart';
import 'package:fushi/src/media/download_tasks/download_source_method.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/media/download_tasks/download_task_card.dart';
import 'package:fushi/src/media/download_tasks/download_task_browser.dart';
import 'package:fushi/src/media/download_tasks/download_task_detail_view.dart';
import 'package:fushi/src/pages/implementations/torrent_task_detail.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart'
    show QbConnectionConfig;
import 'package:fushi_engine/media/torrent/torrent_network_diagnosis.dart'
    show TorrentNetworkIssue;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/download_tasks/download_task_delete_confirm.dart';
import 'package:fushi/src/media/downloads/video_download_job_display.dart';
import 'package:flutter/services.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        FushiDatabase,
        VideoDownloadJobFileRow,
        VideoDownloadJobLifecycle,
        VideoDownloadJobRow,
        VideoDownloadJobStage;
import 'package:fushi_engine/sync/downloads/host_download_host.dart'
    show videoDownloadJobCanResume, videoDownloadJobCanSetPriority;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_task_display.dart';
import 'package:fushi/src/media/video/download/video_download_error_presentation.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show
        VideoDownloadEarlyImportStatus,
        VideoDownloadJobDetails,
        VideoDownloadLiveDataAbsence,
        VideoDownloadTaskSnapshotSource,
        videoDownloadJobCanRelocate,
        videoDownloadJobEarlyImport,
        videoDownloadJobHasLibraryEntries;
import 'package:fushi_engine/media/video/download/video_download_organization.dart';
import 'package:fushi/src/utils/misc/reveal_in_file_manager.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';

// 确认框已迁到 media/downloads 共享层（browser 也要用它做批量删除，
// 而 panel 自己 import 了 browser——留在这里会构成循环 import）。
// 窄 show 的 re-export 让三个既有 import 点不必改动。
export 'package:fushi/src/media/download_tasks/download_task_delete_confirm.dart'
    show showDownloadTaskDeleteConfirm;

typedef VideoDownloadJobAction = Future<void> Function(VideoDownloadJobRow job);

/// 整批执行的任务动作（HBK-AUDIT-025）：来源整批复用一次后端枚举。单条失败
/// 不中断整批；返回失败的 jobId → 错误，成功的不在表里。单条入口传一条的列表。
typedef VideoDownloadJobsBatchAction =
    Future<Map<String, Object>> Function(List<VideoDownloadJobRow> jobs);

/// 「暂停」/「继续」此刻作用在哪一层：持久任务生命周期，还是已完成任务的做种。
enum VideoDownloadJobToggleTarget { lifecycle, seeding }

/// 能否重试：只有真失败 / 需要处理的任务能重跑；legacy 导入报告不是可重跑任务。
bool videoDownloadJobCanRetry(VideoDownloadJobRow job) =>
    job.resourceProvider != 'legacy-import-report' &&
    (job.lifecycle == VideoDownloadJobLifecycle.needsAttention ||
        job.lifecycle == VideoDownloadJobLifecycle.failed);

/// 能否暂停：只有正在跑的任务。对应 `cancelJob`（名为 cancel 实为 pause）。
bool videoDownloadJobCanPause(VideoDownloadJobRow job) =>
    job.lifecycle == VideoDownloadJobLifecycle.active;

/// 已完成任务的种子此刻是否还在它自己的后端里（BUG-5072）。
///
/// 判据是后端快照：`VideoDownloadPipelineService.loadTaskSnapshots` 只按任务行
/// 记的后端身份 + info hash 认领，后端里没有这颗种子就没有快照。种子已被移除
/// 的 completed 任务因此不露暂停 / 恢复——没有东西可停。
bool _completedJobSeedInBackend(
  VideoDownloadJobRow job,
  TorrentSnapshot? snapshot,
) => job.lifecycle == VideoDownloadJobLifecycle.completed && snapshot != null;

/// 能否停止做种：已完成、种子仍在后端且没暂停（做种中 / 排队 / 已完成未上传等）。
/// 对应 `pauseSeedingJob`（后端用户显式暂停，生命周期保持 completed）。
bool videoDownloadJobCanPauseSeeding(
  VideoDownloadJobRow job,
  TorrentSnapshot? snapshot,
) =>
    _completedJobSeedInBackend(job, snapshot) &&
    snapshot!.phase != TorrentPhase.paused;

/// 能否继续做种：已完成、种子仍在后端且处于暂停态。对应 `resumeSeedingJob`。
bool videoDownloadJobCanResumeSeeding(
  VideoDownloadJobRow job,
  TorrentSnapshot? snapshot,
) =>
    _completedJobSeedInBackend(job, snapshot) &&
    snapshot!.phase == TorrentPhase.paused;

/// 这条任务此刻的「暂停」作用在哪：在跑的任务停持久流程（lifecycle → cancel），
/// 已完成仍做种的任务停做种（seeding）；都不适用返回 null。
///
/// 卡片按钮、统一列表的批量槽位与批量整批执行**共用这一个选择器**——各写一份
/// 判据，最后必然表现为「卡片上有按钮、批量却计为不支持」（BUG-5072 正是批量
/// 这一侧漏了已完成做种的任务）。
VideoDownloadJobToggleTarget? videoDownloadJobPauseTarget(
  VideoDownloadJobRow job,
  TorrentSnapshot? snapshot,
) {
  if (videoDownloadJobCanPause(job)) {
    return VideoDownloadJobToggleTarget.lifecycle;
  }
  if (videoDownloadJobCanPauseSeeding(job, snapshot)) {
    return VideoDownloadJobToggleTarget.seeding;
  }
  return null;
}

/// 「继续」的同款选择器：用户暂停的任务恢复持久流程（lifecycle），已完成且
/// 做种已暂停的任务继续做种（seeding）。
VideoDownloadJobToggleTarget? videoDownloadJobResumeTarget(
  VideoDownloadJobRow job,
  TorrentSnapshot? snapshot,
) {
  if (videoDownloadJobCanResume(job)) {
    return VideoDownloadJobToggleTarget.lifecycle;
  }
  if (videoDownloadJobCanResumeSeeding(job, snapshot)) {
    return VideoDownloadJobToggleTarget.seeding;
  }
  return null;
}

typedef VideoDownloadJobLocationLoader =
    Future<String?> Function(VideoDownloadJobRow job);

typedef VideoDownloadJobDeleteAction =
    Future<void> Function(VideoDownloadJobRow job, {required bool deleteFiles});

typedef VideoDownloadPathRevealer = Future<bool> Function(String path);
typedef VideoDownloadJobSelectedSizeLoader =
    Future<Map<String, int>> Function(Iterable<VideoDownloadJobRow> jobs);

/// 这些任务里哪些在库里真有条目（边下边播的「已入库」要看库，不能只看
/// `imported_early_at`，见 [videoDownloadJobEarlyImport]）。返回 jobId 集合。
typedef VideoDownloadJobAdmittedLoader =
    Future<Set<String>> Function(Iterable<VideoDownloadJobRow> jobs);

typedef _EarlyImportView = ({
  VideoDownloadEarlyImportStatus status,
  bool canRequest,
});

/// 一条视频下载任务行 → 统一任务列表条目（[snapshot] 是后端实时观测；状态与
/// 进度取 [videoDownloadJobDisplay] 的结论，与卡片同一来源）。下载页与侧栏下载速览共用这一份映射
/// （见 `download_task_sources.dart`）。
DownloadTaskEntry videoDownloadJobTaskEntry(
  VideoDownloadJobRow job, {
  required WidgetBuilder builder,
  TorrentSnapshot? snapshot,
  bool backendOffline = false,
  DownloadTaskActions actions = DownloadTaskActions.none,
}) {
  final DownloadTaskKind kind =
      DownloadTaskKind.values.asNameMap()[job.mediaKind] ??
      DownloadTaskKind.video;
  final VideoDownloadJobDisplay display = videoDownloadJobDisplay(
    job,
    snapshot,
  );
  final String? collectionKey = job.collectionId != null
      ? 'collection:${job.collectionId}'
      : job.metadataProvider != null && job.externalId != null
      ? 'series:${job.metadataProvider}:${job.externalId}'
      : null;
  final String? resource = job.resourceTitle?.trim();
  return DownloadTaskEntry(
    id: job.jobId,
    title: job.title,
    kind: kind,
    status: display.status,
    createdAt: job.createdAt,
    progress: display.progress,
    // 资源名区分同一部作品的不同集 / 版本；没有时退到年份。
    subtitle: resource == null || resource.isEmpty
        ? (job.year == null ? null : '${job.year}')
        : resource,
    collectionKey: collectionKey,
    collectionTitle: job.title,
    coverUrl: job.coverUrl,
    workIdentity: DownloadTaskWorkIdentity.maybe(
      job.metadataProvider,
      job.externalId,
    ),
    seeding: display.seeding,
    // 连不上下载器时快照是上一次的：进度留着，速度不能再算进总速度。
    downRateBps: backendOffline ? null : snapshot?.downRateBps,
    upRateBps: backendOffline ? null : snapshot?.upRateBps,
    searchTerms: <String>[
      if (job.resourceTitle != null) job.resourceTitle!,
      job.resourceProvider,
    ],
    actions: actions,
    builder: builder,
  );
}

/// Narrow read port used by [VideoDownloadJobsPanel].
///
/// Production can use [DatabaseVideoDownloadJobsPanelStore], while widget tests
/// and alternate hosts can provide a stream without constructing the app model.
abstract interface class VideoDownloadJobsPanelStore {
  Stream<List<VideoDownloadJobRow>> watchJobs();
}

final class DatabaseVideoDownloadJobsPanelStore
    implements VideoDownloadJobsPanelStore {
  const DatabaseVideoDownloadJobsPanelStore(this.database);

  final FushiDatabase database;

  @override
  Stream<List<VideoDownloadJobRow>> watchJobs() =>
      database.watchVideoDownloadJobs();
}

typedef VideoDownloadJobDetailsLoader =
    Future<VideoDownloadJobDetails> Function(VideoDownloadJobRow job);

/// 调整单个任务的排队优先级。数值越大越先被取走（DAO 侧 `priority DESC`）。
typedef VideoDownloadJobPriorityAction =
    Future<void> Function(VideoDownloadJobRow job, int priority);

/// 任务所属的发现域；`mediaKind` 不是任何发现域名（movie/tv 或历史值）即视频任务。
///
/// 不列 movie/tv 白名单：这条管线本来就是视频管线，「不是发现域」就是视频，
/// 写白名单反而会把历史/未知值筛成两头都不属于的幽灵。
DiscoveryMediaKind? videoDownloadJobDiscoveryKind(VideoDownloadJobRow job) =>
    DiscoveryMediaKind.values.asNameMap()[job.mediaKind];

/// 「下完了，但还成不了一本书」的有声书任务。
///
/// `download-only-audiobook` 策略落地的是**孤立音频**（CoreAudio/TMW 单卷 m4b
/// 就是这个形状）。本仓的有声书是字幕对齐驱动的：光有音频进不了对齐导入器，
/// 任务却是正常完成的——用户这时看不出还差什么，文件就烂在下载目录里。
/// 面板据此给一个直达导入对话框的补救入口（音频预填，用户只需再给一个字幕）。
bool videoDownloadJobNeedsAudiobookPairing(VideoDownloadJobRow job) =>
    job.lifecycle == VideoDownloadJobLifecycle.completed &&
    job.organization ==
        const DownloadOnlyOrganization(DiscoveryMediaKind.audiobook);

/// 持久视频下载任务 + 其它来源段交来的条目，画成下载页的统一任务列表
/// （[DownloadTaskBrowser]）。
///
/// 重试 / 暂停等一律是注入的动作端口，不直接写库：租约释放、后端取消、重启对账都归
/// 管线。
class VideoDownloadJobsPanel extends StatefulWidget {
  const VideoDownloadJobsPanel({
    required this.store,
    super.key,
    this.onRetry,
    this.onResume,
    this.onCancel,
    this.onPauseSeeding,
    this.onResumeSeeding,
    this.detailLoader,
    this.networkIssue,
    this.onPairAudiobook,
    this.onRelocate,
    this.onImportWhileDownloading,
    this.onSetPriority,
    this.locationLoader,
    this.onDelete,
    this.pathRevealer = revealInFileManager,
    this.snapshotSource,
    this.selectedSizeLoader,
    this.admittedLoader,
    this.additionalTasks = const <DownloadTaskEntry>[],
    this.onAddTask,
    this.executionDeviceLabel,
    this.onOpenSettings,
    this.onOpenDiscover,
    this.header,
    this.workFocus,
    this.onClearWorkFocus,
  });

  factory VideoDownloadJobsPanel.database({
    required FushiDatabase database,
    Key? key,
    VideoDownloadJobAction? onRetry,
    VideoDownloadJobsBatchAction? onResume,
    VideoDownloadJobAction? onCancel,
    VideoDownloadJobsBatchAction? onPauseSeeding,
    VideoDownloadJobsBatchAction? onResumeSeeding,
    VideoDownloadJobDetailsLoader? detailLoader,
    ValueListenable<TorrentNetworkIssue>? networkIssue,
    VideoDownloadJobAction? onPairAudiobook,
    VideoDownloadJobAction? onRelocate,
    VideoDownloadJobAction? onImportWhileDownloading,
    VideoDownloadJobPriorityAction? onSetPriority,
    VideoDownloadJobLocationLoader? locationLoader,
    VideoDownloadJobDeleteAction? onDelete,
    VideoDownloadPathRevealer pathRevealer = revealInFileManager,
    VideoDownloadTaskSnapshotSource? snapshotSource,
    VideoDownloadJobSelectedSizeLoader? selectedSizeLoader,
    VideoDownloadJobAdmittedLoader? admittedLoader,
    List<DownloadTaskEntry> additionalTasks = const <DownloadTaskEntry>[],
    VoidCallback? onAddTask,
    String? executionDeviceLabel,
    VoidCallback? onOpenSettings,
    VoidCallback? onOpenDiscover,
    Widget? header,
    DownloadTaskWorkFocus? workFocus,
    VoidCallback? onClearWorkFocus,
  }) => VideoDownloadJobsPanel(
    key: key,
    store: DatabaseVideoDownloadJobsPanelStore(database),
    onRetry: onRetry,
    onResume: onResume,
    onCancel: onCancel,
    onPauseSeeding: onPauseSeeding,
    onResumeSeeding: onResumeSeeding,
    detailLoader: detailLoader,
    networkIssue: networkIssue,
    onPairAudiobook: onPairAudiobook,
    onRelocate: onRelocate,
    onImportWhileDownloading: onImportWhileDownloading,
    onSetPriority: onSetPriority,
    locationLoader: locationLoader,
    onDelete: onDelete,
    pathRevealer: pathRevealer,
    snapshotSource: snapshotSource,
    selectedSizeLoader:
        selectedSizeLoader ??
        (Iterable<VideoDownloadJobRow> jobs) =>
            _loadSelectedSizes(database, jobs),
    admittedLoader:
        admittedLoader ??
        (Iterable<VideoDownloadJobRow> jobs) =>
            _loadAdmittedJobIds(database, jobs),
    additionalTasks: additionalTasks,
    onAddTask: onAddTask,
    executionDeviceLabel: executionDeviceLabel,
    onOpenSettings: onOpenSettings,
    onOpenDiscover: onOpenDiscover,
    header: header,
    workFocus: workFocus,
    onClearWorkFocus: onClearWorkFocus,
  );

  /// 统一列表顶部随列表滚动的一块（网络问题横幅等）。
  final Widget? header;

  /// 统一列表只看某部作品的任务（见 [DownloadTaskBrowser.workFocus]）。
  final DownloadTaskWorkFocus? workFocus;
  final VoidCallback? onClearWorkFocus;

  /// 添加任务：工具行与空状态的按钮。
  final VoidCallback? onAddTask;

  /// 新任务的执行设备（null = 本机）。
  final String? executionDeviceLabel;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenDiscover;

  final List<DownloadTaskEntry> additionalTasks;
  final VideoDownloadJobsPanelStore store;
  final VideoDownloadJobAction? onRetry;

  /// 恢复用户暂停的任务。整批形态：统一列表批量「继续」整批一次调用，后端
  /// 只枚举一次（HBK-AUDIT-025）；卡片单条传一条的列表。
  final VideoDownloadJobsBatchAction? onResume;
  final VideoDownloadJobAction? onCancel;

  /// 已完成但仍在做种的任务：停止 / 继续做种（见
  /// [videoDownloadJobCanPauseSeeding]）。与 [onCancel] / [onResume] 分开：那两个
  /// 改的是持久任务的生命周期，这两个只动后端种子，任务仍是 completed。整批
  /// 形态，理由同 [onResume]。
  final VideoDownloadJobsBatchAction? onPauseSeeding;
  final VideoDownloadJobsBatchAction? onResumeSeeding;

  /// 取一条任务的详情（实时后端优先，不可达时是持久化数据）。详情里的总览 / 文件 /
  /// 节点 / Tracker 与「下载器连不上」的判断都用它；null = 宿主不接（只读列表）。
  final VideoDownloadJobDetailsLoader? detailLoader;

  /// 内置引擎的会话级网络诊断，画在详情总览的「网络」区。
  final ValueListenable<TorrentNetworkIssue>? networkIssue;

  /// 有声书任务下完只有孤立音频时的补救入口（见
  /// [videoDownloadJobNeedsAudiobookPairing]）。传 null 表示宿主没接这个能力。
  final VideoDownloadJobAction? onPairAudiobook;

  /// 改名 / 移动下好的内容（引擎侧改，做种不断；见
  /// [videoDownloadJobCanRelocate]）。传 null 表示宿主没接这个能力。
  final VideoDownloadJobAction? onRelocate;

  /// 边下边播：下载途中提前整理并入库（见 [videoDownloadJobEarlyImport]）。
  /// 传 null 表示宿主没接这个能力。
  final VideoDownloadJobAction? onImportWhileDownloading;
  final VideoDownloadJobPriorityAction? onSetPriority;
  final VideoDownloadJobLocationLoader? locationLoader;
  final VideoDownloadJobDeleteAction? onDelete;
  final VideoDownloadPathRevealer pathRevealer;
  final VideoDownloadTaskSnapshotSource? snapshotSource;
  final VideoDownloadJobSelectedSizeLoader? selectedSizeLoader;

  /// 「库里是否真有该任务条目」的读法；null = 宿主不接库（只读面板），提前落位过的
  /// 任务按已入库显示。
  final VideoDownloadJobAdmittedLoader? admittedLoader;

  @override
  State<VideoDownloadJobsPanel> createState() => _VideoDownloadJobsPanelState();
}

class _VideoDownloadJobsPanelState extends State<VideoDownloadJobsPanel> {
  late Stream<List<VideoDownloadJobRow>> _jobs;
  final Set<String> _busyJobIds = <String>{};

  /// 每次暂停 / 继续完成后自增，[_VideoDownloadJobList] 据此立刻重读后端快照。
  /// 单条动作自增一次，批量整批只自增一次（[_batchGroup]）。
  final ValueNotifier<int> _snapshotRefresh = ValueNotifier<int>(0);

  /// 统一列表批量暂停 / 继续的整批执行器：本面板所有条目共用这一个实例，
  /// `runDownloadTaskBatch` 按它把选中的 video job 合成一次执行。
  late final _VideoJobToggleBatchGroup _batchGroup = _VideoJobToggleBatchGroup(
    this,
  );
  @override
  void initState() {
    super.initState();
    _jobs = widget.store.watchJobs();
  }

  @override
  void dispose() {
    _snapshotRefresh.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(VideoDownloadJobsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool sameDatabase =
        oldWidget.store is DatabaseVideoDownloadJobsPanelStore &&
        widget.store is DatabaseVideoDownloadJobsPanelStore &&
        identical(
          (oldWidget.store as DatabaseVideoDownloadJobsPanelStore).database,
          (widget.store as DatabaseVideoDownloadJobsPanelStore).database,
        );
    if (!identical(oldWidget.store, widget.store) && !sameDatabase) {
      _jobs = widget.store.watchJobs();
    }
  }

  /// 统一列表里一条 video job 支持的批量动作。
  ///
  /// 可用判据一律复用卡片同款纯函数（videoDownloadJobCan*），不在这里抄第二份——
  /// 两份判据必然漂移，最后表现为「卡片上有按钮、批量却跳过它」。
  ///
  /// 这里直连注入的回调、不经 [_runAction]：那层的 busy 门与逐条 SnackBar 是
  /// **单条**语义，批量有自己的进度与聚合报告，套上去会让一批操作弹出一串错误条。
  DownloadTaskActions _entryActions(
    VideoDownloadJobRow job,
    TorrentSnapshot? snapshot,
  ) {
    final VideoDownloadJobAction? onPause = _pauseActionFor(job, snapshot);
    final VideoDownloadJobAction? onResume = _resumeActionFor(job, snapshot);
    final VideoDownloadJobAction? onRetry = widget.onRetry;
    final VideoDownloadJobDeleteAction? onDelete = widget.onDelete;
    final VideoDownloadJobPriorityAction? onSetPriority = widget.onSetPriority;
    return DownloadTaskActions(
      pause: onPause == null ? null : () => onPause(job),
      resume: onResume == null ? null : () => onResume(job),
      retry: onRetry != null && videoDownloadJobCanRetry(job)
          ? () => onRetry(job)
          : null,
      delete: onDelete == null
          ? null
          : ({required bool deleteFiles}) =>
                onDelete(job, deleteFiles: deleteFiles),
      // durable pipeline 的 deleteJob 自己会去后端摘种子删数据，能删。
      deletesFiles: onDelete != null,
      // 删文件时登记的视频库行与封面一并移除（deletePersistedVideoDownloadJob）。
      deleteFilesRemovesLibraryEntries: onDelete != null,
      setPriority: onSetPriority != null && videoDownloadJobCanSetPriority(job)
          ? (int priority) => onSetPriority(job, priority)
          : null,
      batchMember: DownloadTaskBatchMember<_VideoJobBatchItem>(
        group: _batchGroup,
        item: (job: job, snapshot: snapshot),
      ),
    );
  }

  /// 整批形态的回调用作单条：失败原样抛给调用方（单条 SnackBar / 批量计数）。
  static VideoDownloadJobAction _single(VideoDownloadJobsBatchAction batch) =>
      (VideoDownloadJobRow job) async {
        final Object? failure = (await batch(<VideoDownloadJobRow>[
          job,
        ]))[job.jobId];
        if (failure != null) {
          Error.throwWithStackTrace(failure, StackTrace.current);
        }
      };

  /// 暂停 / 继续改的是后端种子状态，列表靠 3 秒一轮的快照才看得到；动作一完成
  /// 就让列表立刻重读一次，否则按钮会在旧快照上停留几秒、引人重复点击。
  VideoDownloadJobAction _refreshingSnapshots(VideoDownloadJobAction action) =>
      (VideoDownloadJobRow job) async {
        try {
          await action(job);
        } finally {
          if (mounted) _snapshotRefresh.value++;
        }
      };

  VideoDownloadJobAction? _pauseActionFor(
    VideoDownloadJobRow job,
    TorrentSnapshot? snapshot,
  ) {
    final VideoDownloadJobsBatchAction? onPauseSeeding = widget.onPauseSeeding;
    final VideoDownloadJobAction? action = switch (videoDownloadJobPauseTarget(
      job,
      snapshot,
    )) {
      VideoDownloadJobToggleTarget.lifecycle => widget.onCancel,
      VideoDownloadJobToggleTarget.seeding =>
        onPauseSeeding == null ? null : _single(onPauseSeeding),
      null => null,
    };
    return action == null ? null : _refreshingSnapshots(action);
  }

  VideoDownloadJobAction? _resumeActionFor(
    VideoDownloadJobRow job,
    TorrentSnapshot? snapshot,
  ) {
    final VideoDownloadJobsBatchAction? batch =
        switch (videoDownloadJobResumeTarget(job, snapshot)) {
          VideoDownloadJobToggleTarget.lifecycle => widget.onResume,
          VideoDownloadJobToggleTarget.seeding => widget.onResumeSeeding,
          null => null,
        };
    return batch == null ? null : _refreshingSnapshots(_single(batch));
  }

  Future<void> _runAction(
    VideoDownloadJobRow job,
    VideoDownloadJobAction action,
  ) async {
    if (_busyJobIds.contains(job.jobId)) return;
    setState(() => _busyJobIds.add(job.jobId));
    try {
      await action(job);
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          FushiSnackBar(
            content: Text(t.download_task_action_failed(error: '$error')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busyJobIds.remove(job.jobId));
    }
  }

  Future<void> _openLocation(VideoDownloadJobRow job) async {
    final VideoDownloadJobLocationLoader? loader = widget.locationLoader;
    if (loader == null) return;
    await _runAction(job, (VideoDownloadJobRow value) async {
      final String? path = await loader(value);
      if (!mounted) return;
      if (path == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          FushiSnackBar(content: Text(t.download_task_location_missing)),
        );
        return;
      }
      if (!await widget.pathRevealer(path) && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          FushiSnackBar(content: Text(t.download_task_location_open_failed)),
        );
      }
    });
  }

  Future<void> _confirmDelete(VideoDownloadJobRow job) async {
    if (widget.onDelete == null) return;
    final bool? choice = await showDownloadTaskDeleteConfirm(
      context,
      title: job.title,
      keySuffix: job.jobId,
    );
    if (choice == null || !mounted) return;
    await _runAction(
      job,
      (VideoDownloadJobRow value) =>
          widget.onDelete!(value, deleteFiles: choice),
    );
  }

  @override
  Widget build(BuildContext context) =>
      StreamBuilder<List<VideoDownloadJobRow>>(
        stream: _jobs,
        builder:
            (
              BuildContext context,
              AsyncSnapshot<List<VideoDownloadJobRow>> snapshot,
            ) => KeyedSubtree(
              key: const ValueKey<String>('unified-download-tasks'),
              child: _VideoDownloadJobList(
                panel: widget,
                jobs: snapshot.data ?? const <VideoDownloadJobRow>[],
                loadFailed: snapshot.hasError,
                // 首个快照未到且别的来源也还没东西：画骨架，不闪「暂无任务」。
                loading:
                    !snapshot.hasData &&
                    !snapshot.hasError &&
                    widget.additionalTasks.isEmpty,
                actionsFor: _entryActions,
                snapshotRefresh: _snapshotRefresh,
                itemBuilder: _buildCard,
              ),
            ),
      );

  Widget _buildCard(
    BuildContext context,
    VideoDownloadJobRow job,
    _VideoJobLive live,
  ) => _VideoDownloadJobCard(
    key: ValueKey<String>('video-download-job-${job.jobId}'),
    job: job,
    live: live,
    busy: _busyJobIds.contains(job.jobId),
    detailLoader: widget.detailLoader,
    networkIssue: widget.networkIssue,
    onRetry: widget.onRetry == null || !videoDownloadJobCanRetry(job)
        ? null
        : () => _runAction(job, widget.onRetry!),
    onResume: switch (_resumeActionFor(job, live.snapshot)) {
      final VideoDownloadJobAction action => () => _runAction(job, action),
      null => null,
    },
    onPause: switch (_pauseActionFor(job, live.snapshot)) {
      final VideoDownloadJobAction action => () => _runAction(job, action),
      null => null,
    },
    onPairAudiobook:
        widget.onPairAudiobook == null ||
            !videoDownloadJobNeedsAudiobookPairing(job)
        ? null
        : () => _runAction(job, widget.onPairAudiobook!),
    onRelocate: widget.onRelocate == null || !videoDownloadJobCanRelocate(job)
        ? null
        : () => _runAction(job, widget.onRelocate!),
    onImportWhileDownloading:
        widget.onImportWhileDownloading == null || !live.earlyImport.canRequest
        ? null
        : () => _runAction(job, widget.onImportWhileDownloading!),
    onSetPriority:
        widget.onSetPriority == null || !videoDownloadJobCanSetPriority(job)
        ? null
        : (int priority) => _runAction(
            job,
            (VideoDownloadJobRow row) => widget.onSetPriority!(row, priority),
          ),
    // Mobile has no file-manager reveal contract; the action would
    // always fail, so it is not offered there.
    onOpenLocation: widget.locationLoader == null || currentRevealHost() == null
        ? null
        : () => _openLocation(job),
    onDelete: widget.onDelete == null ? null : () => _confirmDelete(job),
  );
}

/// 一条任务此刻的实时部分（后端快照、选中文件大小、边下边播、下载器是否连得上）。
typedef _VideoJobLive = ({
  TorrentSnapshot? snapshot,
  int? selectedSizeBytes,
  _EarlyImportView earlyImport,
  bool backendOffline,
});

Future<Map<String, int>> _loadSelectedSizes(
  FushiDatabase database,
  Iterable<VideoDownloadJobRow> jobs,
) async {
  final Map<String, int> result = <String, int>{};
  await Future.wait(
    jobs.map((VideoDownloadJobRow job) async {
      final List<VideoDownloadJobFileRow> files = await database
          .getVideoDownloadJobFiles(job.jobId);
      final Iterable<int> sizes = files
          .where(
            (VideoDownloadJobFileRow file) =>
                file.selected && file.sizeBytes != null,
          )
          .map((VideoDownloadJobFileRow file) => file.sizeBytes!);
      if (sizes.isNotEmpty) {
        result[job.jobId] = sizes.fold(0, (int sum, int size) => sum + size);
      }
    }),
  );
  return Map<String, int>.unmodifiable(result);
}

Future<Set<String>> _loadAdmittedJobIds(
  FushiDatabase database,
  Iterable<VideoDownloadJobRow> jobs,
) async {
  final Set<String> result = <String>{};
  await Future.wait(
    jobs.where((VideoDownloadJobRow job) => job.importedEarlyAt != null).map((
      VideoDownloadJobRow job,
    ) async {
      if (await videoDownloadJobHasLibraryEntries(database, job)) {
        result.add(job.jobId);
      }
    }),
  );
  return Set<String>.unmodifiable(result);
}

typedef _VideoDownloadJobItemBuilder =
    Widget Function(
      BuildContext context,
      VideoDownloadJobRow job,
      _VideoJobLive live,
    );

class _VideoDownloadJobList extends StatefulWidget {
  const _VideoDownloadJobList({
    required this.panel,
    required this.jobs,
    required this.loading,
    required this.loadFailed,
    required this.itemBuilder,
    required this.actionsFor,
    required this.snapshotRefresh,
  });

  final VideoDownloadJobsPanel panel;
  final List<VideoDownloadJobRow> jobs;
  final bool loading;
  final bool loadFailed;

  /// 一条 video job 支持的批量动作，由 panel 按注入的回调组装。带上实时快照：
  /// 已完成任务能否暂停 / 继续做种取决于后端种子状态。
  final DownloadTaskActions Function(
    VideoDownloadJobRow job,
    TorrentSnapshot? snapshot,
  )
  actionsFor;

  /// 暂停 / 继续完成后触发，立刻重读后端快照（不等下一轮定时刷新）。
  final Listenable snapshotRefresh;
  final _VideoDownloadJobItemBuilder itemBuilder;

  @override
  State<_VideoDownloadJobList> createState() => _VideoDownloadJobListState();
}

/// 任务行记的下载后端实例（同一 kind / profile / fingerprint 就是同一台）。
typedef _BackendBinding = (String kind, String? profileId, String? fingerprint);

_BackendBinding _backendBindingOf(VideoDownloadJobRow job) =>
    (job.backendKind, job.backendProfileId, job.fingerprint);

class _VideoDownloadJobListState extends State<_VideoDownloadJobList>
    with StateResourceScope<_VideoDownloadJobList> {
  /// 实时快照订阅（管线的快照总线）：有订阅时总线按节拍轮询，本列表不自建 Timer。
  bool _snapshotsSubscribed = false;
  bool _tickerEnabled = false;

  /// 整页详情盖在本列表上：本列表的 TickerMode 关了，但详情正看着这里的数据，
  /// 订阅照旧。
  bool _detailPageOpen = false;

  /// 此刻连不上的下载后端。快照总线拉不到时只是不再有新观测、不报原因，所以这里
  /// 对还有没做完任务的每一台另问一次。
  Set<_BackendBinding> _offline = const <_BackendBinding>{};
  bool _probing = false;

  /// 连不上不是瞬时状态，不必跟着快照的节拍问。
  static const Duration _probeInterval = Duration(seconds: 15);
  Map<String, TorrentSnapshot> _snapshots = const <String, TorrentSnapshot>{};
  Map<String, int> _selectedSizes = const <String, int>{};

  /// 库里真有条目的任务 id；null = 还没读到（读到之前不下「已入库」的结论）。
  Set<String>? _admittedJobIds;

  @override
  void initState() {
    super.initState();
    listenTo(
      widget.snapshotRefresh,
      _onSnapshotRefreshRequested,
      slot: #snapshotRefresh,
    );
    _loadSelectedSizesOnce();
    _loadAdmittedOnce();
  }

  void _onSnapshotRefreshRequested() {
    widget.panel.snapshotSource?.refreshTaskSnapshots();
    // 动作（含边下边播重试入库）做完会触发刷新：条目状态跟着重读。
    _loadAdmittedOnce();
  }

  /// 边下边播在这条任务行上的显示与可用性：判据只有
  /// [videoDownloadJobEarlyImport]，这里只负责把「库里有没有条目」喂给它。
  _EarlyImportView _earlyImportOf(VideoDownloadJobRow job) {
    if (widget.panel.admittedLoader == null) {
      return videoDownloadJobEarlyImport(job, admitted: true);
    }
    final Set<String>? admitted = _admittedJobIds;
    if (job.importedEarlyAt != null && admitted == null) {
      return (status: VideoDownloadEarlyImportStatus.none, canRequest: false);
    }
    return videoDownloadJobEarlyImport(
      job,
      admitted: admitted?.contains(job.jobId) ?? false,
    );
  }

  void _loadAdmittedOnce() {
    final VideoDownloadJobAdmittedLoader? loader = widget.panel.admittedLoader;
    if (loader == null) return;
    unawaited(
      loader(widget.jobs).then((Set<String> ids) {
        if (mounted) setState(() => _admittedJobIds = ids);
      }),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 页面不可见（TickerMode 关）时退订：总线没有订阅者就不轮询。
    final bool enabled = TickerMode.valuesOf(context).enabled;
    if (enabled == _tickerEnabled) return;
    _tickerEnabled = enabled;
    _syncLive();
  }

  /// 有人在看：本页可见，或整页详情正盖在上面。
  bool get _watching => _tickerEnabled || _detailPageOpen;

  void _onDetailPageChanged(bool open) {
    if (_detailPageOpen == open) return;
    _detailPageOpen = open;
    _syncLive();
  }

  /// 按 [_watching] 起停快照订阅与连通性探测。
  void _syncLive() {
    if (_watching == _snapshotsSubscribed) return;
    _resubscribe();
  }

  @override
  void didUpdateWidget(_VideoDownloadJobList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.snapshotRefresh, widget.snapshotRefresh)) {
      listenTo(
        widget.snapshotRefresh,
        _onSnapshotRefreshRequested,
        slot: #snapshotRefresh,
      );
    }
    final bool jobsChanged =
        _jobIdentity(oldWidget.jobs) != _jobIdentity(widget.jobs);
    if (oldWidget.panel.snapshotSource != widget.panel.snapshotSource ||
        jobsChanged) {
      _resubscribe();
    }
    if (oldWidget.panel.selectedSizeLoader != widget.panel.selectedSizeLoader ||
        jobsChanged) {
      _loadSelectedSizesOnce();
    }
    if (oldWidget.panel.admittedLoader != widget.panel.admittedLoader ||
        jobsChanged) {
      _loadAdmittedOnce();
    }
  }

  String _jobIdentity(List<VideoDownloadJobRow> jobs) => jobs
      .map(
        (VideoDownloadJobRow job) =>
            '${job.jobId}:${job.backendTaskId ?? job.torrentHash ?? ''}:'
            '${job.importedEarlyAt}:${job.collectionId}',
      )
      .join('|');

  void _resubscribe() {
    releaseSlot(#snapshots);
    _snapshotsSubscribed = false;
    final VideoDownloadTaskSnapshotSource? source = widget.panel.snapshotSource;
    if (source == null) {
      _snapshots = const <String, TorrentSnapshot>{};
      return;
    }
    if (!_watching) {
      releaseSlot(#probe);
      return;
    }
    _snapshotsSubscribed = true;
    if (widget.panel.detailLoader != null) {
      ownTimer(
        Timer.periodic(_probeInterval, (_) => unawaited(_probeBackends())),
        slot: #probe,
      );
      unawaited(_probeBackends());
    }
    ownSubscription(
      source.watchTaskSnapshots(widget.jobs).listen(
        (Map<String, TorrentSnapshot> next) {
          if (mounted) setState(() => _snapshots = next);
        },
        // 实时指标失败不影响持久任务本身的展示；保留上一帧避免数据闪烁。
        onError: (Object _) {},
      ),
      slot: #snapshots,
    );
  }

  void _loadSelectedSizesOnce() {
    final VideoDownloadJobSelectedSizeLoader? loader =
        widget.panel.selectedSizeLoader;
    if (loader == null) return;
    unawaited(
      loader(widget.jobs).then((Map<String, int> sizes) {
        if (mounted) setState(() => _selectedSizes = sizes);
      }),
    );
  }

  /// 还有没做完任务的每一台后端问一次：连不连得上。
  Future<void> _probeBackends() async {
    final VideoDownloadJobDetailsLoader? loader = widget.panel.detailLoader;
    if (loader == null || _probing) return;
    final Map<_BackendBinding, VideoDownloadJobRow> targets =
        <_BackendBinding, VideoDownloadJobRow>{
          for (final VideoDownloadJobRow job in widget.jobs)
            if (_awaitsBackend(job)) _backendBindingOf(job): job,
        };
    _probing = true;
    try {
      final Set<_BackendBinding> offline = <_BackendBinding>{};
      for (final MapEntry<_BackendBinding, VideoDownloadJobRow> target
          in targets.entries) {
        try {
          final VideoDownloadJobDetails details = await loader(target.value);
          if (details.liveDataAbsence ==
              VideoDownloadLiveDataAbsence.backendOffline) {
            offline.add(target.key);
          }
        } on Object {
          // 任务恰好被删等：不对这台后端下结论。
        }
        if (!mounted) return;
      }
      if (!setEquals(offline, _offline)) setState(() => _offline = offline);
    } finally {
      _probing = false;
    }
  }

  /// 没做完、且已经交给下载器的任务：它的进度要靠后端。
  static bool _awaitsBackend(VideoDownloadJobRow job) =>
      job.lifecycle == VideoDownloadJobLifecycle.active &&
      job.stage == VideoDownloadJobStage.download &&
      (job.backendTaskId ?? job.torrentHash ?? '').trim().isNotEmpty;

  void _retryBackends() {
    widget.panel.snapshotSource?.refreshTaskSnapshots();
    unawaited(_probeBackends());
  }

  /// 列表最上方：加载失败、下载器连不上、宿主给的横幅。
  Widget? _buildHeader() {
    final List<Widget> notices = <Widget>[
      if (widget.loadFailed)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            t.error_load_failed,
            style: TextStyle(color: FushiRoleColors.of(context).destructive),
          ),
        ),
      for (final _BackendBinding binding in _offline)
        _BackendOfflineBanner(
          key: ValueKey<String>('download-backend-offline-${binding.$2}'),
          kind: binding.$1,
          onRetry: _retryBackends,
        ),
      ?widget.panel.header,
    ];
    if (notices.isEmpty) return null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: notices,
    );
  }

  @override
  Widget build(BuildContext context) {
    final VideoDownloadJobsPanel panel = widget.panel;
    final Map<String, DownloadTaskEntry> entries = <String, DownloadTaskEntry>{
      for (final DownloadTaskEntry task in panel.additionalTasks) task.id: task,
    };
    for (final VideoDownloadJobRow job in widget.jobs) {
      final bool offline =
          _awaitsBackend(job) && _offline.contains(_backendBindingOf(job));
      final TorrentSnapshot? snapshot = _snapshots[job.jobId];
      final _VideoJobLive live = (
        snapshot: snapshot,
        selectedSizeBytes: _selectedSizes[job.jobId],
        earlyImport: _earlyImportOf(job),
        backendOffline: offline,
      );
      entries[job.jobId] = videoDownloadJobTaskEntry(
        job,
        snapshot: snapshot,
        backendOffline: offline,
        actions: widget.actionsFor(job, snapshot),
        builder: (BuildContext context) =>
            widget.itemBuilder(context, job, live),
      );
    }
    return DownloadTaskBrowser(
      tasks: entries.values.toList(),
      loading: widget.loading,
      onAddTask: panel.onAddTask,
      executionDeviceLabel: panel.executionDeviceLabel,
      onOpenSettings: panel.onOpenSettings,
      onOpenDiscover: panel.onOpenDiscover,
      header: _buildHeader(),
      workFocus: panel.workFocus,
      onClearWorkFocus: panel.onClearWorkFocus,
      onDetailPageChanged: _onDetailPageChanged,
    );
  }
}

/// 下载器连不上：列表照旧显示上次的进度，这里说清是谁连不上并给重试。
///
/// 与设计系统无关：一行提示 + 公共文字按钮。
class _BackendOfflineBanner extends StatelessWidget {
  const _BackendOfflineBanner({
    required this.kind,
    required this.onRetry,
    super.key,
  });

  final String kind;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final String name = switch (kind) {
      QbConnectionConfig.backendEmbedded =>
        t.video_setting_torrent_backend_embedded,
      QbConnectionConfig.backendFushiHost =>
        t.video_setting_torrent_backend_fushi_host,
      _ => t.video_setting_torrent_backend_qb,
    };
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: FushiInlineNotice(
        message: t.download_backend_unreachable(name: name),
        severity: FushiNoticeSeverity.warning,
        actions: <Widget>[
          FushiTextButton(
            key: const ValueKey<String>('download-backend-offline-retry'),
            onPressed: onRetry,
            child: Text(t.retry),
          ),
        ],
      ),
    );
  }
}

/// 一条视频下载任务的卡片：把任务行 + 实时数据翻成 [DownloadTaskCard] 的参数，
/// 列表行与详情（面板 / 整页）都由那张卡画。
class _VideoDownloadJobCard extends StatelessWidget {
  const _VideoDownloadJobCard({
    required this.job,
    required this.live,
    required this.busy,
    required this.detailLoader,
    required this.networkIssue,
    required this.onRetry,
    required this.onResume,
    required this.onPause,
    required this.onPairAudiobook,
    required this.onRelocate,
    required this.onImportWhileDownloading,
    required this.onSetPriority,
    required this.onOpenLocation,
    required this.onDelete,
    super.key,
  });

  final VideoDownloadJobRow job;
  final _VideoJobLive live;
  final bool busy;
  final VideoDownloadJobDetailsLoader? detailLoader;
  final ValueListenable<TorrentNetworkIssue>? networkIssue;

  // 各动作非 null 即可用：可用性由 panel 用与批量槽位同一份判据判好，卡片不再自己
  // 判一遍。已完成任务上 [onResume] / [onPause] 是继续 / 停止做种。
  final VoidCallback? onRetry;
  final VoidCallback? onResume;
  final VoidCallback? onPause;

  /// 非 null 时该任务下完只有孤立音频，行上直接给「补对齐文件」。
  final VoidCallback? onPairAudiobook;
  final VoidCallback? onRelocate;
  final VoidCallback? onImportWhileDownloading;
  final void Function(int priority)? onSetPriority;
  final VoidCallback? onOpenLocation;
  final VoidCallback? onDelete;

  TorrentSnapshot? get _snapshot => live.snapshot;

  /// 状态 / 进度 / 色调的唯一来源：lifecycle 说了算，快照只在它允许的范围里
  /// 细化（BUG-5162）。卡片不再各处自己读 `job.lifecycle` / `snapshot.phase`。
  VideoDownloadJobDisplay get _display =>
      videoDownloadJobDisplay(job, _snapshot);

  /// 数值 -> 档位名。非三档的历史值（理论上不会有，但 DB 不拦）按最接近的一档
  /// 显示，不显示裸数字——用户看到 `优先级 · 7` 只会困惑。
  static String _priorityLabel(int priority) {
    if (priority > 0) return t.download_task_priority_high;
    if (priority < 0) return t.download_task_priority_low;
    return t.download_task_priority_normal;
  }

  String? get _error {
    final String raw = job.lastError?.trim() ?? '';
    return raw.isEmpty ? null : raw;
  }

  @override
  Widget build(BuildContext context) {
    final VideoDownloadJobDisplay display = _display;
    final TorrentSnapshot? snapshot = _snapshot;
    final bool offline = live.backendOffline;
    final bool attention = display.status == DownloadTaskStatus.attention;
    final String status =
        videoDownloadJobDisplayStatusLabel(display) ??
        _lifecycleLabel(job.lifecycle);
    final String? error = _error;
    final bool moving = display.transferring && !offline && snapshot != null;
    return DownloadTaskCard(
      coverUrl: job.coverUrl,
      taskId: job.jobId,
      title: job.title,
      // 视频下载管线只走 torrent 后端（内置引擎 / 外接 qBittorrent）。
      method: DownloadTransferMethod.torrent,
      externalSource: true,
      status: offline
          ? t.download_task_stopped_at(
              percent: '${(display.progress * 100).round()}%',
            )
          : status,
      statusCarriesProgress: offline,
      subtitle: job.resourceTitle?.trim().isNotEmpty ?? false
          ? job.resourceTitle!.trim()
          : (job.year == null ? null : '${job.year}'),
      progress: display.progress,
      speed: moving && snapshot.downRateBps > 0
          ? FushiByteFormat.speed(snapshot.downRateBps.toDouble())
          : !offline && snapshot != null && snapshot.upRateBps > 0
          ? '↑ ${FushiByteFormat.speed(snapshot.upRateBps.toDouble())}'
          : null,
      remaining: moving && display.progress < 1
          ? downloadTaskRemainingLabel(
              amountLeft: snapshot.amountLeft,
              downRateBps: snapshot.downRateBps,
            )
          : null,
      problem: attention
          ? (error == null ? status : videoDownloadErrorSummary(error))
          : null,
      notice: onPairAudiobook != null
          ? t.download_task_audiobook_needs_alignment
          : !attention && error != null
          ? videoDownloadErrorSummary(error)
          : null,
      tone: offline ? DownloadTaskTone.paused : display.tone,
      leading: FushiIcon(_kindIcon),
      metrics: _metrics,
      quickAction: _quickAction,
      menuActions: _menuActions(context),
      busy: busy,
      summary: _buildSummary(context, display),
      detailBuilder: _buildDetail,
    );
  }

  /// 详情正文：BT 任务的分片条 + 总览 / 文件 / 节点 / Tracker。
  Widget _buildDetail(BuildContext context, DownloadTaskDetailFrame frame) {
    final VideoDownloadJobDetailsLoader? loader = detailLoader;
    final List<Widget> rows = <Widget>[
      if (onSetPriority case final void Function(int priority) setPriority)
        DownloadTaskDetailRow(
          label: t.download_task_priority,
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: busy
                ? Text(_priorityLabel(job.priority))
                : FushiOverflowMenu<int>(
                    key: ValueKey<String>(
                      'video-download-job-priority-${job.jobId}',
                    ),
                    tooltip: t.download_task_priority,
                    onSelected: setPriority,
                    items: <PopupMenuEntry<int>>[
                      for (final int priority in const <int>[1, 0, -1])
                        FushiPopupMenuItem<int>(
                          value: priority,
                          label: _priorityLabel(priority),
                          selected: priority == job.priority.sign,
                        ),
                    ],
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(_priorityLabel(job.priority)),
                        const FushiIcon(FushiIcons.dropDown, size: 18),
                      ],
                    ),
                  ),
          ),
        ),
    ];
    if (loader == null) {
      return frame(slivers: <Widget>[SliverList.list(children: rows)]);
    }
    return TorrentTaskDetail(
      key: ValueKey<String>('torrent-task-detail-${job.jobId}'),
      torrentId: (job.backendTaskId ?? job.torrentHash ?? '').trim(),
      identity: (
        job.backendTaskId,
        job.torrentHash,
        job.lifecycle,
        job.stage,
        live.backendOffline,
      ),
      loader: () => loader(job),
      frame: frame,
      overviewRows: rows,
      networkIssue: networkIssue,
    );
  }

  /// 进度条下面：走到哪一步、边下边播、待校验的说明。
  Widget _buildSummary(BuildContext context, VideoDownloadJobDisplay display) {
    final VideoDownloadEarlyImportStatus early = live.earlyImport.status;
    final bool admitted = early == VideoDownloadEarlyImportStatus.admitted;
    final bool placed =
        early == VideoDownloadEarlyImportStatus.placedNotAdmitted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: <Widget>[
        _VideoJobStages(job: job),
        if (admitted || placed)
          _note(
            context,
            key: admitted
                ? 'video-download-job-imported-early-${job.jobId}'
                : 'video-download-job-placed-in-source-${job.jobId}',
            icon: admitted ? FushiIcons.playCircle : FushiIcons.folder,
            text: admitted
                ? t.download_task_imported_early
                : t.download_task_placed_in_source,
            color: admitted
                ? FushiRoleColors.of(context).accent
                : FushiRoleColors.of(context).secondaryLabel,
          ),
        if (display.backendIncomplete)
          _note(
            context,
            key: 'video-download-job-needs-recheck-${job.jobId}',
            icon: FushiIcons.warning,
            text: t.download_task_recheck_hint,
            color: fushiStatusColor(context, FushiStatusTone.warning),
          ),
      ],
    );
  }

  Widget _note(
    BuildContext context, {
    required String key,
    required IconData icon,
    required String text,
    required Color color,
  }) => Row(
    key: ValueKey<String>(key),
    crossAxisAlignment: CrossAxisAlignment.start,
    children: <Widget>[
      FushiIcon(icon, size: 16, color: color),
      const SizedBox(width: 6),
      Expanded(
        child: Text(
          text,
          style: context.fushiType.bodySmall.copyWith(color: color),
        ),
      ),
    ],
  );

  /// 没有封面时行首的内容类型图标。
  IconData get _kindIcon =>
      switch (DownloadTaskKind.values.asNameMap()[job.mediaKind]) {
        DownloadTaskKind.novel => FushiIcons.books,
        DownloadTaskKind.manga => FushiIcons.manga,
        DownloadTaskKind.audiobook => FushiIcons.audiobook,
        DownloadTaskKind.game => FushiIcons.games,
        _ => FushiIcons.video,
      };

  /// 大小、分享率。
  List<DownloadTaskMetric> get _metrics {
    final TorrentSnapshot? value = _snapshot;
    final int? size = value != null && value.totalSizeBytes >= 0
        ? value.totalSizeBytes
        : live.selectedSizeBytes;
    final String? ratio = value == null
        ? null
        : formatShareRatio(
            uploadedBytes: value.uploadedBytes,
            downloadedBytes: value.downloadedBytes,
          );
    return <DownloadTaskMetric>[
      if (size != null) DownloadTaskMetric(label: FushiByteFormat.bytes(size)),
      if (ratio != null && _display.progress >= 1)
        DownloadTaskMetric(label: ratio, tooltip: t.download_task_ratio),
    ];
  }

  /// 行尾主操作：只差对齐文件的有声书 → 补文件；在跑 / 做种 → 暂停；已暂停 →
  /// 继续；出错 → 重试。
  DownloadTaskQuickAction? get _quickAction {
    DownloadTaskQuickAction action(
      String name,
      IconData icon,
      String label,
      VoidCallback onPressed, {
      bool labelled = false,
    }) => DownloadTaskQuickAction(
      key: ValueKey<String>('video-download-job-quick-$name-${job.jobId}'),
      icon: icon,
      tooltip: label,
      onPressed: busy ? null : onPressed,
      labelled: labelled,
    );
    if (onPairAudiobook case final VoidCallback pair) {
      return action(
        'pair',
        FushiIcons.libraryAdd,
        t.download_task_audiobook_pair,
        pair,
        labelled: true,
      );
    }
    if (onPause case final VoidCallback pause) {
      return action('pause', FushiIcons.pause, t.download_task_pause, pause);
    }
    if (onResume case final VoidCallback resume) {
      return action('resume', FushiIcons.play, t.download_task_resume, resume);
    }
    if (onRetry case final VoidCallback retry) {
      return action('retry', FushiIcons.refresh, t.retry, retry);
    }
    return null;
  }

  /// 「⋯」菜单与详情里的按钮。busy 时整组不给。
  List<DownloadTaskMenuAction> _menuActions(BuildContext context) {
    if (busy) return const <DownloadTaskMenuAction>[];
    return <DownloadTaskMenuAction>[
      if (onImportWhileDownloading case final VoidCallback play)
        DownloadTaskMenuAction(
          id: 'import-early',
          icon: FushiIcons.playCircle,
          label: t.download_task_import_early,
          onSelected: play,
          emphasized: true,
        ),
      // 主操作位给了「补对齐文件」：暂停 / 继续做种挪进菜单。
      if (onPairAudiobook != null && onPause != null)
        DownloadTaskMenuAction(
          id: 'pause',
          icon: FushiIcons.pause,
          label: t.download_task_pause,
          onSelected: onPause!,
        ),
      if (onPairAudiobook != null && onResume != null)
        DownloadTaskMenuAction(
          id: 'resume',
          icon: FushiIcons.play,
          label: t.download_task_resume,
          onSelected: onResume!,
        ),
      if (onRelocate case final VoidCallback relocate)
        DownloadTaskMenuAction(
          id: 'relocate',
          icon: FushiIcons.moveFile,
          label: t.download_task_relocate,
          onSelected: relocate,
        ),
      if (onOpenLocation case final VoidCallback open)
        DownloadTaskMenuAction(
          id: 'open-location',
          icon: FushiIcons.folderOpen,
          label: t.download_task_open_location,
          onSelected: open,
        ),
      if (onSetPriority case final void Function(int priority) setPriority)
        for (final int priority in const <int>[1, 0, -1])
          DownloadTaskMenuAction(
            id: 'priority-$priority',
            icon: FushiIcons.flag,
            label: '${t.download_task_priority} · ${_priorityLabel(priority)}',
            selected: priority == job.priority.sign,
            menuOnly: true,
            onSelected: () => setPriority(priority),
          ),
      if (_error != null)
        DownloadTaskMenuAction(
          id: 'error-detail',
          icon: FushiIcons.error,
          label: t.download_task_error_detail_title,
          onSelected: () => unawaited(_showErrorDetail(context)),
        ),
      if (onDelete case final VoidCallback delete)
        DownloadTaskMenuAction(
          id: 'delete',
          icon: FushiIcons.delete,
          label: t.download_task_delete,
          onSelected: delete,
          destructive: true,
        ),
    ];
  }

  /// Shows the untouched raw `lastError` diagnostics in a copyable dialog.
  Future<void> _showErrorDetail(BuildContext context) async {
    final String raw = job.lastError?.trim() ?? '';
    if (raw.isEmpty) return;
    await showAppDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        final ThemeData theme = Theme.of(dialogContext);
        return FushiAlertDialog(
          key: const ValueKey<String>('video-download-job-error-detail-dialog'),
          title: Text(t.download_task_error_detail_title),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    videoDownloadErrorSummary(raw),
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 12),
                  FushiSelectableText(
                    raw,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: <Widget>[
            FushiTextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: raw));
                if (dialogContext.mounted) {
                  ScaffoldMessenger.maybeOf(dialogContext)?.showSnackBar(
                    FushiSnackBar(content: Text(t.download_task_error_copied)),
                  );
                }
              },
              icon: const FushiIcon(Icons.copy, size: 18),
              label: Text(t.copy),
            ),
            FushiTextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(t.dialog_close),
            ),
          ],
        );
      },
    );
  }

  static String _lifecycleLabel(String lifecycle) => switch (lifecycle) {
    VideoDownloadJobLifecycle.active => t.download_task_lifecycle_active,
    VideoDownloadJobLifecycle.needsAttention =>
      t.download_task_lifecycle_needs_attention,
    VideoDownloadJobLifecycle.completed => t.download_task_lifecycle_completed,
    VideoDownloadJobLifecycle.failed => t.download_task_lifecycle_failed,
    VideoDownloadJobLifecycle.cancelled => t.download_task_lifecycle_cancelled,
    _ => lifecycle,
  };
}

/// 一条任务要走的几步与此刻在哪一步。
///
/// 视频任务走完整的 下载 → 整理 → 字幕 → 入库 → 刮削；别的内容类型只跑其中一部分、
/// 行上没有记是哪几步，所以只写当前这一步，不画走不到的步骤。
///
/// 与设计系统无关：纯文字排版。
class _VideoJobStages extends StatelessWidget {
  const _VideoJobStages({required this.job});

  final VideoDownloadJobRow job;

  @override
  Widget build(BuildContext context) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final bool completed = job.lifecycle == VideoDownloadJobLifecycle.completed;
    final int current = VideoDownloadJobStage.values.indexOf(job.stage);
    final List<String> stages = videoDownloadJobDiscoveryKind(job) == null
        ? <String>[
            for (final String stage in VideoDownloadJobStage.values)
              if (stage != VideoDownloadJobStage.enqueue || stage == job.stage)
                stage,
          ]
        : <String>[job.stage];
    final TextStyle style = context.fushiType.labelLarge;
    return Wrap(
      key: ValueKey<String>('video-download-job-stages-${job.jobId}'),
      spacing: 16,
      runSpacing: 4,
      alignment: WrapAlignment.spaceBetween,
      children: <Widget>[
        for (final String stage in stages)
          Text(
            videoDownloadStageLabel(stage),
            style:
                !completed &&
                    VideoDownloadJobStage.values.indexOf(stage) == current
                ? style.copyWith(
                    color: roles.accent,
                    fontWeight: FontWeight.w700,
                  )
                : completed ||
                      VideoDownloadJobStage.values.indexOf(stage) < current
                ? style
                : style.copyWith(color: roles.secondaryLabel),
          ),
      ],
    );
  }
}

/// 「还要多久」的本地化写法：不到一分钟报秒，一天以内报到分钟。算不出（没有速度、
/// 大小未知、超过 100 天）返回 null。
String? downloadTaskRemainingLabel({
  required int amountLeft,
  required int downRateBps,
}) {
  if (amountLeft <= 0 || downRateBps <= 0) return null;
  final Duration left = Duration(seconds: (amountLeft / downRateBps).ceil());
  if (left > kTorrentEtaDisplayCap) return null;
  if (left.inMinutes < 1) {
    return t.srs_browse_history_seconds(n: left.inSeconds);
  }
  final int minutes = (left.inSeconds / 60).round();
  if (minutes < 60) return t.stat_format_minutes(n: minutes);
  if (minutes < 60 * 24) {
    final int rest = minutes % 60;
    return rest == 0
        ? t.stat_format_hours(n: minutes ~/ 60)
        : t.stat_format_hours_minutes(h: minutes ~/ 60, m: rest);
  }
  return t.stat_format_days(n: (minutes / (60 * 24)).round());
}

typedef _VideoJobBatchItem = ({
  VideoDownloadJobRow job,
  TorrentSnapshot? snapshot,
});

/// 统一列表批量暂停 / 继续的整批执行（HBK-AUDIT-025）。
///
/// 逐条执行时每条做种 / 恢复动作都要把整个后端的种子列一遍、再各刷新一次
/// 面板：N 条选中 × M 颗种子。这里按 [videoDownloadJobPauseTarget] /
/// [videoDownloadJobResumeTarget]（与单条槽位同一判据）分流：做种与恢复生命周期
/// 各自整批交给来源一次（后端只枚举一次），停持久流程（cancel 不枚举后端）逐条；
/// 整批结束只刷新一次快照。
final class _VideoJobToggleBatchGroup
    implements DownloadTaskBatchGroup<_VideoJobBatchItem> {
  _VideoJobToggleBatchGroup(this._state);

  final _VideoDownloadJobsPanelState _state;

  @override
  bool handlesBatchAction(DownloadBatchAction action) =>
      action == DownloadBatchAction.pause ||
      action == DownloadBatchAction.resume;

  @override
  Future<List<DownloadTaskBatchFailure?>> runBatch(
    DownloadBatchAction action,
    List<_VideoJobBatchItem> items,
  ) async {
    final VideoDownloadJobsPanel widget = _state.widget;
    final List<DownloadTaskBatchFailure?> results =
        List<DownloadTaskBatchFailure?>.filled(items.length, null);
    final Map<VideoDownloadJobToggleTarget, List<int>> byTarget =
        <VideoDownloadJobToggleTarget, List<int>>{};
    for (int i = 0; i < items.length; i++) {
      final _VideoJobBatchItem item = items[i];
      final VideoDownloadJobToggleTarget? target =
          action == DownloadBatchAction.pause
          ? videoDownloadJobPauseTarget(item.job, item.snapshot)
          : videoDownloadJobResumeTarget(item.job, item.snapshot);
      if (target == null) {
        results[i] = DownloadTaskBatchFailure(
          StateError('${action.name} is not available for ${item.job.jobId}'),
          StackTrace.current,
        );
        continue;
      }
      byTarget.putIfAbsent(target, () => <int>[]).add(i);
    }
    try {
      for (final MapEntry<VideoDownloadJobToggleTarget, List<int>> entry
          in byTarget.entries) {
        final List<int> indexes = entry.value;
        if (action == DownloadBatchAction.pause &&
            entry.key == VideoDownloadJobToggleTarget.lifecycle) {
          await _runEach(widget.onCancel, items, indexes, results);
          continue;
        }
        final VideoDownloadJobsBatchAction? batch =
            action == DownloadBatchAction.pause
            ? widget.onPauseSeeding
            : (entry.key == VideoDownloadJobToggleTarget.lifecycle
                  ? widget.onResume
                  : widget.onResumeSeeding);
        await _runBatched(batch, items, indexes, results);
      }
    } finally {
      if (_state.mounted) _state._snapshotRefresh.value++;
    }
    return results;
  }

  static Future<void> _runEach(
    VideoDownloadJobAction? action,
    List<_VideoJobBatchItem> items,
    List<int> indexes,
    List<DownloadTaskBatchFailure?> results,
  ) async {
    for (final int i in indexes) {
      try {
        if (action == null) throw StateError('action is not configured');
        await action(items[i].job);
      } on Object catch (error, stackTrace) {
        results[i] = DownloadTaskBatchFailure(error, stackTrace);
      }
    }
  }

  static Future<void> _runBatched(
    VideoDownloadJobsBatchAction? batch,
    List<_VideoJobBatchItem> items,
    List<int> indexes,
    List<DownloadTaskBatchFailure?> results,
  ) async {
    try {
      if (batch == null) throw StateError('action is not configured');
      final Map<String, Object> failures = await batch(<VideoDownloadJobRow>[
        for (final int i in indexes) items[i].job,
      ]);
      for (final int i in indexes) {
        final Object? failure = failures[items[i].job.jobId];
        if (failure != null) {
          results[i] = DownloadTaskBatchFailure(failure, StackTrace.empty);
        }
      }
    } on Object catch (error, stackTrace) {
      for (final int i in indexes) {
        results[i] = DownloadTaskBatchFailure(error, stackTrace);
      }
    }
  }
}
