/// 下载运行时：下载管线（[VideoDownloadPipelineService]）+ 内容订阅
/// （[VideoDownloadSubscriptionService]）的**唯一**组装处（架构重构 N4，审计
/// app-server-download-runtime-fork）。
///
/// 以前 app（`AppModel`）与 fushi_server（`ServerDownloadHost`）各自手工 new 管线，
/// 管线的每个新能力都是一个可空钩子：宿主不接也编得过，于是服务端静默缺功能——
/// 「下载时跳过特典」在服务端无效、投递后 resume 不落盘、原盘不补盘面图，等等。
/// 现在宿主只交一份 [DownloadRuntimeAssembly]（`@hostAssembly`：全部 required、不可空），
/// 管线向宿主要的能力是其中的 [VideoDownloadPipelineHooks]（同样 `@hostAssembly`，管线
/// 构造器直接要它），宿主没有的能力必须写成 [HostNotApplicable] / [HostNotYetWired] 并说明
/// 原因；管线新增一项能力时两处装配与全部测试都编不过。偏好类开关（跳过特典、订阅
/// 久无新集自动停用）由运行时直接读共享 `preferences` 表（[PrefStore]），不再作为钩子
/// 由宿主各传一份。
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
import 'package:fushi_engine/media/video/acquisition/video_acquisition_prefs.dart'
    show readVideoDownloadSkipExtras;
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_auto_disable.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subtitle_language.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/download/video_subtitle_registry_source.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/media/video/subtitle/embedded_reference_subtitle_sync.dart'
    show AutomaticSubtitleAligner;

export 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show
        DownloadEmbeddedCheckpoint,
        DownloadOnlyCompletedHandler,
        DownloadReleaseAudioHandOff,
        DownloadReleaseCompanionsRelocated,
        VideoDownloadPipelineHooks;

/// 内置引擎保留登记里 downloadJobs 这一类持有者的全量变了（[watchEmbeddedTorrentResumeIds]：
/// 任务表 / 来源表变了且派生出的集合真的不同才报）。宿主把它记进自己的登记表并推给在跑的
/// 宿主——宿主自己的维护时钟按登记剪枝 resume，登记跟不上就会剪掉刚投递 / 刚删掉的任务。
/// 只报这一类持有者：别的持有者（旧计划、远程租约）有各自的变更信号，这里不顺带重读。
typedef DownloadJobRetentionReport =
    Future<void> Function(Set<String> downloadJobHashes);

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
    required this.pipelineHooks,
    required this.downloadJobRetention,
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

  /// 管线向宿主要的能力（管线构造器直接收这一份）。
  final VideoDownloadPipelineHooks pipelineHooks;

  /// 保留登记里 downloadJobs 这一类持有者的变更（见 [DownloadJobRetentionReport]）。
  final HostSlot<DownloadJobRetentionReport> downloadJobRetention;

  /// 可以不接的那几项（`server-parity-gaps.md` 的下载运行时钩子表由它生成）。
  List<HostSlotEntry> get slots => <HostSlotEntry>[
    ...pipelineHooks.slots,
    HostSlotEntry('downloadJobRetention', downloadJobRetention),
  ];
}

/// 一套在跑的下载运行时：管线 + 订阅，整体起、整体停。
final class DownloadRuntime {
  DownloadRuntime._(this.pipeline, this.subscriptions, this._retentionWatch);

  /// 按 [assembly] 建好管线与订阅并起跑。
  @writesSyncKernelTable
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
      hooks: assembly.pipelineHooks,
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
    return DownloadRuntime._(
      pipeline,
      subscriptions,
      _watchDownloadJobRetention(assembly),
    );
  }

  /// 保留集合本身变了才通知宿主（app 与服务端同一个信号源）：下载中任务每轮的进度 /
  /// 租约写入不改变集合，不会一路传到宿主去重推登记（BUG-5692）。宿主没接
  /// [DownloadRuntimeAssembly.downloadJobRetention] 时不观察。返回的订阅归
  /// [DownloadRuntime] 持有，在 [dispose] 里取消。
  static StreamSubscription<Set<String>>? _watchDownloadJobRetention(
    DownloadRuntimeAssembly assembly,
  ) {
    final DownloadJobRetentionReport? report =
        assembly.downloadJobRetention.valueOrNull;
    if (report == null) return null;
    return watchEmbeddedTorrentResumeIds(assembly.database).listen(
      (Set<String> hashes) => unawaited(
        report(hashes).catchError(
          (Object e, StackTrace st) =>
              engineLog.log('DownloadRuntime.downloadJobRetention', e, st),
        ),
      ),
      onError: (Object e, StackTrace st) =>
          engineLog.log('DownloadRuntime.watchEmbeddedTorrentResumeIds', e, st),
    );
  }

  final VideoDownloadPipelineService pipeline;
  final VideoDownloadSubscriptionService subscriptions;
  final StreamSubscription<Set<String>>? _retentionWatch;

  /// 先停进料（保留集合观察、订阅），再排空管线。[drainTimeout] 见
  /// [VideoDownloadPipelineService.dispose]。
  Future<void> dispose({Duration? drainTimeout}) async {
    await _retentionWatch?.cancel();
    await subscriptions.dispose();
    await pipeline.dispose(drainTimeout: drainTimeout);
  }
}
