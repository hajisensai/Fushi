import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/video/bluray_disc_collection_artwork.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/models/app_updates_host.dart';
import 'package:fushi/src/models/discovery_host.dart';
import 'package:fushi/src/updates/update_feed_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as path;
import 'package:http/http.dart' as http;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_engine/utils/net/app_proxy.dart';
import 'package:fushi_engine/ai/ai_video_search_assistant.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/download_layout.dart';
import 'package:fushi/src/storage/download_root_migrator.dart';
import 'package:fushi/src/startup/database_session.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/manga/library/online_manga_reshelf.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/download_save_root.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host_client.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host_slot.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_worker.dart'
    show EmbeddedTorrentHostOpenArgs, EmbeddedTorrentWorkerClosed;
import 'package:fushi_engine/media/torrent/routed_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_retention.dart';
import 'package:fushi_engine/media/torrent/tracker_subscription.dart';
import 'package:fushi_engine/media/torrent/torrent_network_diagnosis.dart';
import 'package:fushi_engine/media/torrent/public_trackers.dart';
import 'package:fushi_engine/media/torrent/torrent_backend_selection.dart';
import 'package:fushi/src/media/downloads/app_torrent_backend_sources.dart';
import 'package:fushi_engine/utils/net/fake_ip_dns.dart';
import 'package:fushi_torrent/fushi_torrent.dart' show FtSessionStatus;
import 'package:fushi_engine/media/torrent/bt_site_providers.dart';
import 'package:fushi_engine/media/torrent/torznab_client.dart';
import 'package:fushi/src/media/torrent/video_download_legacy_importer.dart';
import 'package:fushi/src/media/video/download/video_download_target_source.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi/src/media/downloads/download_keep_alive_bindings.dart';
import 'package:fushi/src/media/downloads/video_download_pipeline_runtime.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/download/download_runtime.dart';
import 'package:fushi_engine/media/video/download/video_download_path_mapping.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subtitle_language.dart';
import 'package:fushi_engine/media/video/download/video_subtitle_registry_source.dart'
    show FixedVideoSubtitleRegistrySource;
import 'package:fushi_engine/media/video/disc/disc_library_import.dart'
    show DiscCollectionReadyHook;
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/download/video_subtitle_registry.dart';
import 'package:fushi_engine/media/video/subtitle/scraped_work_subtitle_backfill.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_backfill.dart';
import 'package:fushi_engine/media/video/subtitle/download_subtitle_retry.dart';
import 'package:fushi_engine/ai/ai_video_identity_assistant.dart';
import 'package:fushi/src/media/video/scraper/tmdb_default_key.dart';
import 'package:fushi/src/media/video/subtitle/configured_subtitle_providers.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/media/video/subtitle/embedded_reference_subtitle_sync.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi_engine/media/video/organize/video_filename_organize_service.dart'
    show VideoFilenameOrganizeService;
import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/models/bt_site_preferences.dart';
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart';
import 'package:fushi/src/sync/app_download_host.dart';
import 'package:fushi/src/sync/app_peer_torrent_engine.dart';
import 'package:fushi/src/sync/app_host_services.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/platform/host_platform.dart';

/// [DownloadCenterHost] 对宿主（AppModel）的最小接口：每次用到时现读当前这一代的连接、
/// 偏好仓库与库会话（不在构造时绑定某一代）。
abstract interface class DownloadCenterContext {
  /// 当前这一代的连接。
  FushiDatabase get database;

  /// 当前这一代的偏好仓库。
  PreferencesRepository get prefsRepo;

  /// 当前开着的库会话；没有开着的（换库窗口 / 未初始化）为 null。
  DatabaseSession? get currentDatabaseSession;

  /// 当前开着的库会话；没有就抛（下载中心只在库开着时启动）。
  DatabaseSession requireDatabaseSession();

  /// 功能模块开关（「浏览」= 下载中心的模块门）。
  ModuleVisibility get moduleVisibility;

  /// 数据库目录（下载根换根日志落在它旁边）。
  Directory get databaseDirectory;

  /// app 数据目录（手动添加的 .torrent 元数据落在它下面）。
  Directory get appDirectory;

  /// 当前界面语言（下载导入后刮削的资料语言默认跟随它）。
  Locale get appLocale;

  /// 下载发现链路共用的 HTTP client 工厂（全应用同一个代理出口）。
  Future<http.Client> createDownloadHttpClient();

  /// 自动下载路径共用的字幕对齐钩子。
  AutomaticSubtitleAligner get alignDownloadedSubtitle;

  /// 更新提醒域（下载管线把「下好了」投进更新中心）。
  AppUpdatesHost get appUpdates;

  /// 发现域（它的导入执行器接手手动添加的非视频内容、「只下载」的有声书按域入库）。
  DiscoveryHost get discoveryHost;

  /// 有声书「转录后入库」队列（下载管线起来时从断点续跑）。
  AudiobookTranscribeImportQueue get audiobookTranscribeImportQueue;

  /// 下载发布里随附的 CD / OST 交给 [db] 这一代的音乐库（下载入库不走来源扫描）。
  ///
  /// 这两条交接由宿主给：音乐入库 / 来源扫描在 `media/` 层，它们的 import 闭包连到
  /// AppModel（`import_cycle_guard_test` 要求 `models/` 下的文件闭包不碰 AppModel）。
  DownloadReleaseAudioHandOff releaseAudioHandOffFor(FushiDatabase db);

  /// 补搬走的外挂件里，早先被误收成「歌」的整片外挂音轨：重扫 [db] 这一代里所在的音乐来源。
  DownloadReleaseCompanionsRelocated releaseCompanionsRelocatedFor(
    FushiDatabase db,
  );
}

/// 下载中心这一域（架构重构 F7 第二轮）：下载根（生效根 / 历史根 / 换根与搬内容）、视频
/// 下载流水线运行时（流水线 / 订阅 / 保活 / 刮削协调 / 补字幕 / 来源注册表 / 后端 / 缺字幕
/// 重试）、内置 libtorrent 引擎（懒建会话、resume 保留集合、续传恢复、退出落盘、网络诊断）、
/// 下载后端的落点 / 认领规则，以及互联 host 的代下载面与借出引擎。
///
/// 进程级：库会话换代时，握连接的运行时登记在那一代上随它收尾，下一代由
/// [ensureDownloadCenterRunning] 重新拉起；依赖经 [DownloadCenterContext]（AppModel 实现）现取。
/// 状态变化经本类自己的通知发出（[downloadCenterProvider] 的依赖方据此重建；AppModel 把它接到
/// 自己的全局广播上，与拆分前的重建时机一致）。
class DownloadCenterHost extends ChangeNotifier {
  DownloadCenterHost(this._context);

  final DownloadCenterContext _context;

  /// 当前这一代的偏好仓库（每次现读）。
  PreferencesRepository get _prefs => _context.prefsRepo;

  Future<void> setQbConnectionConfig(QbConnectionConfig? config) async {
    await _prefs.setQbConnectionConfig(config);
    // 内置引擎资源限制即时生效（用户在设置里改限速/连接数后不必重启）。
    _applyEmbeddedTorrentLimits(config);
  }

  /// 把配置里的内置引擎资源限制应用到常驻宿主（宿主不存在则 no-op）。
  ///
  /// BUG-3577：宿主在专用工作 isolate 里，这里只是按序投递命令（工作 isolate
  /// 逐条执行，先后依赖照旧成立），不等回执、不碰 FFI。投递一律走
  /// [EmbeddedTorrentHostClient.post]：工作 isolate 抛错 / 已关时错误进日志，
  /// 不变成 zone 未处理异步错误。
  void _applyEmbeddedTorrentLimits(QbConnectionConfig? config) {
    final EmbeddedTorrentHostClient? host = _embeddedTorrentHost;
    if (host == null) return;
    // 限速 / 内存预算 / 会话级设置 / 反吸血 / 上传策略：与无头服务端共用同一份
    // 下发序列（BUG-5160），见 [EmbeddedTorrentHostClient.postConfig]。
    host.postConfig(effectiveTorrentConfig(config));
    // P2P 代理（默认直连；用户在系统设置里单独开启才跟全局代理）。
    applyEmbeddedTorrentProxy();
  }

  /// schema v78 的通用视频下载闭环的整套运行时（流水线 / 订阅 / 保活 / 刮削协调 / 补字幕 /
  /// 来源注册表 / 后端 / 缺字幕重试，见 [VideoDownloadPipelineRuntime]）。旧 JSON service
  /// 仅继续兼容本次启动后由旧对话框新写入的计划；启动前已有 JSON 会先迁入这里并归档。
  ///
  /// 槽位里存的就是握着这一代连接的那些对象本身：它们只在 [OwnedSlot.obtain] 的工厂里
  /// 构造（[_buildVideoDownloadPipelineRuntime]，工厂之前的异步准备只建不握连接的来源
  /// client），构造即登记在这一代上、随这一代收尾，下一代拿到的一定是按新连接重建的一套。
  /// 排空上限只由退出路径给（[DatabaseSession.drainTimeout]，见
  /// [VideoDownloadPipelineService.stop]）：迁移导入 / 备份导入 / 数据根迁移要等到真收尾。
  late final OwnedSlot<VideoDownloadPipelineRuntime>
  _videoDownloadPipelineRuntimeSlot = OwnedSlot<VideoDownloadPipelineRuntime>(
    'videoDownloadPipelineRuntime',
    (VideoDownloadPipelineRuntime runtime) => runtime.dispose(),
  );
  VideoDownloadPipelineRuntime? get _videoDownloadPipelineRuntime =>
      _videoDownloadPipelineRuntimeSlot.valueOrNull;

  /// 「这一代要下载流水线运行时」（BUG-1738 的语义位）+ 这一代运行时的启动 / 重建队列。
  ///
  /// [reloadVideoDownloadPipelineRuntime] 曾拿 `_videoDownloadPipelineService
  /// == null` 当门闩，把「还没到启动时机」和「重启中途失败死掉」混成一态：一旦启动抛出，
  /// service 永久留 null，此后所有设置变更都在门闩上原地返回，管线再也救不回来。意图与
  /// 结果分开存：[startDownloadCenter] 走到该起运行时那一步时把这一项登记在它那一代
  /// 上（意图），运行时本身在 [_videoDownloadPipelineRuntimeSlot]（结果，可能因启动失败
  /// 而空着，下一次设置变更再建）。这一代关闭时两者都清空；这一项的收尾等在飞的启动 /
  /// 重建落地（它们停在各自的 await 上，见 [DatabaseSession.whileOpen]）。
  late final OwnedSlot<_VideoDownloadPipelineLaunch>
  _videoDownloadPipelineLaunchSlot = OwnedSlot<_VideoDownloadPipelineLaunch>(
    'videoDownloadPipelineLaunch',
    (_VideoDownloadPipelineLaunch launch) => launch.lane.settled(),
  );
  VideoDownloadPipelineService? get _videoDownloadPipelineService =>
      _videoDownloadPipelineRuntime?.pipeline;
  VideoDownloadPipelineService? get videoDownloadPipelineService =>
      _videoDownloadPipelineService;
  VideoDownloadSubscriptionService? get _videoDownloadSubscriptionService =>
      _videoDownloadPipelineRuntime?.subscriptions;
  VideoDownloadSubscriptionService? get videoDownloadSubscriptionService =>
      _videoDownloadSubscriptionService;
  VideoResourceRegistry? get _videoResourceRegistry =>
      _videoDownloadPipelineRuntime?.providers.resources;
  VideoResourceRegistry? get videoResourceRegistry => _videoResourceRegistry;
  VideoSubtitleRegistry? get _videoSubtitleRegistry =>
      _videoDownloadPipelineRuntime?.providers.subtitles;
  VideoSubtitleRegistry? get videoSubtitleRegistry => _videoSubtitleRegistry;

  // 交互式查字幕（字幕工作台 / 浏览器扩展桥）按需建的字幕来源 registry（下载管线
  // 没起时才有值）。
  VideoSubtitleRegistry? _onDemandSubtitleRegistry;

  /// 交互式查字幕用的字幕来源 registry：视频的字幕工作台（单集 / 合集）与浏览器
  /// 扩展的查字幕桥共用这一个入口。
  ///
  /// 优先复用下载管线那一套（同一批 provider 实例、同一份 AJATT 目录缓存）。但
  /// 管线只在**浏览（下载）模块开着**、且 [startDownloadCenter] 跑完前面的
  /// 旧任务迁移 / torrent 会话恢复之后才启动，而「给一个视频找字幕」跟下不下载种子
  /// 毫无关系。BUG-3000：字幕工作台曾直接读 [videoSubtitleRegistry]，管线没起来
  /// （模块关着 / 启动途中 / 启动抛错）时拿到 null，合集页就报「请先填写 Jimaku
  /// API key」、单集页静默显示「找不到字幕」——哪怕输入框里的 key 好好的。所以管线
  /// 不在时按同一份工厂现建一套，缓存复用；配置变更由
  /// [reloadVideoDownloadPipelineRuntime] 统一作废。
  ///
  /// 返回 null = 一个来源都没配（全部关闭 / 缺 key）。
  Future<VideoSubtitleRegistry?> subtitleSearchRegistry() async {
    final VideoSubtitleRegistry? pipeline = _videoSubtitleRegistry;
    if (pipeline != null) {
      // 管线起来了就不再留第二套（多一套 = 多一份 http client + 多一份 9 MB 目录）。
      _disposeOnDemandSubtitleRegistry();
      return pipeline.providers.isEmpty ? null : pipeline;
    }
    final VideoSubtitleRegistry? cached = _onDemandSubtitleRegistry;
    if (cached != null) return cached;
    final List<VideoSubtitleProvider> providers =
        await createConfiguredVideoSubtitleProviders(
          prefs: _prefs,
          httpClientFactory: _context.createDownloadHttpClient,
          supportRootProvider: AppPaths.supportRootDirectory,
        );
    if (providers.isEmpty) return null;
    return _onDemandSubtitleRegistry = VideoSubtitleRegistry(providers);
  }

