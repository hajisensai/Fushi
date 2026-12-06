export 'package:fushi_engine/sync/downloads/host_download_host.dart'
    show videoDownloadJobCanResume, videoDownloadJobCanSetPriority;

import 'dart:async';

import 'package:fushi/src/media/downloads/download_batch.dart';
import 'package:fushi/src/media/downloads/download_source_method.dart';
import 'package:fushi/src/media/downloads/download_task_entry.dart';
import 'package:fushi/src/media/downloads/download_task_card.dart';
import 'package:fushi/src/media/downloads/download_task_browser.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/downloads/download_task_delete_confirm.dart';
import 'package:flutter/services.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        FushiDatabase,
        VideoDownloadJobFileRow,
        VideoDownloadJobLifecycle,
        VideoDownloadJobRow,
        VideoDownloadJobStage;
import 'package:fushi/src/media/discovery/discovery_labels.dart';
import 'package:fushi_engine/sync/downloads/host_download_host.dart'
    show videoDownloadJobCanResume, videoDownloadJobCanSetPriority;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_task_display.dart';
import 'package:fushi/src/media/video/download/video_download_error_presentation.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show
        VideoDownloadEarlyImportStatus,
        VideoDownloadTaskSnapshotSource,
        videoDownloadJobCanRelocate,
        videoDownloadJobEarlyImport,
        videoDownloadJobHasLibraryEntries;
import 'package:fushi_engine/media/video/download/video_download_organization.dart';
import 'package:fushi/src/utils/misc/reveal_in_file_manager.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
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
export 'package:fushi/src/media/downloads/download_task_delete_confirm.dart'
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

