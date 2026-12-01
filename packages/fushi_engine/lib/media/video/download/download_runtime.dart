/// 下载运行时：下载管线（[VideoDownloadPipelineService]）+ 内容订阅
/// （[VideoDownloadSubscriptionService]）的**唯一**组装处（架构重构 N4，审计
/// app-server-download-runtime-fork）。
///
/// 以前 app（`AppModel`）与 fushi_server（`ServerDownloadHost`）各自手工 new 管线，
/// 管线的每个新能力都是一个可空钩子：宿主不接也编得过，于是服务端静默缺功能——
/// 「下载时跳过特典」在服务端无效、投递后 resume 不落盘、原盘不补盘面图，等等。
/// 现在宿主只交一份 [DownloadRuntimeAssembly]（`@hostAssembly`：全部 required、不可空），
/// 宿主没有的能力必须写成 [HostNotApplicable] / [HostNotYetWired] 并说明原因；新增一项
/// 能力时两处装配都编不过。偏好类开关（跳过特典、订阅久无新集自动停用）由运行时直接
/// 读共享 `preferences` 表（[PrefStore]），不再作为钩子由宿主各传一份。
///
/// 守卫：生产代码只在本文件里构造管线与订阅服务
/// （`packages/fushi_engine/test/media/video/download/download_runtime_assembly_guard_test.dart`）。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/host_slot.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;
import 'package:fushi_engine/media/video/acquisition/video_acquisition_prefs.dart'
    show readVideoDownloadSkipExtras;
import 'package:fushi_engine/media/video/disc/disc_library_import.dart'
    show DiscCollectionReadyHook;
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_auto_disable.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subtitle_language.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/download/video_subtitle_registry_source.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/media/video/subtitle/embedded_reference_subtitle_sync.dart'
    show AutomaticSubtitleAligner;
import 'package:fushi_engine/updates/update_feed_port.dart';

/// 内置引擎接到一个新任务之后的 resume checkpoint（保留集合按库刷新 + 强制落盘）。
typedef DownloadEmbeddedCheckpoint =
    Future<void> Function(VideoDownloadJobRow job);

/// 任务表变了：内置引擎保留登记里 downloadJobs 这一类持有者重报全量并推给宿主（宿主
/// 自己的维护时钟按登记剪枝 resume，登记跟不上就会剪掉刚投递 / 刚删掉的任务）。
typedef DownloadRetentionRefresh = Future<void> Function();

/// 「只下载」任务完成后的后续（有声书：排进转录后入库队列）。
typedef DownloadOnlyCompletedHandler =
    Future<void> Function(DiscoveryMediaKind kind, List<String> paths);

/// 发布里随附的纯音频（CD / OST）交给音乐库。
typedef DownloadReleaseAudioHandOff =
    Future<void> Function(MediaSourceRow source, List<String> audioPaths);

/// 存量补搬把外挂件搬走后，按搬走前的路径重扫所在音乐来源。
typedef DownloadReleaseCompanionsRelocated =
    Future<void> Function(List<String> movedFromPaths);

/// 宿主交给下载运行时的全部依赖。
@hostAssembly
final class DownloadRuntimeAssembly {
  const DownloadRuntimeAssembly({
    required this.database,
    required this.prefs,
    required this.resourceRegistry,
    required this.pipelineWorkerId,
    required this.subscriptionWorkerId,
    required this.pollInterval,
    required this.backendResolver,
    required this.scrapeCoordinator,
    required this.subtitleSource,
    required this.subtitleLanguages,
    required this.subtitleLanguageResolver,
    required this.subtitleAligner,
    required this.discoveryImporter,
    required this.manualTorrentDirectory,
    required this.defaultTargetSourceId,
    required this.embeddedCheckpoint,
    required this.retentionRefresh,
    required this.downloadOnlyCompleted,
    required this.updateFeed,
    required this.discArtwork,
    required this.releaseAudio,
    required this.releaseCompanionsRelocated,
  });

  /// 这一代的主库连接。
  final FushiDatabase database;

  /// 共享 `preferences` 表（app：`PreferencesRepository`；服务端：`ServerPrefs`）。
  final PrefStore prefs;

  /// 资源索引器（管线解析选择、订阅在场校验共用这一份；构造期快照，改配置整套重建）。
  final VideoResourceRegistry resourceRegistry;

  /// 管线 / 订阅抢租约用的 worker id。
  final String pipelineWorkerId;
  final String subscriptionWorkerId;

  /// 管线轮询间隔。
  final Duration pollInterval;

  /// 任务 → 它那台后端（选择规则在 `torrent_backend_selection.dart`，宿主只给配置）。
  final VideoDownloadBackendResolver backendResolver;

  final VideoSourceScrapeCoordinator scrapeCoordinator;

  /// 字幕阶段的来源入口（app：这一代固定一份；服务端：每轮现借）。「本机没配字幕」
  /// 由来源本身答（借不到 = 没配）。
  final VideoSubtitleRegistrySource subtitleSource;

  /// 全局字幕语言（每轮字幕阶段开头读一次）。
  final VideoDownloadSubtitleLanguagesReader subtitleLanguages;

  /// 按作品的字幕语言记忆。
  final VideoDownloadSubtitleLanguageResolver subtitleLanguageResolver;

  /// 按内嵌字幕轨对时间轴。
  final AutomaticSubtitleAligner subtitleAligner;

  /// 非视频域（书 / 漫画 / 有声书…）整包按域入库。
  final VideoDownloadDiscoveryImporter discoveryImporter;