  void _disposeOnDemandSubtitleRegistry() {
    _onDemandSubtitleRegistry?.close();
    _onDemandSubtitleRegistry = null;
  }

  /// 刮削后自动补字幕（BUG-1698）。与 [_videoSubtitleRegistry] 同生命周期：
  /// 用户改了字幕来源/语言后 `reloadVideoDownloadPipelineRuntime` 会一起重建。
  VideoSubtitleBackfillService? get _videoSubtitleBackfillService =>
      _videoDownloadPipelineRuntime?.subtitleBackfill;

  /// 控制通道（`fushi_cli video sub-fetch / sub-search / sub-get`）用的同一个服务；
  /// 下载管线运行时没起来时为 null。
  VideoSubtitleBackfillService? get videoSubtitleBackfillService =>
      _videoSubtitleBackfillService;

  /// 每系列字幕语言记忆（[_seriesSubtitleLanguage] 的公开入口）。
  String? seriesSubtitleLanguage(String seriesKey) =>
      _seriesSubtitleLanguage(seriesKey);

  /// 下载后缺字幕的定期重试（[retryUnavailableDownloadSubtitles]）在跑一轮。定时器本身
  /// 属于运行时（[VideoDownloadPipelineRuntime]），与下载管线同起停；每行自带退避间隔，
  /// 周期只决定多久看一眼有没有到期的行。
  bool _downloadSubtitleRetryRunning = false;

  /// 跑一轮下载后缺字幕重试，[database] 与 [service] 是定时器所属那套运行时的。闸门与
  /// 刮削后补字幕相同：偏好关了 / 没配任何在线字幕来源时整轮静默跳过；上一轮还没跑完就
  /// 不叠加。
  Future<void> _retryDownloadSubtitles(
    FushiDatabase database,
    VideoSubtitleBackfillService service,
  ) async {
    if (_downloadSubtitleRetryRunning ||
        !_prefs.videoSubtitleBackfillAfterScrape) {
      return;
    }
    if (service.registry.providers.isEmpty) return;
    _downloadSubtitleRetryRunning = true;
    try {
      final DownloadSubtitleRetryReport report =
          await runDownloadSubtitleRetryRound(
            database: database,
            service: service,
            seriesLanguage: _seriesSubtitleLanguage,
            now: DateTime.now(),
          );
      if (report.attempted > 0) {
        debugPrint(
          '[subtitle-retry] attempted ${report.attempted}, '
          'installed ${report.installed}, settled ${report.settled}',
        );
      }
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log(
        'AppModel._retryDownloadSubtitles',
        e,
        stack,
      );
    } finally {
      _downloadSubtitleRetryRunning = false;
    }
  }

  /// 内置 libtorrent 下载宿主。**懒建**：只在第一次真的要用下载后端时才创建
  /// （见 [_ensureEmbeddedTorrentHost]）；DLL 缺失/加载失败为 null，服务回退外接
  /// qb。app 释放时 dispose。
  ///
  /// BUG-1053：以前是在 [startDownloadCenter] 里对**所有桌面用户无条件**
  /// 创建——而创建 = 起一个 libtorrent session（绑 6881 TCP+UDP + 默认开 DHT）。
  /// 于是没有任何下载任务的用户，只要 Fushi 开着就一直在跑全球 DHT，路由器
  /// NAT/conntrack 被小包撑爆 → 整机网络周期性高延迟，关掉 Fushi 即恢复。
  ///
  /// BUG-3577：这里只持有工作 isolate 的客户端，宿主与 session 本体在工作
  /// isolate 里——UI isolate 不碰 libtorrent 的任何同步 FFI。
  ///
  /// 槽位管懒建去重（同一时刻只起一个工作 isolate）、释放与懒建竞发，以及
  /// 工作 isolate 意外退出后摘下失效客户端（下次需要时重建，见
  /// [_onEmbeddedTorrentHostLost]）。
  final EmbeddedTorrentHostSlot _embeddedTorrentHostSlot =
      EmbeddedTorrentHostSlot();
  EmbeddedTorrentHostClient? get _embeddedTorrentHost =>
      _embeddedTorrentHostSlot.current;
  EmbeddedTorrentHostClient? get embeddedTorrentHost => _embeddedTorrentHost;

  /// 内置引擎当前会话的 resume 落盘口；没有会话时为 null（不为存 resume 去建会话）。
  /// 投递后的 checkpoint 与周期保存只经它落盘；测试换成可观察的替身。
  @visibleForTesting
  EmbeddedResumeSnapshotSaver? get embeddedResumeSnapshotSaver =>
      _embeddedTorrentHost?.saveResumeSnapshot;

  /// 进程退出前把 resume 写穿（登记在 [ExitFlushRegistry]，见
  /// [_flushEmbeddedTorrentForExit]）。
  ExitFlushCallback? _embeddedTorrentExitFlush;

  /// BUG-2950：内置引擎会话级网络诊断（fake-ip 掐断 UDP / DHT 不可达）。
  /// 下载页横幅与种子详情的网络行照此展示；host 未建时恒为 none。
  final ValueNotifier<TorrentNetworkIssue> torrentNetworkIssue =
      ValueNotifier<TorrentNetworkIssue>(TorrentNetworkIssue.none);

  TrackerSubscriptionService? _trackerSubscriptionService;
  TrackerSubscriptionService get _trackers =>
      _trackerSubscriptionService ??= TrackerSubscriptionService(
        httpClientFactory: _context.createDownloadHttpClient,
      );

  /// 下载后端的唯一构造工厂（选择规则与构造都在引擎
  /// `torrent_backend_selection.dart`，与无头服务端同一份）：内置引擎走懒建的
  /// 共享会话，互联设备借已配对 host 的引擎，三种后端挂同一份 tracker 订阅。
  /// 每次现建（无状态）：互联来源现读当前一代的库，不在字段里绑住某一代。
  TorrentBackendFactory get _torrentBackends => TorrentBackendFactory(
    embedded: AppEmbeddedTorrentBackendSource(
      supported: _supportsEmbeddedTorrent,
      capabilities: _embeddedTorrentHostCapabilities,
      ensure: _ensureEmbeddedTorrentHost,
      holdsTorrents: _embeddedTorrentMayHoldTorrents,
    ),
    remote: AppRemoteTorrentBackendSource(
      () => SyncRepository(_context.database),
    ),
    trackers: _trackers,
  );

  Future<List<String>> refreshTrackerSubscription({
    String? sourceUrl,
    bool forceRefresh = true,
  }) {
    final QbConnectionConfig config = effectiveTorrentConfig(
      _prefs.qbConnectionConfig,
    );
    return _trackers.fetch(
      sourceUrl ?? config.trackerSubscriptionUrl,
      forceRefresh: forceRefresh,
    );
  }

  /// 内置下载根集合（懒建 host 时需要）。[startDownloadCenter] 里算好存下，
  /// 避免懒建路径再去 await 一次目录解析。TODO-1961：活动根 = 用户配置目录（未配置
  /// 或不可用时 = 默认根），历史根让改过目录的旧任务在下载页仍然可见。
  TorrentSaveRoots? _embeddedTorrentSaveRoots;

  /// 默认下载根 `<documents>/anime_downloads/content`（设置页展示与「恢复默认」用）。
  String? _downloadDefaultSaveRoot;

  /// TODO-1961-a：resume data 目录 `<documents>/anime_downloads/resume`。
  /// 与 `plans/` / `subs/` 同级 —— 它是 app 状态（哪些种子该活着），跟数据根走，
  /// **不**跟用户配置的下载根走。
  String? _embeddedTorrentResumeDir;

  /// 数据根迁移前已经释放内置引擎（见 [releaseEmbeddedTorrentForDataRootMove]）。
  bool _embeddedTorrentReleasedForDataRootMove = false;

  /// BUG-3541：数据根迁移搬文件**之前**停下内置 torrent 引擎。
  ///
  /// 引擎握着下载内容的文件句柄（Windows 上目录 rename 会因此失败），也会把
  /// resume 按**旧绝对路径**落到旧 resume 目录。这里先强制落一次 resume（让迁移器
  /// 改写的是最新状态），再关 session，并禁止本进程再懒建——迁移成功后进程重启，
  /// 新进程按改写过的 resume 恢复。
  ///
  /// 返回时 session 已关、文件句柄已放（在途的懒建也等它落地后一并关掉）。
  Future<void> releaseEmbeddedTorrentForDataRootMove() async {
    _embeddedTorrentReleasedForDataRootMove = true;
    _stopTorrentNetworkMonitor();
    final Future<EmbeddedTorrentHostClient?> releasing =
        _embeddedTorrentHostSlot.take();
    _unregisterEmbeddedTorrentExitFlush();
    final EmbeddedTorrentHostClient? host = await releasing;
    await host?.dispose();
  }

  /// 内置引擎 resume 的持有登记：还没导入下载管线的旧 JSON 计划（v183 宿主步骤
  /// `n1/legacy_plans_final` 没提交 / 进了隔离区的，见 [pendingLegacyPlanTorrentIds]）、
  /// Drift 下载任务、远程租约三类持有者各报各的全量，保留集合由登记派生
  /// （[TorrentRetentionLedger]）。三类都报过之前保留集合不完整，宿主的剪枝 / 恢复一律
  /// 拒绝——不靠启动顺序防删光。登记一变就推给宿主（[_publishTorrentRetention]），宿主的
  /// 保存 / 关闭只读它。
  final TorrentRetentionLedger _torrentRetention =
      TorrentRetentionLedger(const <TorrentRetentionHolder>{
        TorrentRetentionHolder.legacyPlans,
        TorrentRetentionHolder.downloadJobs,
        TorrentRetentionHolder.peerLeases,
      });

  /// 当前保留集合（不完整 = 还有持有者没报过）。
  @visibleForTesting
  TorrentRetention get torrentRetentionForTesting => _torrentRetention.current;

  /// 已配对设备借本机引擎下载时登记的种子（`/api/torrent-engine`）。下载中心起来、
  /// 数据根定下来后才建；作为 [TorrentRetentionHolder.peerLeases] 登记，否则 resume
  /// 剪枝会删掉远程任务、重启后也不续传。
  PeerTorrentLeaseStore? _peerTorrentLeases;

  /// 启动时用户配置的下载目录不可用（不存在且建不出/写不进）时记下原因与路径，
  /// 设置页据此显示警告。**不静默**：回退默认根这件事必须让用户看见。
  DownloadSaveRootIssue? _downloadSaveRootIssue;
  String? _downloadSaveRootRejectedPath;

  /// 内置宿主**能**建出来时同步给出 DLL 能力（不建 session、不起 isolate）；
  /// 不支持的平台 / 无保存路径 / 已为数据根迁移释放 / DLL 不可用 → null，调用方
  /// 回退外接 qb。同步的后端工厂靠它决定交不交内置代理。
  ///
  /// 这是 app 里「内置引擎此刻能不能接任务」的唯一来源：后端工厂的能力快照
  /// （[TorrentBackendFactory.availability]）读它，[isEmbeddedTorrentReady]、就绪判据、
  /// 落点身份、可借出能力都从那份快照派生，不再各自手搭。
  EmbeddedTorrentHostCapabilities? _embeddedTorrentHostCapabilities() {
    // 会话已经开着：就是它的能力。
    final EmbeddedTorrentHostClient? open = _embeddedTorrentHost;
    if (open != null) return open.capabilities;
    // 数据根迁移已把引擎停下、resume 交给迁移器改写（BUG-3541）：本进程随后
    // 重启，不得再懒建一个按旧路径落盘的 session。
    if (!isEmbeddedTorrentHostPrepared || !supportsEmbeddedTorrent) {
      return null;
    }
    return probeEmbeddedTorrentCapabilities();
  }