/// 一条视频下载任务行 → 统一任务列表条目（[snapshot] 是后端实时观测，没有时按
/// 持久生命周期判状态）。下载页与侧栏下载速览共用这一份映射
/// （见 `download_task_sources.dart`）。
DownloadTaskEntry videoDownloadJobTaskEntry(
  VideoDownloadJobRow job, {
  required WidgetBuilder builder,
  TorrentSnapshot? snapshot,
  DownloadTaskActions actions = DownloadTaskActions.none,
}) {
  final DownloadTaskKind kind =
      DownloadTaskKind.values.asNameMap()[job.mediaKind] ??
      DownloadTaskKind.video;
  final DownloadTaskStatus status = switch (job.lifecycle) {
    VideoDownloadJobLifecycle.completed => DownloadTaskStatus.completed,
    VideoDownloadJobLifecycle.cancelled => DownloadTaskStatus.cancelled,
    VideoDownloadJobLifecycle.failed ||
    VideoDownloadJobLifecycle.needsAttention => DownloadTaskStatus.attention,
    _ => switch (snapshot?.phase) {
      TorrentPhase.paused => DownloadTaskStatus.paused,
      TorrentPhase.queued => DownloadTaskStatus.queued,
      TorrentPhase.error => DownloadTaskStatus.attention,
      _ => DownloadTaskStatus.active,
    },
  };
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
    status: status,
    createdAt: job.createdAt,
    progress: snapshot?.progress ?? videoDownloadJobComparableProgress(job),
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
    seeding: snapshot != null && snapshot.phase == TorrentPhase.seeding,
    downRateBps: snapshot?.downRateBps,
    upRateBps: snapshot?.upRateBps,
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

/// 调整单个任务的排队优先级。数值越大越先被取走（DAO 侧 `priority DESC`）。
typedef VideoDownloadJobPriorityAction =
    Future<void> Function(VideoDownloadJobRow job, int priority);

/// 任务列表的排序维度（会话级，不落偏好——列表通常几十条，切换成本为零）。
enum VideoDownloadJobSort { createdDesc, titleAsc, progressDesc, statusGroup }

/// [VideoDownloadJobSort.statusGroup] 的分组次序：越需要用户看的越靠前。
int videoDownloadLifecycleRank(String lifecycle) => switch (lifecycle) {
  VideoDownloadJobLifecycle.needsAttention => 0,
  VideoDownloadJobLifecycle.failed => 1,
  VideoDownloadJobLifecycle.active => 2,
  VideoDownloadJobLifecycle.cancelled => 3,
  VideoDownloadJobLifecycle.completed => 4,
  _ => 5,
};

/// 任务在没有实时后端快照时的可比进度：完成恒 1，否则用持久的阶段进度。
double videoDownloadJobComparableProgress(VideoDownloadJobRow job) =>
    job.lifecycle == VideoDownloadJobLifecycle.completed
    ? 1
    : job.stageProgress.clamp(0, 1).toDouble();

/// 按 [sort] 返回新的有序列表。纯函数，稳定 tiebreak 用 createdAt 倒序 + jobId。
List<VideoDownloadJobRow> sortedVideoDownloadJobs(
  List<VideoDownloadJobRow> jobs,
  VideoDownloadJobSort sort,
) {
  int byCreatedDesc(VideoDownloadJobRow a, VideoDownloadJobRow b) {
    final int byCreated = b.createdAt.compareTo(a.createdAt);
    return byCreated != 0 ? byCreated : a.jobId.compareTo(b.jobId);
  }

  final List<VideoDownloadJobRow> out = List<VideoDownloadJobRow>.of(jobs);
  switch (sort) {
    case VideoDownloadJobSort.createdDesc:
      out.sort(byCreatedDesc);
    case VideoDownloadJobSort.titleAsc:
      out.sort((VideoDownloadJobRow a, VideoDownloadJobRow b) {
        final int byTitle = a.title.toLowerCase().compareTo(
          b.title.toLowerCase(),
        );
        return byTitle != 0 ? byTitle : byCreatedDesc(a, b);
      });
    case VideoDownloadJobSort.progressDesc:
      out.sort((VideoDownloadJobRow a, VideoDownloadJobRow b) {
        final int byProgress = videoDownloadJobComparableProgress(
          b,
        ).compareTo(videoDownloadJobComparableProgress(a));
        return byProgress != 0 ? byProgress : byCreatedDesc(a, b);
      });
    case VideoDownloadJobSort.statusGroup:
      out.sort((VideoDownloadJobRow a, VideoDownloadJobRow b) {
        final int byRank = videoDownloadLifecycleRank(
          a.lifecycle,
        ).compareTo(videoDownloadLifecycleRank(b.lifecycle));
        return byRank != 0 ? byRank : byCreatedDesc(a, b);
      });
  }
  return out;
}

/// 搜索过滤：标题与资源发布名任一命中即留（与库页同一套归一化口径，全角/
/// 片假名/标点差异不挡命中）。纯函数。
List<VideoDownloadJobRow> filterVideoDownloadJobs(
  List<VideoDownloadJobRow> jobs,
  String query,
) => filterByMediaSearch(
  jobs,
  query,
  (VideoDownloadJobRow job) => <String>[
    job.title,
    if (job.resourceTitle?.trim().isNotEmpty ?? false) job.resourceTitle!,
  ],
);

/// 任务列表的类型筛选档位（BUG-1937；会话级，不落偏好，同 [VideoDownloadJobSort]）。
///
/// [video] 之外的四档与 [DiscoveryMediaKind] 一一对应——`video_download_jobs.mediaKind`
/// 的值域按 organizationPolicy 分治：视频任务放 `VideoMetadataMediaKind.name`
/// （movie/tv），发现域手动任务放 `DiscoveryMediaKind.name`。
enum VideoDownloadJobKindFilter {
  all(null),
  video(null),
  novel(DiscoveryMediaKind.novel),
  audiobook(DiscoveryMediaKind.audiobook),
  game(DiscoveryMediaKind.game),
  manga(DiscoveryMediaKind.manga);

  const VideoDownloadJobKindFilter(this.discoveryKind);

  /// 对应的发现域；[all] 与 [video] 没有。
  final DiscoveryMediaKind? discoveryKind;
}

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

/// 类型筛选（纯函数）。
List<VideoDownloadJobRow> filterVideoDownloadJobsByKind(
  List<VideoDownloadJobRow> jobs,
  VideoDownloadJobKindFilter filter,
) => switch (filter) {
  VideoDownloadJobKindFilter.all => jobs,
  VideoDownloadJobKindFilter.video => <VideoDownloadJobRow>[
    for (final VideoDownloadJobRow job in jobs)
      if (videoDownloadJobDiscoveryKind(job) == null) job,
  ],
  _ => <VideoDownloadJobRow>[
    for (final VideoDownloadJobRow job in jobs)
      if (videoDownloadJobDiscoveryKind(job) == filter.discoveryKind) job,
  ],
};

/// 类型筛选档位的用户可见名（发现域四档复用 [discoveryMediaKindLabel]）。
String videoDownloadJobKindFilterLabel(VideoDownloadJobKindFilter filter) =>
    switch (filter) {
      VideoDownloadJobKindFilter.all => t.download_task_kind_all,
      VideoDownloadJobKindFilter.video => t.anime_download_kind_video,
      _ => discoveryMediaKindLabel(filter.discoveryKind!),
    };

/// Compact task surface for schema-v78 durable video downloads.
///
/// Retrying and cancelling are deliberately action ports rather than direct DB
/// writes. The pipeline owns lease release, backend cancellation and restart
/// reconciliation, so callers should wire these callbacks to that service.
class VideoDownloadJobsPanel extends StatefulWidget {
  const VideoDownloadJobsPanel({
    required this.store,
    super.key,
    this.onRetry,
    this.onResume,
    this.onCancel,
    this.onPauseSeeding,
    this.onResumeSeeding,
    this.onOpenDetails,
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
    this.lifecycleLabel,
    this.stageLabel,
    this.unified = false,
    this.additionalTasks = const <DownloadTaskEntry>[],
    this.onAddTask,
    this.executionDeviceLabel,
    this.onOpenExecutionSettings,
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
    VideoDownloadJobAction? onOpenDetails,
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
    String Function(String lifecycle)? lifecycleLabel,
    String Function(String stage)? stageLabel,
    bool unified = false,
    List<DownloadTaskEntry> additionalTasks = const <DownloadTaskEntry>[],
    VoidCallback? onAddTask,
    String? executionDeviceLabel,
    VoidCallback? onOpenExecutionSettings,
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
    onOpenDetails: onOpenDetails,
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
    lifecycleLabel: lifecycleLabel,
    stageLabel: stageLabel,
    unified: unified,
    additionalTasks: additionalTasks,
    onAddTask: onAddTask,
    executionDeviceLabel: executionDeviceLabel,
    onOpenExecutionSettings: onOpenExecutionSettings,
    header: header,
    workFocus: workFocus,
    onClearWorkFocus: onClearWorkFocus,
  );

  /// 统一列表顶部随列表滚动的一块（网络问题横幅等）。
  final Widget? header;

  /// 统一列表只看某部作品的任务（见 [DownloadTaskBrowser.workFocus]）。
  final DownloadTaskWorkFocus? workFocus;
  final VoidCallback? onClearWorkFocus;

  /// 统一列表（[unified]）的添加任务入口：给了就挂 FAB / 空状态按钮。
  final VoidCallback? onAddTask;

  /// 新任务的执行设备（null = 本机），统一列表汇总 hero 的设备 chip 用。
  final String? executionDeviceLabel;
  final VoidCallback? onOpenExecutionSettings;

  final bool unified;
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
  final VideoDownloadJobAction? onOpenDetails;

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

  /// Optional localization hooks. The persisted values remain visible by
  /// default, which is useful for diagnosing a stopped pipeline stage.
  final String Function(String lifecycle)? lifecycleLabel;
  final String Function(String stage)? stageLabel;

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
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  String _searchQuery = '';
  VideoDownloadJobSort _sort = VideoDownloadJobSort.createdDesc;
  VideoDownloadJobKindFilter _kindFilter = VideoDownloadJobKindFilter.all;

  @override
  void initState() {
    super.initState();
    _jobs = widget.store.watchJobs();
  }

  @override
  void dispose() {
    _snapshotRefresh.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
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
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    // 统一任务列表直接落在外壳背景上（不铺 surface 实底，否则浏览页的外壳
    // 渐变在下载页被整块盖白、只在标题栏一条露出来）。
    return ColoredBox(
      color: widget.unified ? const Color(0x00000000) : colors.surface,
      child: StreamBuilder<List<VideoDownloadJobRow>>(
        stream: _jobs,
        builder:
            (
              BuildContext context,
              AsyncSnapshot<List<VideoDownloadJobRow>> snapshot,
            ) {
              if (widget.unified) {
                // 加载失败提示与宿主给的横幅进列表顶部（随列表滚到浮动头部之下）。
                final Widget? header =
                    snapshot.hasError || widget.header != null
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (snapshot.hasError) Text(t.error_load_failed),
                          if (widget.header != null) widget.header!,
                        ],
                      )
                    : null;
                return Column(
                  children: <Widget>[
                    Expanded(
                      key: const ValueKey<String>('unified-download-tasks'),
                      child: _buildJobList(
                        snapshot.data ?? const <VideoDownloadJobRow>[],
                        header: header,
                        // 首个快照未到且别的来源也还没东西：画骨架，不闪「暂无任务」。
                        loading:
                            !snapshot.hasData &&
                            !snapshot.hasError &&
                            widget.additionalTasks.isEmpty,
                      ),
                    ),
                  ],
                );
              }
              if (snapshot.hasError) {
                return _MessageState(
                  icon: Icons.error_outline,
                  message: t.error_load_failed,
                );
              }
              if (!snapshot.hasData) {
                return const FushiLoadingView();
              }
              final List<VideoDownloadJobRow> jobs = snapshot.data!;
              if (jobs.isEmpty) {
                return _MessageState(
                  icon: Icons.downloading_outlined,
                  message: t.anime_download_no_tasks,
                );
              }
              final List<VideoDownloadJobRow> visible = sortedVideoDownloadJobs(
                filterVideoDownloadJobsByKind(
                  filterVideoDownloadJobs(jobs, _searchQuery),
                  _kindFilter,
                ),
                _sort,
              );
              return Column(
                children: <Widget>[
                  _buildToolbar(),
                  Expanded(
                    child: visible.isEmpty
                        ? _MessageState(
                            icon: Icons.search_off,
                            message: t.download_task_no_match,
                          )
                        : _buildJobList(visible),
                  ),
                ],
              );
            },
      ),
    );
  }

  /// 任务列表上方的搜索 + 类型筛选 + 排序工具条（只在真有任务时出现）。
  ///
  /// 宽度不足 [_kToolbarSingleRowMinWidth] 时分两行：搜索框独占一行，筛选/排序
  /// 靠右另起一行。BUG-1937 加类型筛选前，360 逻辑像素宽的单行只剩几十像素余量，
  /// 再放一个控件就右溢出；把搜索框挤成几十像素也不是能用的东西。
  Widget _buildToolbar() {
    final Widget search = FushiSearchField(
      fieldKey: const ValueKey<String>('video-download-job-search'),
      controller: _searchController,
      focusNode: _searchFocusNode,
      hintText: t.download_task_search_hint,
      onChanged: (String value) => setState(() => _searchQuery = value),
      onSubmitted: (String value) => setState(() => _searchQuery = value),
      onClear: () => setState(() => _searchQuery = ''),
    );
    // 类型筛选走纯图标（不像排序那样带文字）：筛选中换实心图标 + 主色，
    // tooltip 报当前档位；具体档位在菜单里有勾选态。
    final Widget kind = FushiOverflowMenu<VideoDownloadJobKindFilter>(
      key: const ValueKey<String>('video-download-job-kind'),
      tooltip: _kindFilter == VideoDownloadJobKindFilter.all
          ? t.download_task_kind_filter
          : '${t.download_task_kind_filter} · '
                '${videoDownloadJobKindFilterLabel(_kindFilter)}',
      iconWidget: _kindFilter == VideoDownloadJobKindFilter.all
          ? const FushiIcon(Icons.filter_list)
          : FushiIcon(
              Icons.filter_alt,
              color: Theme.of(context).colorScheme.primary,
            ),
      onSelected: (VideoDownloadJobKindFilter value) =>
          setState(() => _kindFilter = value),
      items: <PopupMenuEntry<VideoDownloadJobKindFilter>>[
        for (final VideoDownloadJobKindFilter value
            in VideoDownloadJobKindFilter.values)
          FushiPopupMenuItem<VideoDownloadJobKindFilter>(
            value: value,
            label: videoDownloadJobKindFilterLabel(value),
            selected: _kindFilter == value,
          ),
      ],
    );
    final Widget sort = FushiOverflowMenu<VideoDownloadJobSort>(
      key: const ValueKey<String>('video-download-job-sort'),
      tooltip: t.sort_by,
      onSelected: (VideoDownloadJobSort value) => setState(() => _sort = value),
      items: <PopupMenuEntry<VideoDownloadJobSort>>[
        for (final VideoDownloadJobSort value in VideoDownloadJobSort.values)
          FushiPopupMenuItem<VideoDownloadJobSort>(
            value: value,
            label: _sortLabel(value),
            selected: _sort == value,
          ),
      ],
      child: FushiOutlinedButton.icon(
        // 外层菜单接管点击；onPressed 必须为 null 才不吞菜单手势。
        onPressed: null,
        // 菜单触发器：布局边界即可视胶囊，状态层与胶囊同形（FushiShapedMenuTrigger）。
        style: kFushiMenuTriggerButtonStyle,
        icon: const FushiIcon(Icons.sort, size: 18),
        label: Text(_sortLabel(_sort)),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          if (constraints.maxWidth < _kToolbarSingleRowMinWidth) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                search,
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[kind, const SizedBox(width: 4), sort],
                ),
              ],
            );
          }
          return Row(
            children: <Widget>[
              Expanded(child: search),
              const SizedBox(width: 8),
              kind,
              const SizedBox(width: 4),
              sort,
            ],
          );
        },
      ),
    );
  }

  /// 工具条单行布局的最小宽度；再窄就分两行（见 [_buildToolbar]）。
  static const double _kToolbarSingleRowMinWidth = 480;

  static String _sortLabel(VideoDownloadJobSort sort) => switch (sort) {
    VideoDownloadJobSort.createdDesc => t.download_task_sort_created,
    VideoDownloadJobSort.titleAsc => t.sort_title,
    VideoDownloadJobSort.progressDesc => t.download_task_sort_progress,
    VideoDownloadJobSort.statusGroup => t.download_task_sort_status,
  };

  Widget _buildJobList(
    List<VideoDownloadJobRow> jobs, {
    bool loading = false,
    Widget? header,
  }) {
    return _VideoDownloadJobList(
      jobs: jobs,
      loading: loading,
      header: header,
      workFocus: widget.workFocus,
      onClearWorkFocus: widget.onClearWorkFocus,
      onAddTask: widget.onAddTask,
      executionDeviceLabel: widget.executionDeviceLabel,
      onOpenExecutionSettings: widget.onOpenExecutionSettings,
      unified: widget.unified,
      additionalTasks: widget.additionalTasks,
      snapshotSource: widget.snapshotSource,
      selectedSizeLoader: widget.selectedSizeLoader,
      admittedLoader: widget.admittedLoader,
      actionsFor: _entryActions,
      snapshotRefresh: _snapshotRefresh,
      itemBuilder:
          (
            BuildContext context,
            VideoDownloadJobRow job,
            TorrentSnapshot? snapshot,
            int? selectedSizeBytes,
            _EarlyImportView earlyImport,
          ) => _VideoDownloadJobCard(
            compact: widget.unified,
            key: ValueKey<String>('video-download-job-${job.jobId}'),
            job: job,
            snapshot: snapshot,
            selectedSizeBytes: selectedSizeBytes,
            busy: _busyJobIds.contains(job.jobId),
            onRetry: widget.onRetry == null
                ? null
                : () => _runAction(job, widget.onRetry!),
            onResume: switch (_resumeActionFor(job, snapshot)) {
              final VideoDownloadJobAction action => () => _runAction(
                job,
                action,
              ),
              null => null,
            },
            onCancel: switch (_pauseActionFor(job, snapshot)) {
              final VideoDownloadJobAction action => () => _runAction(
                job,
                action,
              ),
              null => null,
            },
            onOpenDetails: widget.onOpenDetails == null
                ? null
                : () => _runAction(job, widget.onOpenDetails!),
            onPairAudiobook:
                widget.onPairAudiobook == null ||
                    !videoDownloadJobNeedsAudiobookPairing(job)
                ? null
                : () => _runAction(job, widget.onPairAudiobook!),
            onRelocate:
                widget.onRelocate == null || !videoDownloadJobCanRelocate(job)
                ? null
                : () => _runAction(job, widget.onRelocate!),
            earlyImportStatus: earlyImport.status,
            onImportWhileDownloading:
                widget.onImportWhileDownloading == null ||
                    !earlyImport.canRequest
                ? null
                : () => _runAction(job, widget.onImportWhileDownloading!),
            onSetPriority: widget.onSetPriority == null
                ? null
                : (int priority) => _runAction(
                    job,
                    (VideoDownloadJobRow row) =>
                        widget.onSetPriority!(row, priority),
                  ),
            // Mobile has no file-manager reveal contract; the action would
            // always fail, so it is not offered there.
            onOpenLocation:
                widget.locationLoader == null || currentRevealHost() == null
                ? null
                : () => _openLocation(job),
            onDelete: widget.onDelete == null
                ? null
                : () => _confirmDelete(job),
            lifecycleLabel: widget.lifecycleLabel,
            stageLabel: widget.stageLabel,
          ),
    );
  }
}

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
      TorrentSnapshot? snapshot,
      int? selectedSizeBytes,
      _EarlyImportView earlyImport,
    );