  /// 手动任务 .torrent 元数据的落盘目录。
  final Directory manualTorrentDirectory;

  /// 目标来源失效的任务重试时改绑到的默认下载来源（BUG-2755）。
  final Future<int?> Function() defaultTargetSourceId;

  final HostSlot<DownloadEmbeddedCheckpoint> embeddedCheckpoint;
  final HostSlot<DownloadRetentionRefresh> retentionRefresh;
  final HostSlot<DownloadOnlyCompletedHandler> downloadOnlyCompleted;
  final HostSlot<UpdateFeedPublisher> updateFeed;
  final HostSlot<DiscCollectionReadyHook> discArtwork;
  final HostSlot<DownloadReleaseAudioHandOff> releaseAudio;
  final HostSlot<DownloadReleaseCompanionsRelocated> releaseCompanionsRelocated;

  /// 可以不接的那几项（`server-parity-gaps.md` 的下载运行时钩子表由它生成）。
  List<HostSlotEntry> get slots => <HostSlotEntry>[
    HostSlotEntry('embeddedCheckpoint', embeddedCheckpoint),
    HostSlotEntry('retentionRefresh', retentionRefresh),
    HostSlotEntry('downloadOnlyCompleted', downloadOnlyCompleted),
    HostSlotEntry('updateFeed', updateFeed),
    HostSlotEntry('discArtwork', discArtwork),
    HostSlotEntry('releaseAudio', releaseAudio),
    HostSlotEntry('releaseCompanionsRelocated', releaseCompanionsRelocated),
  ];
}

/// 一套在跑的下载运行时：管线 + 订阅，整体起、整体停。
final class DownloadRuntime {
  DownloadRuntime._(this.pipeline, this.subscriptions, this._jobsWatch);

  /// 按 [assembly] 建好管线与订阅并起跑。
  factory DownloadRuntime.start(DownloadRuntimeAssembly assembly) {
    final PrefStore prefs = assembly.prefs;
    final VideoDownloadPipelineService pipeline = VideoDownloadPipelineService(
      database: assembly.database,
      resourceRegistry: assembly.resourceRegistry,
      subtitleRegistrySource: assembly.subtitleSource,
      subtitleLanguages: assembly.subtitleLanguages,
      subtitleLanguageResolver: assembly.subtitleLanguageResolver,
      subtitleAligner: assembly.subtitleAligner,
      backendResolver: assembly.backendResolver,
      scrapeCoordinator: assembly.scrapeCoordinator,
      manualTorrentDirectory: assembly.manualTorrentDirectory,
      workerId: assembly.pipelineWorkerId,
      pollInterval: assembly.pollInterval,
      discoveryImporter: assembly.discoveryImporter,
      defaultTargetSourceId: assembly.defaultTargetSourceId,
      // 现读共享偏好：设置里一改，还没拿到文件表的任务就按新值跳过特典——app 与
      // 服务端同一个开关、同一份解码。
      skipDownloadExtras: () => readVideoDownloadSkipExtras(prefs),
      onBackendTaskAdded: assembly.embeddedCheckpoint.valueOrNull,
      onDownloadOnlyCompleted: assembly.downloadOnlyCompleted.valueOrNull,
      updateFeed: assembly.updateFeed.valueOrNull,
      onDiscCollectionImported: assembly.discArtwork.valueOrNull,
      onReleaseAudioImported: assembly.releaseAudio.valueOrNull,
      onReleaseCompanionsRelocated:
          assembly.releaseCompanionsRelocated.valueOrNull,
    )..start();
    final VideoDownloadSubscriptionService subscriptions;
    try {
      subscriptions = VideoDownloadSubscriptionService(
        database: assembly.database,
        resourceRegistry: assembly.resourceRegistry,
        enqueue: pipeline.enqueue,
        workerId: assembly.subscriptionWorkerId,
        // 追更订阅久无新集自动停用：同一张偏好表、同一份解码。
        autoDisableAfterDays: () =>
            readVideoDownloadSubscriptionAutoDisableDays(prefs),
      )..start();
    } catch (_) {
      // 订阅没起来：已起的管线不留成孤儿。
      pipeline.dispose().ignore();
      rethrow;
    }
    // 任务表一变就让宿主重报保留登记（app 与服务端同一个信号源，不再各靠一个定时器）。
    final DownloadRetentionRefresh? refresh =
        assembly.retentionRefresh.valueOrNull;
    final StreamSubscription<List<VideoDownloadJobRow>>? jobsWatch =
        refresh == null
        ? null
        : assembly.database.watchVideoDownloadJobs().listen(
            (List<VideoDownloadJobRow> _) => unawaited(
              refresh().catchError(
                (Object e, StackTrace st) =>
                    engineLog.log('DownloadRuntime.retentionRefresh', e, st),
              ),
            ),
          );
    return DownloadRuntime._(pipeline, subscriptions, jobsWatch);
  }

  final VideoDownloadPipelineService pipeline;
  final VideoDownloadSubscriptionService subscriptions;
  final StreamSubscription<List<VideoDownloadJobRow>>? _jobsWatch;

  /// 先停进料（任务表观察、订阅），再排空管线。[drainTimeout] 见
  /// [VideoDownloadPipelineService.dispose]。
  Future<void> dispose({Duration? drainTimeout}) async {
    await _jobsWatch?.cancel();
    await subscriptions.dispose();
    await pipeline.dispose(drainTimeout: drainTimeout);
  }
}