  /// 需要真会话时才建（幂等、并发去重）。不支持的平台 / 无保存路径 / DLL 不可用
  /// → null，调用方自然回退外接 qb。
  ///
  /// 完成时用户配置已经在工作 isolate 里铺好（握手之前，见
  /// [EmbeddedTorrentHostOpenArgs.config]）：等这个 future 的代理随后发出的 add
  /// 一定在限速/会话设置/上传策略生效之后执行。
  Future<EmbeddedTorrentHostClient?> _ensureEmbeddedTorrentHost() {
    return _embeddedTorrentHostSlot.ensure(
      () {
        if (_embeddedTorrentHostCapabilities() == null) return null;
        final TorrentSaveRoots roots = _embeddedTorrentSaveRoots!;
        final String resumeDir = _embeddedTorrentResumeDir!;
        return _openEmbeddedTorrentHost(
          EmbeddedTorrentHostOpenArgs(
            baseSavePath: roots.active,
            // 已保存的资源限制 / 会话设置 / 上传策略在握手与维护时钟之前铺上：宿主
            // 从不按默认配置跑一拍策略（BUG-6236）。
            config: effectiveTorrentConfig(_prefs.qbConnectionConfig),
            legacySavePaths: roots.legacy.toList(growable: false),
            resumeDir: resumeDir,
            retention: _torrentRetention.current,
            // 恢复阶段先保持 DHT 静默；host 读完 torrent 状态后再按实际下载/
            // 允许做种工作恢复用户配置，避免仅有历史 resume 时启动即广播。
            enableDht: false,
          ),
        );
      },
      onOpened: _onEmbeddedTorrentHostOpened,
      onLost: _onEmbeddedTorrentHostLost,
    );
  }

  /// 起工作 isolate 并在其中打开宿主（DownloadCenterHost 里唯一建 session 的调用点）。
  Future<EmbeddedTorrentHostClient?> _openEmbeddedTorrentHost(
    EmbeddedTorrentHostOpenArgs args,
  ) {
    return EmbeddedTorrentHostClient.open(args);
  }

  /// 客户端挂进槽位（仍归本 AppModel 所有）后同步调用。
  void _onEmbeddedTorrentHostOpened(EmbeddedTorrentHostClient host) {
    // 资源限制 / 会话设置 / 上传策略已随打开参数在工作 isolate 里铺好；代理不在
    // 引擎配置里（跟系统代理设置走），这里补上。
    applyEmbeddedTorrentProxy();
    _startTorrentNetworkMonitor();
    _embeddedTorrentExitFlush ??= ExitFlushRegistry.instance.register(
      _flushEmbeddedTorrentForExit,
    );
  }

  /// 工作 isolate 意外退出（崩溃 / 未捕获错误；它在退出前已关掉 session）：
  /// 槽位已摘下失效客户端，这里停掉只服务它的网络监视。下一次要用内置引擎时
  /// [_ensureEmbeddedTorrentHost] 按当前保留集合重建并恢复 resume；退出 flush
  /// 读的是槽位当前值，留着登记即可。
  void _onEmbeddedTorrentHostLost(EmbeddedTorrentHostClient host) {
    _stopTorrentNetworkMonitor();
    debugPrint(
      '[torrent] embedded torrent worker exited unexpectedly; '
      'the session will be rebuilt on next use',
    );
  }

  /// 退出 flush：把最新 resume 写穿（不关 session，进程随后 `exit(0)`）。
  /// 桌面退出走 flush 后快杀、不经 [dispose]，没有这一步，「退出前最后一次保存」
  /// 根本不会发生，只剩最多一分钟前的周期保存。
  Future<void> _flushEmbeddedTorrentForExit() async {
    await _embeddedTorrentHost?.flushResumeForExit();
  }

  void _unregisterEmbeddedTorrentExitFlush() {
    final ExitFlushCallback? flush = _embeddedTorrentExitFlush;
    _embeddedTorrentExitFlush = null;
    if (flush != null) ExitFlushRegistry.instance.unregister(flush);
  }

  // ── BUG-2950：fake-ip 绕行 + 会话级网络诊断 ──────────────────────────────
  //
  // DHT 每次从停到跑（host 按有无下载/做种任务启停 DHT）时：重新判一次系统 DNS
  // 是否 fake-ip；是就经 DoH 拿 DHT 引导点与公共 UDP tracker 的真实 IP，节点灌进
  // 路由表、tracker 追加到所有任务。诊断按 DHT 实际运行状态算，DHT 闲置时不报。

  Timer? _torrentNetworkTimer;
  bool _torrentFakeIpDetected = false;
  FakeIpTorrentBypass _torrentFakeIpBypass = FakeIpTorrentBypass.empty;
  DateTime? _torrentDhtRunningSince;
  bool _torrentBypassFed = false;
  bool _torrentFakeIpProbing = false;

  static const Duration _kTorrentNetworkTick = Duration(seconds: 20);

  void _startTorrentNetworkMonitor() {
    _torrentNetworkTimer?.cancel();
    _torrentNetworkTimer = Timer.periodic(
      _kTorrentNetworkTick,
      (_) => unawaited(_torrentNetworkTick()),
    );
    unawaited(_torrentNetworkTick());
  }

  void _stopTorrentNetworkMonitor() {
    _torrentNetworkTimer?.cancel();
    _torrentNetworkTimer = null;
    _torrentDhtRunningSince = null;
    _torrentBypassFed = false;
    torrentNetworkIssue.value = TorrentNetworkIssue.none;
  }

  Future<void> _torrentNetworkTick() async {
    final EmbeddedTorrentHostClient? host = _embeddedTorrentHost;
    if (host == null) {
      torrentNetworkIssue.value = TorrentNetworkIssue.none;
      return;
    }
    final FtSessionStatus? status;
    try {
      status = await host.sessionStatus();
    } on EmbeddedTorrentWorkerClosed {
      return; // 宿主在这次查询途中被释放。
    } on Exception catch (e, stack) {
      // 业务失败（工作 isolate 里命令抛出的原 Exception）：记日志、这一轮不判。定时器里
      // unawaited 跑的，不接住就是 zone 未处理异步错误；Error（加载失败 / 程序错误）照常抛。
      ErrorLogService.instance.log('AppModel.torrentNetworkTick', e, stack);
      return;
    }
    // 等回执期间 AppModel 可能已 dispose / host 被换掉：通知器不再归本轮所有。
    if (status == null || !identical(host, _embeddedTorrentHost)) return;
    if (!status.dhtRunning) {
      _torrentDhtRunningSince = null;
      _torrentBypassFed = false;
    } else if (_torrentDhtRunningSince == null) {
      _torrentDhtRunningSince = DateTime.now();
      await _refreshTorrentFakeIpBypass(host);
      // DoH 探测期间 AppModel 可能已 dispose（host 置 null、notifier 已释放）
      // 或 host 被换掉：此时 host 与通知器都不再归本轮所有，不得再写。
      if (!identical(host, _embeddedTorrentHost)) return;
    }
    if (status.dhtRunning &&
        !_torrentBypassFed &&
        _torrentFakeIpBypass.dhtNodes.isNotEmpty) {
      host.post('addDhtNodes', host.addDhtNodes(_torrentFakeIpBypass.dhtNodes));
      _torrentBypassFed = true;
    }
    final DateTime? since = _torrentDhtRunningSince;
    torrentNetworkIssue.value = diagnoseTorrentNetwork(
      dhtEnabled: status.dhtRunning,
      dhtNodes: status.dhtNodes,
      sessionAge: since == null
          ? Duration.zero
          : DateTime.now().difference(since),
      fakeIpDetected: _torrentFakeIpDetected,
    );
  }