class _VideoDownloadJobList extends StatefulWidget {
  const _VideoDownloadJobList({
    required this.jobs,
    required this.snapshotSource,
    required this.selectedSizeLoader,
    required this.admittedLoader,
    required this.itemBuilder,
    required this.actionsFor,
    required this.snapshotRefresh,
    required this.unified,
    required this.additionalTasks,
    this.loading = false,
    this.onAddTask,
    this.executionDeviceLabel,
    this.onOpenExecutionSettings,
    this.header,
    this.workFocus,
    this.onClearWorkFocus,
  });

  final Widget? header;
  final DownloadTaskWorkFocus? workFocus;
  final VoidCallback? onClearWorkFocus;
  final bool loading;
  final VoidCallback? onAddTask;
  final String? executionDeviceLabel;
  final VoidCallback? onOpenExecutionSettings;

  /// 统一列表里一条 video job 支持的批量动作，由 panel 按注入的回调组装。
  /// 带上实时快照：已完成任务能否暂停 / 继续做种取决于后端种子状态。
  final DownloadTaskActions Function(
    VideoDownloadJobRow job,
    TorrentSnapshot? snapshot,
  )
  actionsFor;

  /// 暂停 / 继续完成后触发，立刻重读后端快照（不等下一轮定时刷新）。
  final Listenable snapshotRefresh;

  final bool unified;
  final List<DownloadTaskEntry> additionalTasks;
  final List<VideoDownloadJobRow> jobs;
  final VideoDownloadTaskSnapshotSource? snapshotSource;
  final VideoDownloadJobSelectedSizeLoader? selectedSizeLoader;
  final VideoDownloadJobAdmittedLoader? admittedLoader;
  final _VideoDownloadJobItemBuilder itemBuilder;

  @override
  State<_VideoDownloadJobList> createState() => _VideoDownloadJobListState();
}