  Future<void> _refreshTorrentFakeIpBypass(
    EmbeddedTorrentHostClient host,
  ) async {
    if (_torrentFakeIpProbing) return;
    _torrentFakeIpProbing = true;
    try {
      _torrentFakeIpDetected = await isFakeIpDnsActive();
      if (!_torrentFakeIpDetected) {
        _torrentFakeIpBypass = FakeIpTorrentBypass.empty;
        return;
      }
      final http.Client client = createAppHttpIoClient();
      try {
        _torrentFakeIpBypass = await resolveFakeIpTorrentBypass(
          doh: DohResolver(client: client),
          udpTrackers: kPublicTrackers,
        );
      } finally {
        client.close();
      }
      _torrentBypassFed = false;
      if (identical(host, _embeddedTorrentHost)) {
        host.post(
          'setExtraTrackers',
          host.setExtraTrackers(_torrentFakeIpBypass.trackers),
        );
      }
      debugPrint(
        '[torrent] fake-ip DNS detected; real-IP bypass: '
        '${_torrentFakeIpBypass.dhtNodes.length} DHT nodes, '
        '${_torrentFakeIpBypass.trackers.length} UDP trackers',
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('AppModel.torrentFakeIpBypass', e, stack);
    } finally {
      _torrentFakeIpProbing = false;
    }
  }

  /// 默认下载根（未解析完成前为空串）。
  String get downloadDefaultSaveRoot => _downloadDefaultSaveRoot ?? '';

  /// 解析并记下默认下载根 `<documents>/anime_downloads/content`。幂等。
  ///
  /// 与下载中心（[startDownloadCenter]）解耦：那条服务只在「浏览」模块启用时
  /// 才起（iOS 上恒不可用），而 iOS 照样能从用户自配服务器「下载到本机」，
  /// 落点不能依赖它有没有跑过（[discoveryDownloadDirFor]）。
  Future<String> _resolveDownloadDefaultSaveRoot() async {
    final String? known = _downloadDefaultSaveRoot;
    if (known != null) return known;
    return _downloadDefaultSaveRoot = await DownloadRoot.defaultRoot();
  }

  /// 本会话已经探测过可用性的配置下载根（[_effectiveDownloadSaveRoot] 只探一次）。
  String? _downloadSaveRootProbed;

  /// 当前生效的下载根：用户配置的目录（可用时）→ 默认根。
  ///
  /// 配置目录不可用（拔掉的 SD 卡 / 外置盘）时回退默认根并记下原因，设置页显示
  /// 警告——与下载中心启动时的判据同一个（[checkDownloadSaveRoot]），但不依赖下载
  /// 中心起没起：在线漫画、音乐插件、发现页下载在 iOS / 「浏览」关闭时也要落盘。
  Future<String> _effectiveDownloadSaveRoot() async {
    final String? active = _embeddedTorrentSaveRoots?.active;
    if (active != null && active.isNotEmpty) return active;
    final String configured = _prefs.downloadSaveRoot.trim();
    if (configured.isEmpty) return _resolveDownloadDefaultSaveRoot();
    if (_downloadSaveRootProbed != configured) {
      final DownloadSaveRootIssue? issue = await checkDownloadSaveRoot(
        configured,
      );
      _downloadSaveRootProbed = configured;
      if (issue != null) {
        _downloadSaveRootIssue = issue;
        _downloadSaveRootRejectedPath = configured;
        notifyListeners();
      }
    }
    if (_downloadSaveRootRejectedPath == configured) {
      return _resolveDownloadDefaultSaveRoot();
    }
    return configured;
  }

  /// 当前下载布局：生效根 + 历史根（默认根与改目录前用过的根）。
  ///
  /// 所有下载域的落点都从这里派生（[DownloadRoot.install] 装的就是它）。
  Future<DownloadLayout> currentDownloadLayout() async {
    final String root = await _effectiveDownloadSaveRoot();
    final String defaultRoot = await _resolveDownloadDefaultSaveRoot();
    final List<String> history = decodeSaveRootHistory(
      _prefs.downloadSaveRootHistory,
    );
    return DownloadLayout(
      root: root,
      legacyRoots: <String>[defaultRoot, ...history],
    );
  }

  /// 当前生效的下载根（新任务落点）。未解析完成时回退到已保存的配置值/空串。
  String get downloadSaveRoot =>
      _embeddedTorrentSaveRoots?.active ??
      (_prefs.downloadSaveRoot.trim().isNotEmpty
          ? _prefs.downloadSaveRoot.trim()
          : downloadDefaultSaveRoot);

  /// 启动时配置目录不可用而回退默认根的原因（null = 没发生过回退）。
  DownloadSaveRootIssue? get downloadSaveRootIssue => _downloadSaveRootIssue;

  /// 被拒绝的配置目录（配合 [downloadSaveRootIssue] 提示用户具体是哪个目录）。
  String? get downloadSaveRootRejectedPath => _downloadSaveRootRejectedPath;

  /// TODO-1961：改下载目录。校验通过才落盘，**只影响之后新增的任务**——旧根进历史
  /// 根列表（下载页仍认得旧任务），已在跑的种子不动（不 move_storage）。
  /// 返回 null = 成功；非 null = 目录不可用的原因，调用方必须反馈给用户。
  Future<DownloadSaveRootIssue?> setDownloadSaveRoot(String newRoot) async {
    final String trimmed = newRoot.trim();
    if (trimmed.isEmpty) return DownloadSaveRootIssue.notAbsolute;
    final DownloadSaveRootIssue? issue = await checkDownloadSaveRoot(trimmed);
    if (issue != null) return issue;
    await _applyDownloadSaveRoot(trimmed, contentMoved: false);
    return null;
  }

  /// 恢复默认下载根（清空配置 key）。旧根同样降级为历史根，不丢任务。
  Future<void> resetDownloadSaveRoot() =>
      _applyDownloadSaveRoot('', contentMoved: false);

  /// 旧下载根里有没有可以搬的已下载内容（在线漫画 / 音乐插件曲目）。设置页据此
  /// 决定改目录时要不要问「把已下载的内容一起搬过去吗」。
  Future<bool> downloadRootHasMovableContent() async => _downloadRootMigrator()
      .hasMovableContent(await _effectiveDownloadSaveRoot());

  DownloadRootMigrator _downloadRootMigrator() => DownloadRootMigrator(
    database: _context.database,
    journal: File(
      AppStorageArea.downloadRootMoveJournal.pathUnder(
        _context.databaseDirectory.path,
      ),
    ),
  );

  /// 设置页的改下载根入口：[newRoot] 空串 = 恢复默认根。
  ///
  /// [moveContent]=true 时先把旧根里可搬的域（[kMigratableDownloadDomains]）落到新根，
  /// 落好后由迁移器在删旧目录**之前**提交新下载根（[_commitDownloadSaveRoot]，库里的行不动，
  /// 提交后按新根解析）；落文件或提交失败旧根原样生效、返回原因（不静默）。不搬时这些域
  /// 留在旧根，库里归下载根的行与新下载根在一个事务里提交（行按旧位置重新判根）。
  /// torrent 与发现页下载从不搬（见 [kMigratableDownloadDomains]）。[busyReason] 由
  /// 调用方给出（还有在写这些目录的下载任务时非空），非空则拒绝搬移。
  Future<({DownloadSaveRootIssue? issue, DownloadRootMoveReport? move})>
  changeDownloadSaveRoot(
    String newRoot, {
    required bool moveContent,
    String? busyReason,
  }) async {
    final String trimmed = newRoot.trim();
    if (trimmed.isNotEmpty) {
      final DownloadSaveRootIssue? issue = await checkDownloadSaveRoot(trimmed);
      if (issue != null) return (issue: issue, move: null);
    }
    if (!moveContent) {
      await _applyDownloadSaveRoot(trimmed, contentMoved: false);
      OnlineMangaReshelf.notifyChanged();
      return (issue: null, move: null);
    }
    final String previousActive = _activeDownloadSaveRootForHistory;
    final String oldRoot = await _effectiveDownloadSaveRoot();
    final String newActive = trimmed.isEmpty
        ? await _resolveDownloadDefaultSaveRoot()
        : trimmed;
    final DownloadRootMoveReport report = await _downloadRootMigrator().move(
      oldRoot: oldRoot,
      newRoot: newActive,
      busyReason: busyReason,
      commitRoot: () => _commitDownloadSaveRoot(
        trimmed,
        previousActive: previousActive,
        detachRows: false,
      ),
    );
    if (!report.succeeded) return (issue: null, move: report);
    _activateDownloadSaveRoot(trimmed, previousActive: previousActive);
    OnlineMangaReshelf.notifyChanged();
    return (issue: null, move: report);
  }

  /// 换根前的活动根（进历史根列表）。
  String get _activeDownloadSaveRootForHistory =>
      _embeddedTorrentSaveRoots?.active ?? _prefs.downloadSaveRoot.trim();

  /// 落盘 + 就地换活动根。[newRoot] 空串 = 恢复默认根。
  ///
  /// [contentMoved]=false：旧下载根里可搬域的产物留在原处，库里归下载根的行与新根在同一个
  /// 事务里提交（[DownloadRootMigrator.detach] 按旧位置重新判根）——否则它们会跟着下载根
  /// 解析到新根下不存在的位置。
  Future<void> _applyDownloadSaveRoot(
    String newRoot, {
    required bool contentMoved,
  }) async {
    final String previousActive = _activeDownloadSaveRootForHistory;
    await _commitDownloadSaveRoot(
      newRoot,
      previousActive: previousActive,
      detachRows: !contentMoved,
    );
    _activateDownloadSaveRoot(newRoot, previousActive: previousActive);
  }

  /// 提交新下载根（一个库事务）：[detachRows] 时先把归旧下载根的行改判根，再写根与历史根
  /// 偏好。下载根就是库里的偏好，行与根一起提交或一起回滚。
  Future<void> _commitDownloadSaveRoot(
    String newRoot, {
    required String previousActive,
    required bool detachRows,
  }) => _context.database.transaction(() async {
    if (detachRows) {
      await _downloadRootMigrator().detach(newRootPref: newRoot);
    }
    final List<String> history = decodeSaveRootHistory(
      _prefs.downloadSaveRootHistory,
    );
    await _prefs.setDownloadSaveRootWithHistory(
      root: newRoot,
      history: previousActive.isEmpty
          ? _prefs.downloadSaveRootHistory
          : encodeSaveRootHistory(<String>[previousActive, ...history]),
    );
  });

  /// 新下载根已提交后，就地换活动根（内存状态与下载会话，不碰库）。
  void _activateDownloadSaveRoot(
    String newRoot, {
    required String previousActive,
  }) {
    final String active = newRoot.trim().isEmpty
        ? downloadDefaultSaveRoot
        : newRoot.trim();
    final TorrentSaveRoots? existing = _embeddedTorrentSaveRoots;
    if (existing != null) {
      _embeddedTorrentSaveRoots = existing.withActive(active);
    } else if (active.isNotEmpty) {
      _embeddedTorrentSaveRoots = TorrentSaveRoots(
        active: active,
        legacy: <String>[
          if (previousActive.isNotEmpty) previousActive,
          ...decodeSaveRootHistory(_prefs.downloadSaveRootHistory),
        ],
      );
    }
    // 会话已在跑：就地换根，绝不重建 session（重建 = 掐断当前下载与做种）。
    final EmbeddedTorrentHostClient? host = _embeddedTorrentHost;
    if (active.isNotEmpty && host != null) {
      host.post('setActiveSaveRoot', host.setActiveSaveRoot(active));
    }
    // 用户显式改过目录，之前的启动回退警告作废。
    _downloadSaveRootProbed = null;
    _downloadSaveRootIssue = null;
    _downloadSaveRootRejectedPath = null;
    notifyListeners();
  }

  /// 在飞的 [startDownloadCenter]（并发去重用；落地后清空）。
  Future<void>? _downloadCenterStarting;

  /// 下载中心（内置引擎落盘路径 + 续传恢复 + 下载管线）的**唯一**启动入口：启动时
  /// 与「功能模块」开关打开「浏览」时都走这里，模块门也只在这里判。
  ///
  /// 反馈 cliIUL82nf：以前只有 init 在「浏览」开着时起一次服务，会话中途从
  /// [setModuleEnabled] 打开模块不补跑，[_embeddedTorrentSaveRoots] 一直是 null，
  /// 内置引擎被判未就绪，下载后端引导还把它说成「缺少运行库」。
  ///
  /// 并发调用共享同一个在飞 future（init 与模块开关可能撞在一起），完成后清空，
  /// 下次调用由 [startDownloadCenter] 自身的幂等判断兜住。失败只记日志、
  /// 不抛：调用方都是 fire-and-forget，或（下载后端引导）随后按就绪判据重读状态。
  Future<void> ensureDownloadCenterRunning() {
    // 在飞的启动只对它所属的那一代算数：上一代一开始关闭，它的启动就停在当时那个 await 上
    // （[DatabaseSession.whileOpen]），不能让新一代的调用搭它的车。
    final DatabaseSession? session = _context.currentDatabaseSession;
    final Future<void>? inFlight = _downloadCenterStarting;
    if (inFlight != null &&
        identical(_downloadCenterStartingSession, session)) {
      return inFlight;
    }
    if (!_context.moduleVisibility.isEnabled(ModuleId.browse)) {
      return Future<void>.value();
    }
    late final Future<void> starting;
    starting = () async {
      try {
        await startDownloadCenter();
      } on Exception catch (e, s) {
        // 启动所属的那一代在途中开始关闭：启动按设计停在那一步，不是失败，不记错误日志
        // （与 DatabaseWorkCancelledException 同一口径）。其余一律照记。
        final bool endedWithItsSession =
            e is DatabaseSessionClosedException &&
            session != null &&
            !session.isOpen;
        if (!endedWithItsSession) {
          ErrorLogService.instance.log('AppModel.startDownloadCenter', e, s);
        }
      } finally {
        if (identical(_downloadCenterStarting, starting)) {
          _downloadCenterStarting = null;
          _downloadCenterStartingSession = null;
        }
      }
      // 就绪判据（[isEmbeddedTorrentReady]）随服务启动而变：让读它的 UI 重算。宿主在启动
      // 途中已被销毁（进程收尾 / ProviderScope 卸载）时没有要重算的 UI，这次启动随宿主结束。
      if (!_disposed) notifyListeners();
    }();
    _downloadCenterStartingSession = session;
    return _downloadCenterStarting = starting;
  }

  /// [_downloadCenterStarting] 是替哪一代启动的。
  DatabaseSession? _downloadCenterStartingSession;

  /// 启动下载中心。幂等（这一代已起过就不重起）；失败由调用方记日志，不破坏 init。
  /// 生产代码不要直接调：走 [ensureDownloadCenterRunning]（模块门 + 并发去重）。
  Future<void> startDownloadCenter() async {
    // 幂等：这一代已登记过下载管线运行时（下载中心启动的最后一步）就不重起。
    if (_videoDownloadPipelineLaunchSlot.valueOrNull != null) return;
    // 整个启动只认它开始时的这一代：连接只取 `session.database`，偏好仓库只用这里取的
    // 这一份，每个 await 都经 `session.whileOpen`——这一代一开始关闭，启动就停在当时那个
    // await 上，后面的步骤（旧任务迁移、写进程级字段、建服务）不会跑到下一代的库上。已
    // 登记的服务由这一代的关闭收掉。`test/models/download_start_generation_guard_test.dart`
    // 守着这条写法。
    final DatabaseSession session = _context.requireDatabaseSession();
    final PreferencesRepository prefs = _prefs;
    final Directory baseDir = await session.whileOpen(
      AppPaths.areaDirectory(AppStorageArea.animeDownloads),
    );

    // 内置引擎宿主：桌面 + Android（iOS 无内置引擎）。默认下载根就在下载数据根下的
    // `content/` 子目录（分类再往下分）；TODO-1961 起用户可在设置里改成任意目录。
    //
    // BUG-1053：这里**只记路径，不建 session**。真正的 libtorrent session 会绑
    // 6881 并起 DHT，对没有下载任务的用户是纯粹的网络噪声（整机延迟）。改由
    // [_ensureEmbeddedTorrentHost] 在第一次真要用后端时懒建；管线没有任务就不
    // 取后端，所以空闲用户永远不会走到那一步。
    //
    // TODO-1961：配置目录不可写/建不出时**回退默认根并记下原因**（设置页显示警告），
    // 绝不静默把下载丢进一个写不进去的目录。默认根本身不预检——它是既有行为，
    // 首次 add 时 prepareCategory 会建，失败路径与改动前逐字节一致。
    final String defaultSaveRoot = await session.whileOpen(
      _resolveDownloadDefaultSaveRoot(),
    );
    String configuredRoot = prefs.downloadSaveRoot.trim();
    if (configuredRoot.isNotEmpty) {
      final DownloadSaveRootIssue? issue = await session.whileOpen(
        checkDownloadSaveRoot(configuredRoot),
      );
      if (issue != null) {
        _downloadSaveRootIssue = issue;
        _downloadSaveRootRejectedPath = configuredRoot;
        configuredRoot = '';
      }
    }
    _embeddedTorrentSaveRoots = resolveTorrentSaveRoots(
      defaultRoot: defaultSaveRoot,
      configuredRoot: configuredRoot,
      history: decodeSaveRootHistory(prefs.downloadSaveRootHistory),
    );
    _embeddedTorrentResumeDir = (await session.whileOpen(
      AppPaths.areaDirectory(EngineStorageArea.torrentFastResume),
    )).path;
    // 租约跟 resume 同在下载数据根下（数据根迁移时一起搬）；在下面第一次登记
    // 之前建好，那次登记才含远程任务（没建好时 peerLeases 未报，登记不完整）。
    final String leaseFile = path.join(baseDir.path, kPeerTorrentLeaseFileName);
    if (_peerTorrentLeases?.file.path != leaseFile) {
      _peerTorrentLeases = PeerTorrentLeaseStore(
        File(leaseFile),
        onChanged: _onPeerTorrentLeasesChanged,
      );
    }

    // 下面的续传恢复与下载管线都可能建出内置宿主。先把两类持有者（下载任务、远程
    // 租约）登记齐，宿主一建出来就能按完整保留集合恢复；顺序真被调乱也只是推迟恢复
    // （登记不完整时宿主拒绝剪枝 / 恢复，登记完整时自己补做），不会删 resume。维护
    // 扫描与 resume 周期落盘是内置引擎宿主自己的时钟（EmbeddedTorrentHost.runMaintenance），
    // 这里不另起节拍。
    await session.whileOpen(_refreshTorrentRetention(session));

    // TODO-1961-a：上次会话留下的种子在这里接回来（续传 + 继续做种）。
    //
    // BUG-1053 的边界必须守住：**只有真的有种子要恢复时才建 session**。
    // 判据是「resume 目录里有属于保留集合的 .resume 文件」——从没下载过东西的
    // 用户永远没有这种文件，于是永远不建 session、不绑端口、不起 DHT，与
    // BUG-1053 修复后的行为逐字节一致。
    await session.whileOpen(_restoreEmbeddedTorrentSession(session));
    await session.whileOpen(_launchVideoDownloadPipeline(session, prefs));
  }

  /// [session] 这一代要下载流水线运行时：先把意图登记在这一代上（见
  /// [_videoDownloadPipelineLaunchSlot]），再经它的队列起第一套。
  Future<void> _launchVideoDownloadPipeline(
    DatabaseSession session,
    PreferencesRepository prefs,
  ) {
    final _VideoDownloadPipelineLaunch launch = _videoDownloadPipelineLaunchSlot
        .obtain(session, () => _VideoDownloadPipelineLaunch(session, prefs));
    return launch.lane.run(() => _startVideoDownloadPipelineRuntime(launch));
  }

  /// 把这一代标成「要下载流水线运行时」并起第一套，不跑下载中心启动的其余步骤。
  @visibleForTesting
  Future<void> launchVideoDownloadPipelineForTesting() =>
      _launchVideoDownloadPipeline(_context.requireDatabaseSession(), _prefs);

  /// 宿主步骤 `n1/legacy_plans_final` 这一跳的下载后端（[db] 是刚升级完的主库）。
  ///
  /// 这一刻偏好仓库还没加载：下载配置直接从库里读（只读）。内置引擎不现连核对——引擎
  /// 宿主此刻还没起，懒建出来的宿主会跳过恢复、什么都列不出（旧计划因此全部绑不上，
  /// 随后 resume 被剪掉）；旧计划的 id 就是 infohash，按安装身份直接绑定。外接后端
  /// （qBittorrent / 下载设备）建**一个**后端实例、每个分类列一次种子，所有旧计划在这
  /// 份快照里核对（总时长由步骤封顶，见 [kLegacyExternalSnapshotTimeout]）。
  Future<LegacyDownloadBackend> legacyDownloadBackend(FushiDatabase db) async {
    final String? raw = await db.getPref(kQbConnectionConfigPrefKey);
    final QbConnectionConfig config = effectiveTorrentConfig(
      decodeQbConnectionConfig(
        raw == null ? '' : PrefCodec.decode<String>(raw, ''),
      ),
    );
    // 内置引擎与否按「本平台支不支持」判（不看宿主此刻就没就绪）：这一刻下载中心还没
    // 起、内置宿主的落盘根也还没登记，按就绪判据的落点规则（[TorrentBackendFactory.placement]）
    // 会把 `auto` 的内置用户误判成外接或「没落点」。
    final String resolved = config.resolveBackend(
      embeddedSupported: _supportsEmbeddedTorrent(),
    );
    if (resolved == QbConnectionConfig.backendEmbedded) {
      return LegacyEmbeddedDownloadBackend(config: config);
    }
    final VideoDownloadBackendIdentity identity;
    try {
      identity = buildVideoDownloadBackendIdentity(
        config: config,
        resolvedBackend: resolved,
        // 外接后端的身份不含安装 id。
        embeddedInstallationId: '',
      );
    } on VideoDownloadBackendUnavailable {
      // 没配可用的外接后端（qB 地址空 / 没选下载设备；iOS 没有内置引擎，默认就落在这里）：
      // 旧计划与订阅照样导入，标 needsAttention，等用户配好后端后在面板里处理。这一步是
      // abortStartup 步骤，漏接就整个启动失败（BUG-6040）。
      return const LegacyUnavailableDownloadBackend();
    }
    // 外接后端按配置精确取（[TorrentBackendFactory.exact]，与身份同一台），不走落点规则。
    return LegacyExternalDownloadBackend(
      config: config,
      identity: identity,
      snapshotCategories: legacyBackendTorrentLister(
        () =>
            _torrentBackends.exact(config) ??
            (throw TorrentBackendUnreachable(
              'no ${identity.kind} backend instance for the configured '
              'download backend',
            )),
      ),
    );
  }

  /// 宿主步骤 `n1/legacy_plans_final` 里旧订阅的落地来源：与新建订阅同一条规则
  /// （[pickDefaultVideoDownloadSource]）。这一刻偏好仓库还没加载，默认来源偏好直接从
  /// [db] 读。
  static Future<int?> legacySubscriptionTargetSourceId(FushiDatabase db) async {
    final String? raw = await db.getPref(kVideoDownloadTargetSourceIdPrefKey);
    final int preferred = raw == null ? 0 : PrefCodec.decode<int>(raw, 0);
    return pickDefaultVideoDownloadSource(
      await managedVideoDownloadSourcesIn(db),
      preferred: preferred > 0 ? preferred : null,
    )?.id;
  }

  /// 本机当前的落点后端（[TorrentBackendFactory.placement]，与就绪判据
  /// [readyVideoDownloadBackend]、服务端启动解析同一条规则）及按它建的身份。新任务落点
  /// 身份、旧任务迁移的认领、下载路径映射都从这**一个**值派生：配置已定成具体后端，
  /// `auto` 不会原样流到别处再按另一条规则解析（BUG-5731 复审：落点按落点规则、取后端
  /// 按 exact 规则时，`auto` + 内置不可用 + 配了 qB 的任务按 qB 身份落库、管线却取不到
  /// 后端而卡死）。管线认领已有任务走同形状的 [TorrentBackendFactory.claim]
  /// （[_resolveVideoDownloadBackend]）。没有落点时如实抛出「内置引擎不可用」/「后端没配好」。
  Future<_VideoDownloadPlacement> _videoDownloadPlacement(
    QbConnectionConfig config,
    PreferencesRepository prefs,
  ) async {
    final TorrentBackendFactory backends = _torrentBackends;
    final TorrentBackendPlacement? placement = backends.placement(config);
    final String installationId = await prefs
        .ensureVideoDownloadEmbeddedInstallationId();
    if (placement == null) {
      throwNoVideoDownloadPlacement(
        config,
        embeddedSupported: backends.embedded.supported,
      );
    }
    return (
      placement: placement,
      identity: buildVideoDownloadBackendIdentity(
        config: placement.config,
        resolvedBackend: placement.backend,
        embeddedInstallationId: installationId,
      ),
    );
  }

  /// 新任务的落点身份（[_videoDownloadPlacement] 的身份部分）。
  Future<VideoDownloadBackendIdentity> _currentVideoDownloadBackendIdentity(
    QbConnectionConfig config,
    PreferencesRepository prefs,
  ) async => (await _videoDownloadPlacement(config, prefs)).identity;

  /// 当前新任务的落点：后端实例身份 + 此刻设置里的投放分类。UI 只保存此快照，
  /// 流水线执行时还会再次对比 kind/profile/fingerprint，配置切换后不会被另一
  /// 实例隐式接管；分类则被快照进任务行，之后该任务始终用自己那一份，不再与
  /// 当前设置比较（BUG-1879）。
  ///
  /// 这里**只暴露落点**：裸身份没有「往哪投」，曾经的
  /// `currentVideoDownloadBackendIdentity()` 让调用方能拿到一个缺分类的落点，
  /// 已随 BUG-1879 一并删除，别再加回来。
  Future<VideoDownloadBackendTarget> currentVideoDownloadBackendTarget() async {
    final QbConnectionConfig config = effectiveTorrentConfig(
      _prefs.qbConnectionConfig,
    );
    return VideoDownloadBackendTarget(
      identity: await _currentVideoDownloadBackendIdentity(config, _prefs),
      category: config.category,
    );
  }

  /// 就绪的下载后端名（`embedded` / `qbittorrent`），null = 本机没配好。
  ///
  /// 下载页「添加任务」、发现页推送与互联 host 的代下载能力位共用这一个判据
  /// （`torrentBackendReady` 只是它的 bool 视图）。「地址非空」不够：
  /// [buildVideoDownloadBackendIdentity] 用 [normalizeQbBackendAddress] 解析身份，
  /// 它要求 http/https scheme + 非空 host，而 qb 用户最常见的手输形式恰恰是
  /// `127.0.0.1:8080`；两套判据一松一严时「非空」会放行 → 落库 → 身份解析抛
  /// ArgumentError → 调用方当「未配置」再弹一次配置引导，用户出不去。
  ///
  /// 规则本身是引擎的落点规则（[TorrentBackendFactory.placement]，与新任务落点身份、
  /// 管线取后端、服务端启动解析同一份解析结果）。
  String? get readyVideoDownloadBackend => _torrentBackends
      .placement(effectiveTorrentConfig(_prefs.qbConnectionConfig))
      ?.backend;

  /// 互联 host 的代下载 / 订阅面（设计 §3.3）：对端交来的任务投进本机管线。
  /// 全部按闭包现取——管线是 fire-and-forget 起来的，host 可能先绑上端口。
  late final AppDownloadHost appDownloadHost = AppDownloadHost(
    database: () => _context.database,
    pipeline: () => _videoDownloadPipelineService,
    backendTarget: currentVideoDownloadBackendTarget,
    readyBackend: () => readyVideoDownloadBackend,
    targetSourceId: _defaultVideoDownloadSourceId,
    resourceRegistry: () => _videoResourceRegistry,
    subscriptionService: () => _videoDownloadSubscriptionService,
    isManagedVideoSource: (int sourceId) async =>
        (await getManagedVideoDownloadSources()).any(
          (MediaSourceRow s) => s.id == sourceId,
        ),
    pathMappings: downloadPathMappingsForProfile,
  );

  /// 视频下载默认落地的受管来源：用户选的默认来源（还可用时），否则第一个可用的；
  /// 一个都没有 → null。对端代下载、番剧选种、`dl` 命令共用这一条规则。
  Future<MediaSourceRow?> defaultVideoDownloadSource() async =>
      pickDefaultVideoDownloadSource(
        await getManagedVideoDownloadSources(),
        preferred: _prefs.videoDownloadTargetSourceId,
      );

  /// [defaultVideoDownloadSource] 的 id（对端代下载 / 订阅面要的形态）。
  Future<int?> _defaultVideoDownloadSourceId() async =>
      (await defaultVideoDownloadSource())?.id;

  /// 只暴露当前设备可访问的本地受管视频来源，供发现页新任务/订阅选择。
  Future<List<MediaSourceRow>> getManagedVideoDownloadSources() =>
      managedVideoDownloadSourcesIn(_context.database);

  /// 起 [launch] 那一代的下载流水线运行时（已有一套就什么都不做）。只经
  /// `launch.lane` 调用：同一代里的启动与重建一次只跑一个。
  ///
  /// 两段：先异步准备不握连接的来源 client（[prepareVideoDownloadProviders]），再在
  /// [OwnedSlot.obtain] 的工厂里**同步**构造握连接的全部对象——登记被拒（准备途中这一代
  /// 开始关闭）时工厂不会执行，准备好的 client 当场关掉，什么都不留。
  Future<void> _startVideoDownloadPipelineRuntime(
    _VideoDownloadPipelineLaunch launch,
  ) async {
    if (_videoDownloadPipelineRuntime != null) return;
    final DatabaseSession session = launch.session;
    final PreferencesRepository prefs = launch.prefs;
    final Future<VideoDownloadProviderSet> preparing =
        prepareVideoDownloadProviders(prefs);
    final VideoDownloadProviderSet providers;
    try {
      providers = await session.whileOpen(preparing);
    } on DatabaseSessionClosedException {
      // 这一代在准备途中开始关闭：还在路上的那批 client 没人要了，落地后当场关。
      unawaited(
        preparing.then<void>(
          (VideoDownloadProviderSet abandoned) => abandoned.close(),
          onError: (Object _, StackTrace _) {},
        ),
      );
      rethrow;
    }
    bool adopted = false;
    final VideoDownloadPipelineRuntime runtime;
    try {
      runtime = _videoDownloadPipelineRuntimeSlot.obtain(session, () {
        final VideoDownloadPipelineRuntime built =
            _buildVideoDownloadPipelineRuntime(session, prefs, providers);
        adopted = true;
        return built;
      });
    } finally {
      if (!adopted) providers.close();
    }
    // 钩子之前入库的任务里的 CD 从没交过：启动补交一遍（幂等，已覆盖的目录不再登记）。
    unawaited(_replayReleaseAudioHandOff(runtime.pipeline));
    // 上次没跑完的「转录后入库」任务从断点续跑（转录进度落在 ASR 服务自己的
    // 任务目录里）。没有 ASR 的平台不建队列。
    if (isAsrSupported) {
      unawaited(_context.audiobookTranscribeImportQueue.load());
    }
    // BrowsePage may have rendered while this fire-and-forget runtime was
    // still starting. Publish the new service identity so its cached resource
    // dependencies are rebuilt instead of remaining permanently unavailable.
    notifyListeners();
  }

  /// 下载流水线运行时的外部来源 client（资源站 + 字幕站），按 [prefs] 当时的配置建。
  /// 不碰数据库。中途失败时已建好的那一半当场关掉。
  @protected
  @visibleForTesting
  Future<VideoDownloadProviderSet> prepareVideoDownloadProviders(
    PreferencesRepository prefs,
  ) async {
    final List<TorznabIndexerConfig> torznabIndexers =
        prefs.videoResourceTorznabConfigs;
    // 没有内置 BT 站：资源来源只有用户添加的 BT 站（每个启用站点一个 provider，
    // 装配点在引擎 createBtSiteResourceProviders，与无头服务端同一份）和 Torznab。
    // 改站点配置走 [setBtSites]，它会重建整条运行时。Torznab 没有启用的索引器
    // 就不是一个源，判据见 [torznabHasEnabledIndexer]（BUG-2818）。
    final List<VideoResourceProvider> resourceProviders =
        <VideoResourceProvider>[];
    try {
      resourceProviders.addAll(
        await createBtSiteResourceProviders(
          prefs.btSites,
          _context.createDownloadHttpClient,
        ),
      );
      if (torznabHasEnabledIndexer(torznabIndexers)) {
        resourceProviders.add(
          TorznabClient(
            indexers: torznabIndexers,
            client: await _context.createDownloadHttpClient(),
            closesClient: true,
          ),
        );
      }
      // 字幕来源的装配判据在 [createConfiguredVideoSubtitleProviders] 一处（浏览器
      // 扩展的查字幕桥用的是同一份工厂，不再自己判「哪家算配好了」）。
      final List<VideoSubtitleProvider> subtitleProviders =
          await createConfiguredVideoSubtitleProviders(
            prefs: prefs,
            httpClientFactory: _context.createDownloadHttpClient,
            supportRootProvider: AppPaths.supportRootDirectory,
          );
      return VideoDownloadProviderSet(
        resources: VideoResourceRegistry(resourceProviders),
        subtitles: VideoSubtitleRegistry(subtitleProviders),
      );
    } catch (_) {
      VideoResourceRegistry(resourceProviders).close();
      rethrow;
    }
  }

  /// 构造 [session] 这一代的整套下载流水线运行时。**同步**，只在
  /// [_videoDownloadPipelineRuntimeSlot] 的 `obtain` 工厂里调用；连接只取
  /// `session.database`、偏好只用 [prefs]。中途抛错时已建好的部分逆序收掉，不留半套。
  VideoDownloadPipelineRuntime _buildVideoDownloadPipelineRuntime(
    DatabaseSession session,
    PreferencesRepository prefs,
    VideoDownloadProviderSet providers,
  ) {
    final FushiDatabase db = session.database;
    // 已建好、还没交给运行时对象的部分：后面的构造抛错时逆序收掉。
    final List<void Function()> undo = <void Function()>[];
    try {
      return _assembleVideoDownloadPipelineRuntime(
        session,
        db,
        prefs,
        providers,
        undo,
      );
    } catch (_) {
      for (final void Function() step in undo.reversed) {
        step();
      }
      rethrow;
    }
  }

  /// [_buildVideoDownloadPipelineRuntime] 的构造本体；每建好一个要收尾的对象就把它的收尾
  /// 记进 [undo]。
  VideoDownloadPipelineRuntime _assembleVideoDownloadPipelineRuntime(
    DatabaseSession session,
    FushiDatabase db,
    PreferencesRepository prefs,
    VideoDownloadProviderSet providers,
    List<void Function()> undo,
  ) {
    final VideoResourceRegistry resources = providers.resources;
    final VideoSubtitleRegistry subtitles = providers.subtitles;
    final String configuredTmdbKey = prefs.prefOf<String>(
      kVideoScraperTmdbApiKeyPref,
      '',
    );
    final String preferredLanguage = prefs.jimakuDefaultLanguage.trim();
    final VideoSubtitleBackfillService backfill = VideoSubtitleBackfillService(
      registry: subtitles,
      subtitleAligner: _context.alignDownloadedSubtitle,
      preferredLanguages: <String>[
        if (preferredLanguage.isNotEmpty) preferredLanguage,
      ],
      defaultContentLanguage: prefs.defaultContentLanguage,
      // 真下载前由 AI 在候选里挑先下哪几条；提供商每次调用时现解析，未指派 / 失败
      // 都退回本地顺序（见 aiSubtitleBackfillReorder）。
      aiReorder: aiSubtitleBackfillReorder(
        resolveProvider: () => resolveVideoSearchAiProvider(prefs),
      ),
    );
    final VideoSourceScrapeCoordinator scrape = VideoSourceScrapeCoordinator(
      database: db,
      config: VideoSourceScrapeGlobalConfig.fromPreferences(
        prefs,
        resolvedTmdbApiKey: resolveTmdbApiKey(configuredTmdbKey),
        uiLocaleTag: _context.appLocale.toLanguageTag(),
      ),
      // 下载导入后的刮削同样走离线标题索引 + Fribb id 接力（默认关是为了单测不联网）。
      enableOfflineTitleIndex: true,
      // 歧义 / 查无交 AI 协助；顾问每次现取指派，未指派时完全不问 AI。判定缓存
      // 按能力键分，这个协调器终身持有也不会沿用换提供商之前的结论。
      aiIdentityAdvisor: PreferencesAiVideoIdentityAdvisor(prefs),
      // 刮削完成 → 给仍缺字幕的视频补字幕。刮削是全仓唯一解析出规范身份
      // （AniDB 主身份 + TMDB/AniList crossref + 原名）的地方，而字幕准确率几乎完全取决于身份准不准
      // ——不接这一刀，播放页只能拿文件名里的中文译名去 AniList 现猜。
      onWorkScraped: _backfillSubtitlesForScrapedWork,
    );
    undo.add(scrape.close);
    final VideoDownloadBackendCache backend = VideoDownloadBackendCache();
    undo.add(backend.close);
    final List<String> preferredSubtitleLanguages = <String>[
      if (preferredLanguage.isNotEmpty) preferredLanguage,
    ];
    final VideoDownloadSubtitleLanguages subtitleLanguages =
        VideoDownloadSubtitleLanguages(
          preferred: preferredSubtitleLanguages,
          defaultContentLanguage: prefs.defaultContentLanguage,
        );
    // 管线 + 订阅由引擎的下载运行时组装（与无头服务端同一个 [DownloadRuntime]）；这里
    // 只交依赖。app 的字幕来源与全局字幕语言是这一代固定的一份（改设置整套重建）。
    final DownloadRuntime downloads = DownloadRuntime.start(
      DownloadRuntimeAssembly(
        database: db,
        prefs: prefs,
        resourceRegistry: resources,
        pipelineWorkerId: 'video-${generateVideoDownloadInstallationId()}',
        subscriptionWorkerId:
            'video-sub-${generateVideoDownloadInstallationId()}',
        pollInterval: const Duration(seconds: 5),
        backendResolver: (VideoDownloadJobRow job) =>
            _resolveVideoDownloadBackend(job.backendKind, prefs, backend),
        scrapeCoordinator: scrape,
        subtitleSource: FixedVideoSubtitleRegistrySource(subtitles),
        subtitleLanguages: () => subtitleLanguages,
        // 按作品的字幕语言：读字幕工作台 / AI 下载写的每系列记忆，键与导入落库的
        // 合集名同源；没记过就走上面的全局默认语言链。
        subtitleLanguageResolver: _resolveVideoDownloadSubtitleLanguage,
        subtitleAligner: _context.alignDownloadedSubtitle,
        // 手动添加任务（下载页「添加任务」）：非视频内容整包交发现导入执行器
        // 按域入库；.torrent 元数据落 app 目录随任务持久化。
        discoveryImporter: (DiscoveryMediaKind kind, List<String> paths) =>
            _context.discoveryHost.discoveryImportExecutor.importPaths(
              kind,
              paths,
            ),
        manualTorrentDirectory: Directory(
          EngineStorageArea.manualTorrents.pathUnder(
            _context.appDirectory.path,
          ),
        ),
        // 目标来源被删的任务重试时改绑到默认下载来源（BUG-2755）。
        defaultTargetSourceId: _defaultVideoDownloadSourceId,
        // 保留集合本身变了才报（引擎运行时从任务表 / 来源表观察派生，与服务端同一个
        // 信号源）：只报 downloadJobs 这一类持有者，不顺带重读旧计划与租约。
        downloadJobRetention: HostProvided<DownloadJobRetentionReport>(
          (Set<String> hashes) => session.runResourceCallback<void>(
            (SessionCallback callback) =>
                _reportDownloadJobRetention(hashes, callback),
          ),
        ),
        pipelineHooks: VideoDownloadPipelineHooks(
          embeddedCheckpoint: HostProvided<DownloadEmbeddedCheckpoint>(
            (VideoDownloadJobRow job) => session.runResourceCallback<void>(
              (SessionCallback callback) =>
                  _checkpointEmbeddedVideoDownload(job, callback),
            ),
          ),
          // 「只下载」有声书（CoreAudio/TMW 合集单卷）下完：同样交执行器分类——
          // 只有音频 → 转录后入库队列（开关关 / 本机无 ASR 时什么也不做，任务
          // 面板的「配对」入口照旧）。
          downloadOnlyCompleted: HostProvided<DownloadOnlyCompletedHandler>(
            _onDownloadOnlyCompleted,
          ),
          updateFeed: HostProvided<UpdateFeedPublisher>(
            _context.appUpdates.feed,
          ),
          // 下载的原盘入库后补盘面图，与扫描导入同一份（BUG-4245）。
          discArtwork: HostProvided<DiscCollectionReadyHook>(
            (int collectionId, String discRootPath) =>
                applyBlurayDiscCollectionArtwork(
                  db,
                  collectionId,
                  discRootPath,
                ),
          ),
          // 发布里随附的 CD / OST 交给音乐库（下载入库不走来源扫描，否则视频来源没开
          // 自动扫描时这些音频永远进不了音乐库）。
          releaseAudio: HostProvided<DownloadReleaseAudioHandOff>(
            _context.releaseAudioHandOffFor(db),
          ),
          // 补搬走的外挂件里，早先被误收成「歌」的整片外挂音轨：重扫所在音乐来源对账掉。
          releaseCompanionsRelocated:
              HostProvided<DownloadReleaseCompanionsRelocated>(
                _context.releaseCompanionsRelocatedFor(db),
              ),
        ),
      ),
    );
    undo.add(() => unawaited(downloads.dispose()));
    final VideoDownloadJobsKeepAliveBinding keepAlive =
        VideoDownloadJobsKeepAliveBinding(db.watchVideoDownloadJobs());
    undo.add(() => unawaited(keepAlive.dispose()));
    // 下载那一刻没搜到字幕的分集，过几小时再找（连载番字幕常晚一两天上传）。
    // 起管线时立刻看一轮：移动端很少连续前台 30 分钟，只靠周期首轮基本触发不到。
    final Timer subtitleRetryTimer = startDownloadSubtitleRetryLoop(
      () => unawaited(_retryDownloadSubtitles(db, backfill)),
    );
    return VideoDownloadPipelineRuntime(
      downloads: downloads,
      keepAlive: keepAlive,
      subtitleBackfill: backfill,
      providers: providers,
      scrape: scrape,
      backend: backend,
      subtitleRetryTimer: subtitleRetryTimer,
      drainTimeout: () => session.drainTimeout,
    );
  }

  Future<void> _replayReleaseAudioHandOff(
    VideoDownloadPipelineService pipeline,
  ) async {
    try {
      await pipeline.replayReleaseAudioHandOff();
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'AppModel.replayReleaseAudioHandOff',
        e,
        stack,
      );
    }
  }

  /// 每系列字幕语言记忆（`jimaku_pref_langs`）按键查；空串 / 没记过 → null。
  ///
  /// 键的两个来源必须同源：刮削后补字幕用合集行的名字，下载管线用
  /// [VideoDownloadSubtitleLanguageQuery.seriesKey]（= 导入阶段将要落库的合集名）。
  String? _seriesSubtitleLanguage(String seriesKey) {
    final String code =
        _prefs.jimakuPreferredLanguages[seriesKey]?.trim() ?? '';
    return code.isEmpty ? null : code;
  }

  /// 下载管线字幕阶段的按作品语言解析器（见 [VideoDownloadPipelineService]）。
  ///
  /// 记忆键有两套写入方：字幕工作台按**合集名**写（= [VideoDownloadSubtitleLanguageQuery.seriesKey]），
  /// 播放页单集字幕对话框按**搜索词**写（`subtitle.part.dart`，下载导入的系列
  /// 通常就是裸标题）。两把钥匙都试，先合集名再裸标题；都没记过才回 null。
  String? _resolveVideoDownloadSubtitleLanguage(
    VideoDownloadSubtitleLanguageQuery query,
  ) =>
      _seriesSubtitleLanguage(query.seriesKey) ??
      _seriesSubtitleLanguage(query.title.trim().toLowerCase());