class _VideoDownloadJobListState extends State<_VideoDownloadJobList> {
  /// 实时快照订阅（管线的快照总线）：有订阅时总线按节拍轮询，本列表不自建 Timer。
  StreamSubscription<Map<String, TorrentSnapshot>>? _snapshotSubscription;
  bool _tickerEnabled = true;
  Map<String, TorrentSnapshot> _snapshots = const <String, TorrentSnapshot>{};
  Map<String, int> _selectedSizes = const <String, int>{};

  /// 库里真有条目的任务 id；null = 还没读到（读到之前不下「已入库」的结论）。
  Set<String>? _admittedJobIds;

  @override
  void initState() {
    super.initState();
    widget.snapshotRefresh.addListener(_onSnapshotRefreshRequested);
    _loadSelectedSizesOnce();
    _loadAdmittedOnce();
  }

  void _onSnapshotRefreshRequested() {
    widget.snapshotSource?.refreshTaskSnapshots();
    // 动作（含边下边播重试入库）做完会触发刷新：条目状态跟着重读。
    _loadAdmittedOnce();
  }

  /// 边下边播在这条任务行上的显示与可用性：判据只有
  /// [videoDownloadJobEarlyImport]，这里只负责把「库里有没有条目」喂给它。
  _EarlyImportView _earlyImportOf(VideoDownloadJobRow job) {
    if (widget.admittedLoader == null) {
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
    final VideoDownloadJobAdmittedLoader? loader = widget.admittedLoader;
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
    final bool enabled = TickerMode.of(context);
    if (enabled != _tickerEnabled || _snapshotSubscription == null) {
      _tickerEnabled = enabled;
      _resubscribe();
    }
  }

  @override
  void didUpdateWidget(_VideoDownloadJobList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.snapshotRefresh, widget.snapshotRefresh)) {
      oldWidget.snapshotRefresh.removeListener(_onSnapshotRefreshRequested);
      widget.snapshotRefresh.addListener(_onSnapshotRefreshRequested);
    }
    final bool jobsChanged =
        _jobIdentity(oldWidget.jobs) != _jobIdentity(widget.jobs);
    if (oldWidget.snapshotSource != widget.snapshotSource || jobsChanged) {
      _resubscribe();
    }
    if (oldWidget.selectedSizeLoader != widget.selectedSizeLoader ||
        jobsChanged) {
      _loadSelectedSizesOnce();
    }
    if (oldWidget.admittedLoader != widget.admittedLoader || jobsChanged) {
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
    unawaited(_snapshotSubscription?.cancel());
    _snapshotSubscription = null;
    final VideoDownloadTaskSnapshotSource? source = widget.snapshotSource;
    if (source == null) {
      _snapshots = const <String, TorrentSnapshot>{};
      return;
    }
    if (!_tickerEnabled) return;
    _snapshotSubscription = source.watchTaskSnapshots(widget.jobs).listen(
      (Map<String, TorrentSnapshot> next) {
        if (mounted) setState(() => _snapshots = next);
      },
      // 实时指标失败不影响持久任务本身的展示；保留上一帧避免数据闪烁。
      onError: (Object _) {},
    );
  }

  void _loadSelectedSizesOnce() {
    final VideoDownloadJobSelectedSizeLoader? loader =
        widget.selectedSizeLoader;
    if (loader == null) return;
    unawaited(
      loader(widget.jobs).then((Map<String, int> sizes) {
        if (mounted) setState(() => _selectedSizes = sizes);
      }),
    );
  }

  @override
  void dispose() {
    widget.snapshotRefresh.removeListener(_onSnapshotRefreshRequested);
    unawaited(_snapshotSubscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.unified) {
      final Map<String, DownloadTaskEntry> entries =
          <String, DownloadTaskEntry>{
            for (final DownloadTaskEntry task in widget.additionalTasks)
              task.id: task,
          };
      for (final VideoDownloadJobRow job in widget.jobs) {
        final TorrentSnapshot? snapshot = _snapshots[job.jobId];
        entries[job.jobId] = videoDownloadJobTaskEntry(
          job,
          snapshot: snapshot,
          actions: widget.actionsFor(job, snapshot),
          builder: (BuildContext context) => widget.itemBuilder(
            context,
            job,
            snapshot,
            _selectedSizes[job.jobId],
            _earlyImportOf(job),
          ),
        );
      }
      return DownloadTaskBrowser(
        tasks: entries.values.toList(),
        loading: widget.loading,
        onAddTask: widget.onAddTask,
        executionDeviceLabel: widget.executionDeviceLabel,
        onOpenExecutionSettings: widget.onOpenExecutionSettings,
        header: widget.header,
        workFocus: widget.workFocus,
        onClearWorkFocus: widget.onClearWorkFocus,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      itemCount: widget.jobs.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (BuildContext context, int index) {
        final VideoDownloadJobRow job = widget.jobs[index];
        return widget.itemBuilder(
          context,
          job,
          _snapshots[job.jobId],
          _selectedSizes[job.jobId],
          _earlyImportOf(job),
        );
      },
    );
  }
}

class _VideoDownloadJobCard extends StatelessWidget {
  const _VideoDownloadJobCard({
    this.compact = false,
    required this.job,
    required this.snapshot,
    required this.selectedSizeBytes,
    required this.busy,
    required this.onRetry,
    required this.onResume,
    required this.onCancel,
    required this.onOpenDetails,
    required this.onPairAudiobook,
    required this.onRelocate,
    required this.onImportWhileDownloading,
    required this.earlyImportStatus,
    required this.onSetPriority,
    required this.onOpenLocation,
    required this.onDelete,
    required this.lifecycleLabel,
    required this.stageLabel,
    super.key,
  });

  final bool compact;
  final VideoDownloadJobRow job;
  final TorrentSnapshot? snapshot;
  final int? selectedSizeBytes;
  final bool busy;
  final VoidCallback? onRetry;

  /// 「继续」/「暂停」：由 panel 按 [videoDownloadJobResumeAction] /
  /// [videoDownloadJobPauseAction] 预先判好可用性（与批量槽位同一判据），
  /// 非 null 即可用，卡片不再自己判一遍。已完成任务上它们是继续 / 停止做种。
  final VoidCallback? onResume;
  final VoidCallback? onCancel;
  final VoidCallback? onOpenDetails;

  /// 非 null 时该任务下完只有孤立音频，露出「补对齐文件」入口。
  final VoidCallback? onPairAudiobook;

  /// 非 null 时该任务可改名 / 移动（[videoDownloadJobCanRelocate]）。
  final VoidCallback? onRelocate;

  /// 非 null 时该任务可边下边播（[videoDownloadJobEarlyImport]）。
  final VoidCallback? onImportWhileDownloading;

  /// 边下边播在这一行上的状态（[videoDownloadJobEarlyImport] 的结论，页面不自己判）：
  /// 已入库（库里有条目）显示「已入库，可边下边播」；文件已放进来源但库里没有条目
  /// 显示中性的「已放进视频来源」，入口（[onImportWhileDownloading]）保留以便重试入库。
  final VideoDownloadEarlyImportStatus earlyImportStatus;

  /// 传 null 表示宿主没接这个能力（例如只读的历史面板）。
  final void Function(int priority)? onSetPriority;
  final VoidCallback? onOpenLocation;
  final VoidCallback? onDelete;
  final String Function(String lifecycle)? lifecycleLabel;
  final String Function(String stage)? stageLabel;

  bool get _canRetry => videoDownloadJobCanRetry(job);

  /// 暂停 / 继续作用于做种（已完成任务）而不是持久下载流程。
  bool get _seedingControl =>
      job.lifecycle == VideoDownloadJobLifecycle.completed;

  bool get _canSetPriority => videoDownloadJobCanSetPriority(job);

  /// 数值 -> 档位名。非三档的历史值（理论上不会有，但 DB 不拦）按最接近的一档
  /// 显示，不显示裸数字——用户看到 `优先级 · 7` 只会困惑。
  static String _priorityLabel(int priority) {
    if (priority > 0) return t.download_task_priority_high;
    if (priority < 0) return t.download_task_priority_low;
    return t.download_task_priority_normal;
  }