  /// 刮完一个作品 → 给它仍缺字幕的成员各补一条（BUG-1698）。
  ///
  /// 三道自然闸门，任何一道不满足就整个静默跳过（这是刮削的下游增值，不该有
  /// 存在感）：偏好关了 / 没配任何在线字幕来源 / 该视频已经有字幕。
  ///
  /// 逐条串行而不是并发：一次刮削可能带来整季十几集，并发打同一个字幕站是滥用；
  /// 而且这条路径本来就跑在刮削的后台任务里，没人在等它。
  Future<void> _backfillSubtitlesForScrapedWork(
    VideoScrapedWorkNotice notice,
  ) async {
    if (!_prefs.videoSubtitleBackfillAfterScrape) return;
    final VideoSubtitleBackfillService? service = _videoSubtitleBackfillService;
    // provider 一个都没配时 registry 是空的，搜了也只会得到空结果——别为此
    // 探一堆视频时长。
    if (service == null || service.registry.providers.isEmpty) return;

    await backfillScrapedWorkSubtitles(
      database: _context.database,
      service: service,
      notice: notice,
      seriesLanguage: _seriesSubtitleLanguage,
    );
  }

  /// 外部来源、凭据、字幕语言或网络代理变化后重建 provider runtime。持久任务
  /// 和订阅均留在 Drift；旧 worker 先释放 lease/连接，再由新配置立即对账恢复。
  ///
  /// BUG-1738：门闩看「这一代要不要运行时」（意图，[_videoDownloadPipelineLaunchSlot]）
  /// 而不是 service 是否存在（结果）——后者会把「上次重启失败」冻结成永久死亡。重启失败
  /// 记日志后返回，运行时槽位空着，但意图还在，下一次设置变更就能救活。
  ///
  /// 重建排在这一代的队列里（[SessionLane]）：并发的两次设置变更先后各重建一次，后一次
  /// 一定用上最新配置，不会各建一套。这一代在重建途中开始关闭时，重建停在当时那个 await
  /// 上，不会在正在关的连接上再建一套。
  Future<void> reloadVideoDownloadPipelineRuntime() async {
    // 查字幕（工作台 / 扩展桥）那套按需建的 registry 必须先作废，且**在 wanted
    // 门闩之前**：关掉下载模块的用户永远不满足门闩，但他改 Jimaku key /
    // OpenSubtitles 配置时同样得立刻用上新凭据（这里是所有字幕来源设置项的共同
    // 汇合点）。
    _disposeOnDemandSubtitleRegistry();
    final _VideoDownloadPipelineLaunch? launch =
        _videoDownloadPipelineLaunchSlot.valueOrNull;
    if (launch == null) return;
    final DatabaseSession session = launch.session;
    await launch.lane.run(() async {
      // 旧 worker 的收尾不受这一代关闭打断：必须等它真的放掉 lease / 连接。
      await _videoDownloadPipelineRuntimeSlot.release();
      if (!session.isOpen) return;
      notifyListeners();
      try {
        await _startVideoDownloadPipelineRuntime(launch);
      } on Exception catch (e, stack) {
        // 这一代在重建途中开始关闭：不是失败（见 [ensureDownloadCenterRunning]）。
        if (e is DatabaseSessionClosedException && !session.isOpen) return;
        ErrorLogService.instance.log(
          'AppModel.reloadVideoDownloadPipelineRuntime',
          e,
          stack,
        );
      }
      notifyListeners();
    });
  }

  /// 管线的后端解析（[_resolveVideoDownloadBackend]）的测试入口。
  @visibleForTesting
  Future<VideoDownloadBackendBinding?> resolveVideoDownloadBackendForTesting(
    String jobBackendKind,
    VideoDownloadBackendCache cache,
  ) => _resolveVideoDownloadBackend(jobBackendKind, _prefs, cache);

  /// 管线认领落在 [jobBackendKind] 上的任务时取的后端（[TorrentBackendFactory.claim]）：
  /// 任务落在哪个后端就问哪个，配置定成那个具体后端、与落点同一份能力快照构造。`auto` 的
  /// 新任务落点随内置引擎可用性翻转时，已有任务不跟着翻。是不是同一台后端由管线按身份
  /// 指纹核对；配置已容不下它（换了后端 / 没配好）→ null，管线如实报「原后端没配置」，
  /// 内置引擎此刻不可用则报运行库不可用。
  Future<VideoDownloadBackendBinding?> _resolveVideoDownloadBackend(
    String jobBackendKind,
    PreferencesRepository prefs,
    VideoDownloadBackendCache cache,
  ) async {
    final QbConnectionConfig config = effectiveTorrentConfig(
      prefs.qbConnectionConfig,
    );
    final TorrentBackendFactory backends = _torrentBackends;
    // 配置已容不下的那几种后端的连接先关掉，不留到运行时收尾。
    cache.retainOnly(backends.admittedKinds(config));
    final TorrentBackendPlacement claimed;
    switch (backends.claim(config, jobBackendKind)) {
      case TorrentBackendClaimed(:final TorrentBackendPlacement placement):
        claimed = placement;
      case TorrentBackendClaimEmbeddedUnavailable():
        throw const VideoDownloadPipelineActionRequired(
          videoDownloadEmbeddedBackendUnavailableMessage,
        );
      case TorrentBackendClaimUnconfigured():
        return null;
    }
    final VideoDownloadBackendIdentity identity =
        buildVideoDownloadBackendIdentity(
          config: claimed.config,
          resolvedBackend: claimed.backend,
          embeddedInstallationId: await prefs
              .ensureVideoDownloadEmbeddedInstallationId(),
        );
    final String cacheKey =
        '${encodeQbConnectionConfig(claimed.config)}\u0000'
        '${identity.fingerprint}';
    final TorrentBackend? backend = cache.resolve(
      claimed.backend,
      cacheKey,
      claimed.open,
    );
    if (backend == null) return null;
    final List<VideoDownloadPathMapping> mappings =
        downloadPathMappingsForProfile(identity.profileId);
    return VideoDownloadBackendBinding(
      backend: backend,
      identity: identity,
      pathMappings: mappings,
    );
  }

  /// 视频库「整理文件名」（反馈 ZDYNkAP3Ln）：按刮削资料改文件名，做种的文件在
  /// 引擎侧改名。种子可能在配置容得下的任何一台后端上（`auto` 落点翻转），所以核对
  /// 与改名走已有内容视图（[TorrentBackendFactory.routed]）：全部持有者合并核对、每台
  /// 按它自己配置档的路径映射换坐标、改名分派到种子所在那台；没有一台可能有种子时
  /// 不问（内置引擎一个种子都没有时不为改名去建会话，BUG-1053）。商店合规无下载中心
  /// 时不接后端。
  VideoFilenameOrganizeService get videoFilenameOrganizeService =>
      VideoFilenameOrganizeService(
        database: _context.database,
        backendFactory: StoreRestrictedCapability.downloads.isAvailable
            ? () => _torrentBackends.routed(
                effectiveTorrentConfig(_prefs.qbConnectionConfig),
              )
            : null,
        pathMappings: _downloadPathMappingsForBackend,
      );

  /// 某台后端（具体后端名，配置定成它）配置档的显式下载路径映射：种子的坐标只能用
  /// 它所在那台的映射解释，不按当前落点取。
  Future<List<VideoDownloadPathMapping>> _downloadPathMappingsForBackend(
    String backend,
  ) async {
    final QbConnectionConfig config = effectiveTorrentConfig(
      _prefs.qbConnectionConfig,
    ).copyWith(backend: backend);
    return downloadPathMappingsForProfile(
      buildVideoDownloadBackendIdentity(
        config: config,
        resolvedBackend: backend,
        embeddedInstallationId: await _prefs
            .ensureVideoDownloadEmbeddedInstallationId(),
      ).profileId,
    );
  }

  /// 内置引擎里可能有种子（[EmbeddedTorrentBackendSource.holdsTorrents]）：会话开着、
  /// fast-resume 目录里有种子，或下载服务还没备好 resume 目录（说不清）。
  bool _embeddedTorrentMayHoldTorrents() {
    final String? resumeDir = _embeddedTorrentResumeDir;
    return _embeddedTorrentHost != null ||
        resumeDir == null ||
        embeddedTorrentResumeDirMayHoldTorrents(resumeDir);
  }

  /// 后端配置档 [profileId]（任务行 `backendProfileId`）的显式下载路径映射。
  /// 任务的后端坐标只能用它**自己那台后端**的映射解释，不能用当前设置的。
  List<VideoDownloadPathMapping> downloadPathMappingsForProfile(
    String? profileId,
  ) => videoDownloadPathMappingsForProfile(
    _prefs.videoDownloadBackendPathMappings,
    profileId,
  );

  /// 按 [db] 这一代读三类持有者各自的全量。只读、不写任何字段：写登记的是两类
  /// 调用方各自的那一层——启动流程的 [_refreshTorrentRetention]、资源回调的
  /// [_refreshTorrentRetentionInCallback]。[db] 由调用方按自己握的那一代给，这里不读
  /// 「当前的库」。
  Future<Map<TorrentRetentionHolder, Set<String>>> _loadTorrentRetentionReports(
    FushiDatabase db,
  ) async {
    final PeerTorrentLeaseStore? leases = _peerTorrentLeases;
    return <TorrentRetentionHolder, Set<String>>{
      // 宿主步骤 `n1/legacy_plans_final` 还没提交时（导入失败，下次启动重做），`plans/`
      // 里的旧计划仍是它们种子的所有者；提交后内容坏、进了隔离区的计划没有任务行认领，
      // 同样保留（见 [pendingLegacyPlanTorrentIds]）。
      TorrentRetentionHolder.legacyPlans: await pendingLegacyPlanTorrentIds(
        await AppPaths.areaDirectory(AppStorageArea.animeDownloads),
      ),
      TorrentRetentionHolder.downloadJobs: await loadEmbeddedTorrentResumeIds(
        db,
      ),
      if (leases != null)
        TorrentRetentionHolder.peerLeases: await leases.hashes(),
    };
  }

  /// 把一组持有者报告记进登记表，并把派生出的保留集合推给宿主。
  Future<TorrentRetention> _recordTorrentRetention(
    Map<TorrentRetentionHolder, Set<String>> reports,
  ) async {
    reports.forEach(_torrentRetention.report);
    final TorrentRetention retention = _torrentRetention.current;
    await _publishTorrentRetention(retention);
    return retention;
  }

  /// 保留集合推给在跑的宿主（[EmbeddedTorrentHostClient.publishRetention]，与服务端
  /// 同一处）。没有宿主：没有要推的对象，下一次打开按当时的登记恢复。
  Future<void> _publishTorrentRetention(TorrentRetention retention) async =>
      _embeddedTorrentHost?.publishRetention(retention);

  /// 启动 / 恢复流程里刷新登记并返回保留集合。
  ///
  /// [session] 这一代在读的途中开始关闭就抛 [DatabaseSessionClosedException]、不写登记
  /// ——上一代读到一半的报告不会晚到一步盖掉下一代刚报的那份（盖掉 = 下一次剪枝按旧
  /// 集合删 resume）。
  Future<TorrentRetention> _refreshTorrentRetention(
    DatabaseSession session,
  ) async {
    final Future<Map<TorrentRetentionHolder, Set<String>>> load =
        _loadTorrentRetentionReports(session.database);
    return _recordTorrentRetention(await session.whileOpen(load));
  }

  /// 这一代的资源在存活期内发出的回调里刷新登记：读 [callback] 那一代的库、跑到底，
  /// 这一代关闭途中也照常提交——紧接着的数据根迁移 / 退出落盘按这份集合剪枝，少刷
  /// 一次就会把刚投递的任务的 resume 剪掉。那一代的关闭等它落地之后才算关完，下一代
  /// 在那之后才打开，所以不会盖掉下一代的登记；万一那一代已经关完（排空超过了退出
  /// 上限），只返回、不写登记。
  Future<TorrentRetention> _refreshTorrentRetentionInCallback(
    SessionCallback callback,
  ) async {
    final Map<TorrentRetentionHolder, Set<String>> reports =
        await _loadTorrentRetentionReports(callback.database);
    if (callback.sessionClosed) return _torrentRetention.current;
    return _recordTorrentRetention(reports);
  }

  /// 租约一变就同步重报 [TorrentRetentionHolder.peerLeases]（报的是租约全量：新增
  /// 与撤销同一条路径），并推给宿主——其间的周期 resume 快照不会剪掉刚交来的远程
  /// 任务。租约表是进程级的、不读库，不归任何一代。
  void _onPeerTorrentLeasesChanged(Set<String> hashes) {
    _torrentRetention.report(TorrentRetentionHolder.peerLeases, hashes);
    unawaited(_publishTorrentRetention(_torrentRetention.current));
  }

  /// 借给已配对设备的 BT 引擎（互联 host 的 `/api/torrent-engine`）。
  late final AppPeerTorrentEngine appPeerTorrentEngine = AppPeerTorrentEngine(
    leases: () => _peerTorrentLeases,
    roots: _peerTorrentRoots,
    backend: _peerLendableTorrentBackend,
    traits: _peerLendableTorrentTraits,
  );