  double get _progress =>
      snapshot?.progress.clamp(0, 1).toDouble() ??
      (job.lifecycle == VideoDownloadJobLifecycle.completed
          ? 1
          : job.stageProgress.clamp(0, 1));

  @override
  Widget build(BuildContext context) {
    if (compact) {
      Widget card(List<DownloadTaskMenuAction> menuActions) => DownloadTaskCard(
        coverUrl: job.coverUrl,
        taskId: job.jobId,
        title: job.title,
        // 视频下载管线只走 torrent 后端（内置引擎 / 外接 qBittorrent）。
        method: DownloadTransferMethod.torrent,
        externalSource: true,
        status:
            _torrentStatusLabel ??
            lifecycleLabel?.call(job.lifecycle) ??
            _defaultLifecycleLabel(job.lifecycle),
        subtitle: job.resourceTitle,
        progress: _progress,
        tone: _tone,
        leading: FushiIcon(_kindIcon),
        metrics: _compactMetrics,
        quickAction: _quickAction,
        menuActions: menuActions,
        details: _buildCompactDetails(context),
      );
      return FushiSkinSwitch(
        material: (_) => card(_menuActions),
        apple: (BuildContext context) => card(_appleMenuActions(context)),
      );
    }
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final Color statusColor =
        job.lifecycle == VideoDownloadJobLifecycle.completed
        ? FushiRoleColors.of(context).completedStatus
        : _statusColor(colors);
    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            FushiIcon(_statusIcon(), color: statusColor, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    job.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  if (_details.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(
                      _details,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (onOpenDetails != null) ...<Widget>[
              const SizedBox(width: 8),
              FushiIcon(
                Icons.chevron_right,
                color: colors.onSurfaceVariant,
                size: 20,
              ),
            ],
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            FushiTagChip(
              label:
                  _torrentStatusLabel ??
                  lifecycleLabel?.call(job.lifecycle) ??
                  _defaultLifecycleLabel(job.lifecycle),
              color: statusColor,
              selected: true,
              tone: FushiTagChipTone.surface,
            ),
            FushiTagChip(
              label:
                  stageLabel?.call(job.stage) ?? _defaultStageLabel(job.stage),
              tone: FushiTagChipTone.surface,
            ),
          ],
        ),
        const SizedBox(height: 10),
        _TaskMetrics(snapshot: snapshot, selectedSizeBytes: selectedSizeBytes),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            Expanded(
              // eink：默认轨道色塌成页面底色，0~10% 的任务只剩一小截、看不出
              // 全长；描一圈边把轨道画出来。
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: isEinkTheme(context)
                      ? Border.all(color: theme.colorScheme.outline)
                      : null,
                ),
                child: FushiLinearProgressIndicator(
                  value: _progress,
                  minHeight: 5,
                  color: statusColor,
                  semanticsValue: _progressLabel,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(_progressLabel, style: theme.textTheme.labelMedium),
          ],
        ),
        if (job.lastError?.trim().isNotEmpty ?? false) ...<Widget>[
          const SizedBox(height: 10),
          // 摘要一行 + 点击出详情：原始引擎/后端英文诊断串不再整句铺进卡片
          // （BUG-1540），只展示分类后的本地化摘要；完整原文进对话框可复制。
          InkWell(
            key: ValueKey<String>('video-download-job-error-${job.jobId}'),
            borderRadius: FushiBorderRadius.chip,
            onTap: () => _showErrorDetail(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: <Widget>[
                  FushiIcon(Icons.info_outline, size: 17, color: colors.error),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      videoDownloadErrorSummary(job.lastError!.trim()),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.error,
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    t.download_task_error_view_detail,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.error,
                    ),
                  ),
                  FushiIcon(Icons.chevron_right, size: 16, color: colors.error),
                ],
              ),
            ),
          ),
        ],
        if (earlyImportStatus == VideoDownloadEarlyImportStatus.admitted ||
            earlyImportStatus ==
                VideoDownloadEarlyImportStatus.placedNotAdmitted) ...<Widget>[
          const SizedBox(height: 8),
          Row(
            key: ValueKey<String>(
              earlyImportStatus == VideoDownloadEarlyImportStatus.admitted
                  ? 'video-download-job-imported-early-${job.jobId}'
                  : 'video-download-job-placed-in-source-${job.jobId}',
            ),
            children: <Widget>[
              FushiIcon(
                earlyImportStatus == VideoDownloadEarlyImportStatus.admitted
                    ? FushiIcons.playCircle
                    : FushiIcons.folder,
                size: 16,
                color:
                    earlyImportStatus == VideoDownloadEarlyImportStatus.admitted
                    ? colors.primary
                    : colors.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  earlyImportStatus == VideoDownloadEarlyImportStatus.admitted
                      ? t.download_task_imported_early
                      : t.download_task_placed_in_source,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color:
                        earlyImportStatus ==
                            VideoDownloadEarlyImportStatus.admitted
                        ? colors.primary
                        : colors.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ],
        if (onPairAudiobook != null) ...<Widget>[
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              FushiIcon(
                Icons.playlist_add_check_circle_outlined,
                size: 16,
                color: colors.tertiary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  t.download_task_audiobook_needs_alignment,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.tertiary,
                  ),
                ),
              ),
            ],
          ),
        ],
        if ((_canRetry && onRetry != null) ||
            onResume != null ||
            onCancel != null ||
            onPairAudiobook != null ||
            onRelocate != null ||
            onImportWhileDownloading != null ||
            onOpenDetails != null ||
            onOpenLocation != null ||
            onSetPriority != null ||
            onDelete != null) ...<Widget>[
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: <Widget>[
                if (onPairAudiobook != null)
                  FushiFilledButton.tonalIcon(
                    key: ValueKey<String>(
                      'video-download-job-pair-audiobook-${job.jobId}',
                    ),
                    onPressed: busy ? null : onPairAudiobook,
                    icon: const FushiIcon(Icons.library_add_outlined, size: 18),
                    label: Text(t.download_task_audiobook_pair),
                  ),
                if (onImportWhileDownloading != null)
                  FushiFilledButton.tonalIcon(
                    key: ValueKey<String>(
                      'video-download-job-import-early-${job.jobId}',
                    ),
                    onPressed: busy ? null : onImportWhileDownloading,
                    icon: const FushiIcon(FushiIcons.playCircle, size: 18),
                    label: Text(t.download_task_import_early),
                  ),
                if (onRelocate != null)
                  FushiOutlinedButton.icon(
                    key: ValueKey<String>(
                      'video-download-job-relocate-${job.jobId}',
                    ),
                    onPressed: busy ? null : onRelocate,
                    icon: const FushiIcon(FushiIcons.moveFile, size: 18),
                    label: Text(t.download_task_relocate),
                  ),
                if (onOpenDetails != null)
                  FushiOutlinedButton.icon(
                    key: ValueKey<String>(
                      'video-download-job-details-${job.jobId}',
                    ),
                    onPressed: busy ? null : onOpenDetails,
                    icon: const FushiIcon(Icons.info_outline, size: 18),
                    label: Text(t.download_task_details),
                  ),
                if (_canRetry && onRetry != null)
                  FushiFilledButton.tonalIcon(
                    key: ValueKey<String>(
                      'video-download-job-retry-${job.jobId}',
                    ),
                    onPressed: busy ? null : onRetry,
                    icon: busy
                        ? const SizedBox.square(
                            dimension: 16,
                            child: FushiCircularProgressIndicator(
                              strokeWidth: 2,
                            ),
                          )
                        : const FushiIcon(Icons.refresh, size: 18),
                    label: Text(t.retry),
                  ),
                if (onResume != null)
                  FushiFilledButton.tonalIcon(
                    key: ValueKey<String>(
                      'video-download-job-resume-${job.jobId}',
                    ),
                    onPressed: busy ? null : onResume,
                    icon: busy
                        ? const SizedBox.square(
                            dimension: 16,
                            child: FushiCircularProgressIndicator(
                              strokeWidth: 2,
                            ),
                          )
                        : const FushiIcon(Icons.play_arrow, size: 18),
                    label: Text(t.download_task_resume),
                  ),
                if (onCancel != null)
                  FushiOutlinedButton.icon(
                    key: ValueKey<String>(
                      _seedingControl
                          ? 'video-download-job-pause-seeding-${job.jobId}'
                          : 'video-download-job-cancel-${job.jobId}',
                    ),
                    onPressed: busy ? null : onCancel,
                    icon: busy
                        ? const SizedBox.square(
                            dimension: 16,
                            child: FushiCircularProgressIndicator(
                              strokeWidth: 2,
                            ),
                          )
                        : FushiIcon(
                            _seedingControl
                                ? FushiIcons.pause
                                : FushiIcons.close,
                            size: 18,
                          ),
                    label: Text(
                      _seedingControl ? t.download_task_pause : t.cancel,
                    ),
                  ),
                // 优先级只对「还在排队/还没做完」的任务有意义：已完成或已取消
                // 的任务再调也不会被重新取走，给了只会让人以为能插队。
                if (onSetPriority != null && _canSetPriority)
                  busy
                      ? _priorityButtonFace()
                      // 走共享 MD3 菜单原语（圆角/浮层色/焦点可进），不再裸用
                      // PopupMenuButton（用户截图：裸菜单没走 MD3 样式）。
                      : FushiOverflowMenu<int>(
                          key: ValueKey<String>(
                            'video-download-job-priority-${job.jobId}',
                          ),
                          tooltip: t.download_task_priority,
                          onSelected: onSetPriority!,
                          items: _priorityItems,
                          child: _priorityButtonFace(),
                        ),
                if (onOpenLocation != null)
                  FushiOutlinedButton.icon(
                    key: ValueKey<String>(
                      'video-download-job-location-${job.jobId}',
                    ),
                    onPressed: busy ? null : onOpenLocation,
                    icon: const FushiIcon(Icons.folder_open_outlined, size: 18),
                    label: Text(t.download_task_open_location),
                  ),
                if (onDelete != null)
                  FushiTextButton.icon(
                    key: ValueKey<String>(
                      'video-download-job-delete-${job.jobId}',
                    ),
                    style: TextButton.styleFrom(foregroundColor: colors.error),
                    onPressed: busy ? null : onDelete,
                    icon: const FushiIcon(Icons.delete_outline, size: 18),
                    label: Text(t.download_task_delete),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
    return FushiCard(
      padding: const EdgeInsets.all(12),
      onTap: busy ? null : onOpenDetails,
      child: content,
    );
  }

  /// 紧凑任务行（统一下载列表）展开后的详情：只放折叠行里**没有**的信息——
  /// 管线阶段、做种 / 节点、完整资源名、错误一行、补对齐提示；动作是一排图标
  /// （tooltip 带名字）+ 优先级菜单。标题 / 状态 / 进度 / 速度 / 大小 / 剩余 /
  /// 分享率已经在折叠行的 meta 里，不再重复一遍。
  Widget _buildCompactDetails(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final Color secondary = FushiRoleColors.of(context).secondaryLabel;
    final TextStyle keyStyle = context.fushiType.labelSmall.copyWith(
      color: secondary,
    );
    final TextStyle valueStyle = context.fushiType.labelMedium.tabular;
    final TorrentSnapshot? value = snapshot;
    final List<(String, String)> pairs = <(String, String)>[
      if (value != null) ...<(String, String)>[
        (
          t.download_detail_seeds_label,
          _TaskMetrics._peerMetric(value.numSeeds, value.swarmSeeds),
        ),
        (
          t.download_detail_tab_peers,
          _TaskMetrics._peerMetric(value.numLeechs, value.swarmLeechs),
        ),
      ],
    ];
    final String? resource = job.resourceTitle?.trim();
    final Color errorColor = fushiStatusColor(context, FushiStatusTone.error);
    final bool hasError = job.lastError?.trim().isNotEmpty ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 14,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            FushiTagChip(
              label:
                  stageLabel?.call(job.stage) ?? _defaultStageLabel(job.stage),
              tone: FushiTagChipTone.surface,
            ),
            for (final (String key, String text) in pairs)
              Text.rich(
                TextSpan(
                  children: <InlineSpan>[
                    TextSpan(text: '$key  ', style: keyStyle),
                    TextSpan(text: text, style: valueStyle),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
          ],
        ),
        if (resource != null && resource.isNotEmpty) ...<Widget>[
          const SizedBox(height: 6),
          FushiSelectableText(
            resource,
            maxLines: 2,
            style: context.fushiType.bodySmall.copyWith(color: secondary),
          ),
        ],
        if (hasError) ...<Widget>[
          const SizedBox(height: 4),
          // 摘要一行 + 点击出详情：原始引擎/后端英文诊断串不再整句铺进卡片
          // （BUG-1540），只展示分类后的本地化摘要；完整原文进对话框可复制。
          InkWell(
            key: ValueKey<String>('video-download-job-error-${job.jobId}'),
            borderRadius: FushiBorderRadius.chip,
            onTap: () => _showErrorDetail(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: <Widget>[
                  FushiIcon(FushiIcons.error, size: 16, color: errorColor),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      videoDownloadErrorSummary(job.lastError!.trim()),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.fushiType.labelMedium.copyWith(
                        color: errorColor,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    t.download_task_error_view_detail,
                    style: context.fushiType.labelSmall.copyWith(
                      color: errorColor,
                    ),
                  ),
                  FushiIcon(
                    FushiIcons.chevronRight,
                    size: 16,
                    color: errorColor,
                  ),
                ],
              ),
            ),
          ),
        ],
        if (onPairAudiobook != null) ...<Widget>[
          const SizedBox(height: 4),
          Row(
            children: <Widget>[
              FushiIcon(FushiIcons.info, size: 16, color: colors.tertiary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  t.download_task_audiobook_needs_alignment,
                  style: context.fushiType.labelSmall.copyWith(
                    color: colors.tertiary,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 4),
        Row(
          children: <Widget>[
            if (onPairAudiobook != null)
              Flexible(
                child: FushiFilledButton.tonalIcon(
                  key: ValueKey<String>(
                    'video-download-job-pair-audiobook-${job.jobId}',
                  ),
                  onPressed: busy ? null : onPairAudiobook,
                  icon: const FushiIcon(FushiIcons.libraryAdd, size: 18),
                  label: Text(
                    t.download_task_audiobook_pair,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            // 优先级只对「还在排队/还没做完」的任务有意义（同完整卡片）。
            if (onSetPriority != null && _canSetPriority)
              Flexible(
                child: busy
                    ? _priorityButtonFace()
                    : FushiOverflowMenu<int>(
                        key: ValueKey<String>(
                          'video-download-job-priority-${job.jobId}',
                        ),
                        tooltip: t.download_task_priority,
                        onSelected: onSetPriority!,
                        items: _priorityItems,
                        child: _priorityButtonFace(),
                      ),
              ),
            const Spacer(),
            if (onOpenDetails != null)
              FushiIconButton(
                key: ValueKey<String>(
                  'video-download-job-details-${job.jobId}',
                ),
                tooltip: t.download_task_details,
                icon: FushiIcons.info,
                onTap: busy ? null : onOpenDetails,
              ),
            if (onImportWhileDownloading != null)
              FushiIconButton(
                key: ValueKey<String>(
                  'video-download-job-import-early-${job.jobId}',
                ),
                tooltip: t.download_task_import_early,
                icon: FushiIcons.playCircle,
                onTap: busy ? null : onImportWhileDownloading,
              ),
            if (onRelocate != null)
              FushiIconButton(
                key: ValueKey<String>(
                  'video-download-job-relocate-${job.jobId}',
                ),
                tooltip: t.download_task_relocate,
                icon: FushiIcons.moveFile,
                onTap: busy ? null : onRelocate,
              ),
            if (onOpenLocation != null)
              FushiIconButton(
                key: ValueKey<String>(
                  'video-download-job-location-${job.jobId}',
                ),
                tooltip: t.download_task_open_location,
                icon: FushiIcons.folderOpen,
                onTap: busy ? null : onOpenLocation,
              ),
            if (onDelete != null)
              FushiIconButton(
                key: ValueKey<String>('video-download-job-delete-${job.jobId}'),
                tooltip: t.download_task_delete,
                icon: FushiIcons.delete,
                enabledColor: errorColor,
                onTap: busy ? null : onDelete,
              ),
          ],
        ),
      ],
    );
  }

  List<PopupMenuEntry<int>> get _priorityItems => <PopupMenuEntry<int>>[
    FushiPopupMenuItem<int>(
      value: 1,
      label: t.download_task_priority_high,
      selected: job.priority > 0,
    ),
    FushiPopupMenuItem<int>(
      value: 0,
      label: t.download_task_priority_normal,
      selected: job.priority == 0,
    ),
    FushiPopupMenuItem<int>(
      value: -1,
      label: t.download_task_priority_low,
      selected: job.priority < 0,
    ),
  ];

  /// 卡片状态色调：下载中 primary、暂停中性、完成 tertiary、出错 error。
  DownloadTaskTone get _tone {
    switch (job.lifecycle) {
      case VideoDownloadJobLifecycle.completed:
        return DownloadTaskTone.completed;
      case VideoDownloadJobLifecycle.cancelled:
        return DownloadTaskTone.paused;
      case VideoDownloadJobLifecycle.failed:
      case VideoDownloadJobLifecycle.needsAttention:
        return DownloadTaskTone.error;
    }
    final TorrentSnapshot? value = snapshot;
    if (value == null) return DownloadTaskTone.active;
    return switch (value.phase) {
      TorrentPhase.paused => DownloadTaskTone.paused,
      TorrentPhase.error => DownloadTaskTone.error,
      TorrentPhase.seeding ||
      TorrentPhase.finished => DownloadTaskTone.completed,
      _ => DownloadTaskTone.active,
    };
  }

  /// 行首徽标里的内容类型图标（状态由徽标色块表达）。
  IconData get _kindIcon =>
      switch (DownloadTaskKind.values.asNameMap()[job.mediaKind]) {
        DownloadTaskKind.novel => FushiIcons.books,
        DownloadTaskKind.manga => FushiIcons.manga,
        DownloadTaskKind.audiobook => FushiIcons.audiobook,
        DownloadTaskKind.game => FushiIcons.games,
        _ =>
          job.lifecycle == VideoDownloadJobLifecycle.failed
              ? FushiIcons.error
              : FushiIcons.video,
      };

  /// 卡片标题下的指标 chip：↓ / ↑ 速度、剩余时间、大小、做种比。
  List<DownloadTaskMetric> get _compactMetrics {
    final TorrentSnapshot? value = snapshot;
    final int? size = value != null && value.totalSizeBytes >= 0
        ? value.totalSizeBytes
        : selectedSizeBytes;
    if (value == null) {
      return <DownloadTaskMetric>[
        if (size != null)
          DownloadTaskMetric(
            icon: FushiIcons.storage,
            label: FushiByteFormat.bytes(size),
            tooltip: t.anime_download_sort_size,
          ),
      ];
    }
    final bool running = job.lifecycle == VideoDownloadJobLifecycle.active;
    final String? eta = formatTorrentEta(
      amountLeft: value.amountLeft,
      downRateBps: value.downRateBps,
    );
    final String? ratio = formatShareRatio(
      uploadedBytes: value.uploadedBytes,
      downloadedBytes: value.downloadedBytes,
    );
    return <DownloadTaskMetric>[
      if (running)
        DownloadTaskMetric(
          icon: FushiIcons.download,
          label: FushiByteFormat.speed(value.downRateBps.toDouble()),
        ),
      if (running && value.upRateBps > 0)
        DownloadTaskMetric(
          icon: FushiIcons.upload,
          label: FushiByteFormat.speed(value.upRateBps.toDouble()),
        ),
      if (running && eta != null && _progress < 1)
        DownloadTaskMetric(
          icon: FushiIcons.timer,
          label: eta,
          tooltip: t.download_task_eta,
        ),
      if (size != null)
        DownloadTaskMetric(
          icon: FushiIcons.storage,
          label: FushiByteFormat.bytes(size),
          tooltip: t.anime_download_sort_size,
        ),
      if (ratio != null)
        DownloadTaskMetric(
          icon: FushiIcons.swap,
          label: ratio,
          tooltip: t.download_task_ratio,
        ),
    ];
  }

  /// 行尾主操作：在跑 / 做种 → 暂停、已暂停 → 继续、出错 → 重试。
  DownloadTaskQuickAction? get _quickAction {
    if (onCancel != null) {
      return DownloadTaskQuickAction(
        key: ValueKey<String>('video-download-job-quick-pause-${job.jobId}'),
        icon: FushiIcons.pause,
        tooltip: t.download_task_pause,
        onPressed: busy ? null : onCancel,
      );
    }
    if (onResume != null) {
      return DownloadTaskQuickAction(
        key: ValueKey<String>('video-download-job-quick-resume-${job.jobId}'),
        icon: FushiIcons.play,
        tooltip: t.download_task_resume,
        onPressed: busy ? null : onResume,
      );
    }
    if (_canRetry && onRetry != null) {
      return DownloadTaskQuickAction(
        key: ValueKey<String>('video-download-job-quick-retry-${job.jobId}'),
        icon: FushiIcons.refresh,
        tooltip: t.retry,
        onPressed: busy ? null : onRetry,
      );
    }
    return null;
  }

  /// 「⋯」菜单：打开文件夹、详情（文件 / Tracker / peers / 选择文件 / 限速）、
  /// 补对齐文件、删除（走共享破坏性确认，保留「同时删除文件」）。busy 时整组不给。
  List<DownloadTaskMenuAction> get _menuActions {
    if (busy) return const <DownloadTaskMenuAction>[];
    return <DownloadTaskMenuAction>[
      if (onOpenLocation != null)
        DownloadTaskMenuAction(
          id: 'open-location',
          icon: FushiIcons.folderOpen,
          label: t.download_task_open_location,
          onSelected: onOpenLocation!,
        ),
      if (onOpenDetails != null)
        DownloadTaskMenuAction(
          id: 'details',
          icon: FushiIcons.info,
          label: t.download_task_details,
          onSelected: onOpenDetails!,
        ),
      if (onPairAudiobook != null)
        DownloadTaskMenuAction(
          id: 'pair-audiobook',
          icon: FushiIcons.libraryAdd,
          label: t.download_task_audiobook_pair,
          onSelected: onPairAudiobook!,
        ),
      if (onImportWhileDownloading != null)
        DownloadTaskMenuAction(
          id: 'import-early',
          icon: FushiIcons.playCircle,
          label: t.download_task_import_early,
          onSelected: onImportWhileDownloading!,
        ),
      if (onRelocate != null)
        DownloadTaskMenuAction(
          id: 'relocate',
          icon: FushiIcons.moveFile,
          label: t.download_task_relocate,
          onSelected: onRelocate!,
        ),
      if (onDelete != null)
        DownloadTaskMenuAction(
          id: 'delete',
          icon: FushiIcons.delete,
          label: t.download_task_delete,
          onSelected: onDelete!,
          destructive: true,
        ),
    ];
  }

  /// Apple（方案 A）的长按 / 右键菜单：在「⋯」菜单各项之外，把详情区里的
  /// 优先级三档与「查看并复制错误」也提到菜单里（M3E 仍只在展开详情里）。
  List<DownloadTaskMenuAction> _appleMenuActions(BuildContext context) {
    final List<DownloadTaskMenuAction> base = _menuActions;
    if (busy) return base;
    final void Function(int priority)? setPriority = onSetPriority;
    final bool hasError = job.lastError?.trim().isNotEmpty ?? false;
    final int deleteAt = base.indexWhere(
      (DownloadTaskMenuAction action) => action.id == 'delete',
    );
    final List<DownloadTaskMenuAction> extra = <DownloadTaskMenuAction>[
      if (_canSetPriority && setPriority != null)
        for (final int priority in const <int>[1, 0, -1])
          if (priority != job.priority)
            DownloadTaskMenuAction(
              id: 'priority-$priority',
              icon: FushiIcons.flag,
              label:
                  '${t.download_task_priority} · ${_priorityLabel(priority)}',
              onSelected: () => setPriority(priority),
            ),
      if (hasError)
        DownloadTaskMenuAction(
          id: 'error-detail',
          icon: FushiIcons.error,
          label: t.download_task_error_detail_title,
          onSelected: () => unawaited(_showErrorDetail(context)),
        ),
    ];
    return <DownloadTaskMenuAction>[
      ...base.take(deleteAt < 0 ? base.length : deleteAt),
      ...extra,
      if (deleteAt >= 0) ...base.skip(deleteAt),
    ];
  }

  /// 优先级按钮的外观（真正的点击由外层菜单接管，onPressed 恒 null；busy 时
  /// 直接单独渲染这张脸当禁用态）。
  Widget _priorityButtonFace() => FushiOutlinedButton.icon(
    onPressed: null,
    // 菜单触发器：布局边界即可视胶囊，状态层与胶囊同形（FushiShapedMenuTrigger）。
    style: kFushiMenuTriggerButtonStyle,
    icon: const FushiIcon(Icons.low_priority, size: 18),
    label: Text(
      '${t.download_task_priority} · ${_priorityLabel(job.priority)}',
    ),
  );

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

  static String _defaultLifecycleLabel(String lifecycle) => switch (lifecycle) {
    VideoDownloadJobLifecycle.active => t.download_task_lifecycle_active,
    VideoDownloadJobLifecycle.needsAttention =>
      t.download_task_lifecycle_needs_attention,
    VideoDownloadJobLifecycle.completed => t.download_task_lifecycle_completed,
    VideoDownloadJobLifecycle.failed => t.download_task_lifecycle_failed,
    VideoDownloadJobLifecycle.cancelled => t.download_task_lifecycle_cancelled,
    _ => lifecycle,
  };

  static String _defaultStageLabel(String stage) => switch (stage) {
    VideoDownloadJobStage.enqueue => t.download_task_stage_enqueue,
    VideoDownloadJobStage.download => t.download_task_stage_download,
    VideoDownloadJobStage.organize => t.download_task_stage_organize,
    VideoDownloadJobStage.subtitle => t.download_task_stage_subtitle,
    VideoDownloadJobStage.import => t.download_task_stage_import,
    VideoDownloadJobStage.scrape => t.download_task_stage_scrape,
    _ => stage,
  };

  String get _details => <String>[
    job.mediaKind,
    if (job.year != null) '${job.year}',
    if (job.resourceTitle?.trim().isNotEmpty ?? false)
      job.resourceTitle!.trim(),
  ].join(' · ');

  String get _progressLabel => '${(_progress * 100).round()}%';

  String? get _torrentStatusLabel {
    final TorrentSnapshot? value = snapshot;
    if (value == null) {
      if (job.lifecycle == VideoDownloadJobLifecycle.completed) {
        return t.download_task_status_completed;
      }
      if (job.lifecycle == VideoDownloadJobLifecycle.active &&
          job.stage == VideoDownloadJobStage.download) {
        return t.download_task_status_downloading;
      }
      return null;
    }
    return switch (value.phase) {
      TorrentPhase.downloading => t.download_task_status_downloading,
      TorrentPhase.seeding => t.download_task_status_seeding,
      TorrentPhase.finished => t.download_task_status_completed,
      TorrentPhase.paused => t.download_task_status_paused,
      TorrentPhase.queued => t.download_task_status_queued,
      TorrentPhase.stalled => t.download_task_status_stalled,
      TorrentPhase.checking => t.download_task_status_checking,
      TorrentPhase.metadata => t.download_task_status_metadata,
      TorrentPhase.moving => t.download_task_status_moving,
      TorrentPhase.error => t.download_task_status_error,
      TorrentPhase.unknown => null,
    };
  }

  Color _statusColor(ColorScheme colors) => switch (job.lifecycle) {
    VideoDownloadJobLifecycle.needsAttention => colors.tertiary,
    VideoDownloadJobLifecycle.failed => colors.error,
    VideoDownloadJobLifecycle.completed => colors.primary,
    VideoDownloadJobLifecycle.cancelled => colors.outline,
    _ => colors.secondary,
  };

  IconData _statusIcon() => switch (job.lifecycle) {
    VideoDownloadJobLifecycle.needsAttention => Icons.warning_amber,
    VideoDownloadJobLifecycle.failed => Icons.error_outline,
    VideoDownloadJobLifecycle.completed => Icons.check_circle_outline,
    VideoDownloadJobLifecycle.cancelled => Icons.block,
    _ => Icons.downloading_outlined,
  };
}

class _TaskMetrics extends StatelessWidget {
  const _TaskMetrics({required this.snapshot, this.selectedSizeBytes});

  final TorrentSnapshot? snapshot;
  final int? selectedSizeBytes;

  @override
  Widget build(BuildContext context) {
    final TorrentSnapshot? value = snapshot;
    final List<(String, String)> metrics = <(String, String)>[
      (
        t.anime_download_sort_size,
        (value?.totalSizeBytes ?? -1) < 0 && selectedSizeBytes == null
            ? '—'
            : FushiByteFormat.bytes(
                (value?.totalSizeBytes ?? -1) >= 0
                    ? value!.totalSizeBytes
                    : selectedSizeBytes,
              ),
      ),
      (
        t.download_detail_seeds_label,
        _peerMetric(value?.numSeeds, value?.swarmSeeds),
      ),
      (
        t.download_detail_tab_peers,
        _peerMetric(value?.numLeechs, value?.swarmLeechs),
      ),
      (
        '↓',
        value == null
            ? '—'
            : FushiByteFormat.speed(value.downRateBps.toDouble()),
      ),
      (
        '↑',
        value == null ? '—' : FushiByteFormat.speed(value.upRateBps.toDouble()),
      ),
      (
        t.download_task_eta,
        value == null
            ? '—'
            : formatTorrentEta(
                    amountLeft: value.amountLeft,
                    downRateBps: value.downRateBps,
                  ) ??
                  '∞',
      ),
      (
        t.download_task_ratio,
        value == null
            ? '—'
            : formatShareRatio(
                    uploadedBytes: value.uploadedBytes,
                    downloadedBytes: value.downloadedBytes,
                  ) ??
                  '—',
      ),
    ];
    return Wrap(
      spacing: 18,
      runSpacing: 8,
      children: metrics
          .map(
            ((String, String) metric) => SizedBox(
              width: 118,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    metric.$1,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    metric.$2,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ],
              ),
            ),
          )
          .toList(growable: false),
    );
  }

  static String _peerMetric(int? connected, int? swarm) {
    if (connected == null || connected < 0) return '—';
    return swarm == null || swarm < 0 ? '$connected' : '$connected ($swarm)';
  }
}

class _MessageState extends StatelessWidget {
  const _MessageState({required this.icon, required this.message});

  final IconData icon;
  final String message;

  // 空 / 错误态统一走共享占位（MD3 分组底卡 / Apple 无底大图标 + 次级字），
  // 不再手写 outline 色图标 + 文字。
  @override
  Widget build(BuildContext context) =>
      FushiPlaceholderMessage(icon: icon, message: message);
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