  /// 可借出的本机下载配置：本机自己借别人的引擎（`fushi_host`）时不转借，不做
  /// 多跳链（对端绕一圈回到这里，租约、路径白名单都对不上）。
  QbConnectionConfig? _peerLendableTorrentConfig() {
    final QbConnectionConfig config = effectiveTorrentConfig(
      _prefs.qbConnectionConfig,
    );
    final String resolved = config.resolveBackend(
      embeddedSupported: _supportsEmbeddedTorrent(),
    );
    return resolved == QbConnectionConfig.backendFushiHost ? null : config;
  }

  TorrentBackend? _peerLendableTorrentBackend() {
    final QbConnectionConfig? config = _peerLendableTorrentConfig();
    return config == null ? null : _torrentBackends.exact(config);
  }

  /// 可借出后端的只读能力（`/api/pairing` 每次探测都问）：**不建 session**。
  /// 内置引擎的运行期能力位来自 DLL 符号探测，本就不需要 session。
  ({String backend, TorrentBackendCapabilities? capabilities})?
  _peerLendableTorrentTraits() {
    final QbConnectionConfig? config = _peerLendableTorrentConfig();
    return config == null ? null : _torrentBackends.exactTraits(config);
  }

  /// 远程任务允许落盘的根：本机下载根（当前 + 历史）与本地受管视频来源根——对端
  /// 把这些目录挂过去、配一条路径映射，下载就直接进本机的库。
  Future<List<String>> _peerTorrentRoots() async {
    final TorrentSaveRoots? saveRoots = _embeddedTorrentSaveRoots;
    return <String>[
      if (saveRoots != null) ...<String>[saveRoots.active, ...saveRoots.legacy],
      for (final MediaSourceRow source
          in await getManagedVideoDownloadSources())
        source.rootPath,
    ];
  }

  /// The pipeline persists `stage=download` only after this checkpoint. This
  /// closes the one-minute periodic-save gap where an unclean app exit could
  /// leave Drift tracking a torrent that the embedded engine cannot restore.
  ///
  /// [callback] 指向发起这次投递的流水线所属的那一代。这是那一代的资源发出的回调，不是
  /// 启动流程：那一代关闭途中（流水线正在排空）也必须完整跑完——保留集合刷新、resume
  /// 落盘，然后流水线才把 `stage=download` 写进库。
  Future<void> _checkpointEmbeddedVideoDownload(
    VideoDownloadJobRow job,
    SessionCallback callback,
  ) async {
    if (job.backendKind != QbConnectionConfig.backendEmbedded) return;
    final EmbeddedResumeSnapshotSaver? save = embeddedResumeSnapshotSaver;
    if (save == null) return;
    try {
      await _refreshTorrentRetentionInCallback(callback);
      await save(force: true);
    } catch (e) {
      debugPrint('[torrent] post-enqueue resume checkpoint failed: $e');
    }
  }

  /// TODO-1961-a：启动时按需恢复上次的内置引擎会话。
  /// 没有可恢复的种子就**不建 session**（见 BUG-1053）。
  ///
  /// 保留集合读自 [session] 这一代的库；这一代在途中开始关闭就停下（见
  /// [DatabaseSession.whileOpen]），不拿上一代的集合去恢复 / 剪枝。
  Future<void> _restoreEmbeddedTorrentSession(DatabaseSession session) async {
    final String? resumeDir = _embeddedTorrentResumeDir;
    if (resumeDir == null || !_supportsEmbeddedTorrent()) return;
    final TorrentRetention retention = await session.whileOpen(
      _refreshTorrentRetention(session),
    );
    final Set<String> planIds = retention.keep ?? const <String>{};
    if (planIds.isEmpty) return;
    bool hasRestorable = false;
    try {
      final Directory dir = Directory(resumeDir);
      if (!await session.whileOpen(dir.exists())) return;
      final List<FileSystemEntity> entries = await session.whileOpen(
        dir.list().toList(),
      );
      for (final FileSystemEntity entity in entries) {
        if (entity is! File || !entity.path.endsWith('.resume')) continue;
        final String id = path
            .basenameWithoutExtension(entity.path)
            .toLowerCase();
        if (planIds.contains(id)) {
          hasRestorable = true;
          break;
        }
      }
    } on FileSystemException {
      return;
    }
    if (!hasRestorable) return;
    // 宿主按当前保留集合打开（完整即恢复）；别处先建出来、当时登记还不完整而
    // 跳过了恢复的宿主，在上面那次登记推送里已经补做过。
    await session.whileOpen(_ensureEmbeddedTorrentHost());
  }

  /// 下载运行时报来 downloadJobs 这一类持有者的新全量（保留集合本身变了才报）：记进登记
  /// 并推给宿主。[callback] 那一代已关完时不写——上一代的报告不能盖掉下一代刚报的那份。
  Future<void> _reportDownloadJobRetention(
    Set<String> hashes,
    SessionCallback callback,
  ) async {
    if (callback.sessionClosed) return;
    await _recordTorrentRetention(<TorrentRetentionHolder, Set<String>>{
      TorrentRetentionHolder.downloadJobs: hashes,
    });
  }

  /// 本次安装的内置引擎运行库能否加载（本平台支持 + DLL 能加载）。**只看运行库**，
  /// 与下载服务起没起无关——下载后端引导的「缺少运行库」只能据此判断。
  ///
  /// 反馈 cliIUL82nf：以前只有 [isEmbeddedTorrentReady] 一个判据，它把「DLL 能否
  /// 加载」与「下载服务已备好落盘路径」用 `&&` 合在一起，服务没起时短路、根本不
  /// 探测 DLL，引导就把「服务未启动」误报成「本次安装缺少内置引擎运行库」。
  ///
  /// BUG-1053：这是**能力探测**，不代表已经开了 session。探测只加载 DLL、不碰网络，
  /// 真会话由 [_ensureEmbeddedTorrentHost] 在要下载时才建。
  bool get isEmbeddedTorrentRuntimeAvailable =>
      _embeddedTorrentHost != null ||
      (supportsEmbeddedTorrent && probeEmbeddedTorrentCapabilities() != null);

  /// DLL 探测本体（只加载引擎、不建 session、结果由宿主缓存）：可加载时带回能力位，
  /// 不可加载 → null。「运行库在不在」与「能力快照」都只从这一处来，单独成方法只为让
  /// 测试在没有原生库的环境里替换掉它（两者不会一真一假）。
  @protected
  EmbeddedTorrentHostCapabilities? probeEmbeddedTorrentCapabilities() =>
      EmbeddedTorrentHost.probeCapabilities();

  /// 下载服务是否已为内置引擎备好落盘路径（下载根 + resume 目录），且本进程没有
  /// 为数据根迁移把引擎释放掉。与 [_embeddedTorrentHostCapabilities] 同一判据：
  /// 这一位为假时懒建入口必然交不出内置后端。
  bool get isEmbeddedTorrentHostPrepared =>
      !_embeddedTorrentReleasedForDataRootMove &&
      _embeddedTorrentSaveRoots != null &&
      _embeddedTorrentResumeDir != null;

  /// 内置引擎此刻能不能接任务：运行库可用 **且** 下载服务已备好路径（或 session
  /// 已经开着）。新任务的后端选择、上传同意弹窗、后端身份都看这一位；要回答
  /// 「运行库在不在」用 [isEmbeddedTorrentRuntimeAvailable]。
  bool get isEmbeddedTorrentReady =>
      _torrentBackends.availability.embeddedReady;

  /// 下载对话框、任务面板、种子详情、下载设置用的后端（[TorrentBackendFactory.routed]）：
  /// 投递新任务 / 探测 / 顶层的投递类能力位问落点那一台（与
  /// [TorrentBackendFactory.forEnqueue] 同一条规则），列表合并配置容得下的全部后端、对单个种子的操作分派到它所在的那台
  /// （`auto` 落点翻转后旧任务仍在原来那台，面板照样看得到、动得了）。针对某一颗种子
  /// 的能力判定与会话读数走 [RoutedTorrentBackend.capabilitiesOf] /
  /// [RoutedTorrentBackend.backendFor]，所以静态类型就是 [RoutedTorrentBackend]。调用方
  /// 用完须 `close()`（内置引擎的视图 close 不连累常驻 session）。
  RoutedTorrentBackend createTorrentBackend(QbConnectionConfig config) =>
      _torrentBackends.routed(config);

  /// 本平台是否具备内置 libtorrent 引擎。UI（后端选择器 / 配置引导）与运行时
  /// 后端解析共用同一判据，别再各处手抄一份 `Platform.isXxx` 串。
  bool get supportsEmbeddedTorrent => _supportsEmbeddedTorrent();

  /// 内置 libtorrent 支持的平台：桌面 + Android（`libfushi_torrent_ffi.so`
  /// 经 jniLibs 随包）。iOS 不支持：从不构建也从不打包内置引擎产物。
  bool _supportsEmbeddedTorrent() =>
      hostPlatform.isDesktop || hostPlatform.isAndroid;

  /// 把「P2P 该不该走代理、走哪个、哪一档」下发给内置引擎（宿主不存在则
  /// no-op；宿主建好时 [_onEmbeddedTorrentHostOpened] 会再调一次）。
  void applyEmbeddedTorrentProxy() {
    final EmbeddedTorrentHostClient? host = _embeddedTorrentHost;
    if (host == null) return;
    final String mode = _prefs.p2pProxyMode;
    host.post(
      'applyProxy',
      host.applyProxy(
        resolveP2pProxyHostPort(enabled: mode != 'direct'),
        mixed: mode == 'mixed',
      ),
    );
  }

  Future<void> _onDownloadOnlyCompleted(
    DiscoveryMediaKind kind,
    List<String> paths,
  ) async {
    if (kind != DiscoveryMediaKind.audiobook) return;
    try {
      await _context.discoveryHost.discoveryImportExecutor.importPaths(
        kind,
        paths,
      );
    } on DiscoveryImportBlockedException catch (blocked) {
      // 预期结果而非故障：不自动转录（开关关 / 无 ASR）且素材库也配不到字幕。
      // 任务已正常完成，面板对这类任务给「配对」入口，与改前一致。
      debugPrint(
        '[audiobook-auto] download-only job left for pairing: '
        '${blocked.blocker.name}',
      );
    }
  }

  /// 库会话换代（不是第一代）时调用：内置引擎 resume 的保留登记里，任务行 / 旧计划两类是
  /// 上一代数据报的，作废它们；新一代重新报过之前登记不完整，宿主拒绝按旧集合剪枝 / 恢复。
  void startDataGeneration() {
    _torrentRetention.startDataGeneration();
    unawaited(_publishTorrentRetention(_torrentRetention.current));
  }

  /// 上次改下载根「搬已下载内容」中途崩溃：按库里的下载根是否已提交续完或撤回
  /// （[DownloadRootMigrator.recoverInterruptedMove]）。启动时在任何读写下载目录的服务
  /// 起来之前调用。
  Future<DownloadRootMoveRecovery?> recoverInterruptedDownloadRootMove() =>
      _downloadRootMigrator().recoverInterruptedMove();

  /// 随 AppModel 释放：停网络监视、撤退出 flush、把宿主的关闭投递出去、收掉查字幕按需建的
  /// registry。
  ///
  /// TODO-1961-a：退出前强制存一次 resume（下次启动据此续传/继续做种）。宿主按它持有的最近
  /// 一次登记剪枝 —— dispose 是同步的，不能在这里重读登记；最多落后一个 tick（20s），代价只是
  /// 某个刚删掉的任务多留一轮 resume 文件，下次启动的剪枝会立刻清掉它。
  /// [dispose] 过了：在飞的启动收尾时不再通知（[ensureDownloadCenterRunning]）。
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    // 查字幕按需建的那套 registry 不属于下载管线（管线关着时它才存在），得单独收。
    _disposeOnDemandSubtitleRegistry();
    _stopTorrentNetworkMonitor();
    _unregisterEmbeddedTorrentExitFlush();
    // dispose 是同步的：关宿主（存 resume + 关 session + 退工作 isolate）只能
    // 投递出去。生产桌面退出不经这里（见 [_flushEmbeddedTorrentForExit]）。
    unawaited(
      _embeddedTorrentHostSlot.take().then(
        (EmbeddedTorrentHostClient? host) => host?.dispose(),
      ),
    );
    torrentNetworkIssue.dispose();
    super.dispose();
  }
}

/// 本机当前落点后端与按它建的身份（[DownloadCenterHost._videoDownloadPlacement]）。
typedef _VideoDownloadPlacement = ({
  TorrentBackendPlacement placement,
  VideoDownloadBackendIdentity identity,
});

/// 内置引擎会话的 resume 落盘口（[EmbeddedTorrentHostClient.saveResumeSnapshot] 的形状）。
typedef EmbeddedResumeSnapshotSaver = Future<int?> Function({bool force});

/// 「某一代要下载流水线运行时」的登记项：那一代、它开始时的偏好仓库、它的启动 / 重建队列。
final class _VideoDownloadPipelineLaunch {
  _VideoDownloadPipelineLaunch(this.session, this.prefs)
    : lane = SessionLane(session);

  final DatabaseSession session;
  final PreferencesRepository prefs;
  final SessionLane lane;
}
