/// 服务端的代下载：用引擎的 `VideoDownloadPipelineService` + 内置 libtorrent 引擎
/// 或外接 qBittorrent。
///
/// 与 app 的 `AppModel.startDownloadCenter` 同一条管线、同一张
/// `video_download_jobs` 表；区别只在装配：后端按 `torrent.engine` 三态解析
/// （auto：找得到 libfushi_torrent_ffi 就内置，否则配了 qBittorrent 就外接）、
/// 目标视频源固定为 `<documents>/anime_downloads/content`（首次启动自动建 media_sources 行）。
///
/// 非视频域（小说 / 漫画 / 有声书）下载完整包交给引擎的发现导入执行器按域入库
/// （见 `discovery_import_host.dart`）；游戏与小说包里的 PDF 服务端接不了，能力位
/// `kinds` 如实不宣告 `game`，投了按 400 拒。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/media/video/subtitle/subtitle_user_choices.dart';
import 'package:fushi_engine/media/video/library/video_download_job_records.dart';
import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_engine/media/torrent/bt_site_providers.dart';
import 'package:fushi_engine/media/torrent/torznab_client.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host_client.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host_slot.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_worker.dart'
    show
        EmbeddedTorrentHostFactory,
        EmbeddedTorrentHostOpenArgs,
        openEmbeddedTorrentHost;
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_backend_selection.dart';
import 'package:fushi_engine/media/torrent/tracker_subscription.dart';
import 'package:fushi_engine/media/torrent/torrent_retention.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/foundation/host_slot.dart';
import 'package:fushi_engine/media/video/disc/disc_library_import.dart'
    show DiscCollectionReadyHook;
import 'package:fushi_engine/media/video/download/download_runtime.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subtitle_language.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart';
import 'package:fushi_engine/media/video/download/video_resource_prefs.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_registry.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_registry_source.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi_engine/sync/downloads/host_download_host.dart';
import 'package:fushi_engine/sync/torrent_engine/host_torrent_engine.dart';
import 'package:fushi_engine/updates/update_feed_port.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart';
import 'package:fushi_engine/sync/subscriptions/pipeline_subscription_host.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/config/server_torrent_session_config.dart';
import 'package:fushi_server/src/discovery_import_host.dart';
import 'package:fushi_torrent/fushi_torrent.dart' show kFushiTorrentSpec;
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:fushi_server/src/server_subtitle_providers.dart';
import 'package:fushi_server/src/video_scrape_host.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/foundation/storage_area.dart';

class ServerDownloadHost with PipelineHostDownloadJobs {
  ServerDownloadHost({
    required this.config,
    required this.paths,
    required this.db,
    required this.prefs,
    required this.identity,
    required this.scrape,
    this.backendOverride,
    this.pollInterval = const Duration(seconds: 5),
    this.maintenanceInterval = EmbeddedTorrentHost.maintenanceInterval,
    String Function()? subtitleLanguage,
    VideoSubtitleRegistry Function()? subtitleRegistryFactory,
    List<String> Function()? peerTorrentRoots,
    ServerTorrentSessionConfig Function()? torrentSession,
    EmbeddedTorrentHostCapabilities? Function()? embeddedEngineProbe,
    EmbeddedTorrentHostFactory embeddedHostFactory = openEmbeddedTorrentHost,
  }) : _embeddedEngineProbe = embeddedEngineProbe,
       _embeddedHostFactory = embeddedHostFactory,
       _torrentSession = torrentSession ?? (() => config.torrentSession),
       _subtitleLanguage = subtitleLanguage ?? (() => config.subtitleLanguage),
       _peerTorrentRoots = peerTorrentRoots ?? (() => config.torrentPeerRoots),
       _subtitleSource = PerUseVideoSubtitleRegistrySource(
         subtitleRegistryFactory ?? (() => buildServerSubtitleRegistry(prefs)),
       );

  final ServerConfig config;

  /// `torrent.peer_roots`（运行期现读：WebUI / `ctl settings set` 改完即生效）。
  final List<String> Function() _peerTorrentRoots;

  /// `torrent:` 段的内置引擎会话设置（运行期现读：WebUI 改完经
  /// [applyTorrentSessionSettings] 重新铺到常驻会话，不用重启）。
  final ServerTorrentSessionConfig Function() _torrentSession;

  /// 内置引擎能力探测（测试接缝；默认加载原生库读能力位，不建 session；null =
  /// 不可用）。
  final EmbeddedTorrentHostCapabilities? Function()? _embeddedEngineProbe;

  /// 工作 isolate 里建宿主的工厂（测试接缝：顶层函数，伪造 C ABI 而不加载原生库）。
  final EmbeddedTorrentHostFactory _embeddedHostFactory;
  final ServerPaths paths;
  final FushiDatabase db;
  final ServerPrefs prefs;
  final ServerIdentity identity;

  /// 进程共享的刮削（协调器由 [HeadlessHost] 持有并关闭，这里只借用）。
  final ServerVideoScrape scrape;

  /// 测试缝：直接用这个 torrent 后端（跳过 libtorrent / qBittorrent 探测，按内置
  /// 引擎身份建任务）。生产传 null。
  final TorrentBackend? backendOverride;

  /// 管线轮询间隔（测试缩短；生产 5 秒，与 app 同）。
  final Duration pollInterval;

  /// 内置引擎宿主自己的维护时钟周期（反吸血 + 上传 / 做种策略扫描 + resume 落盘，
  /// 见 [EmbeddedTorrentHost.runMaintenance]；生产 20 秒，测试缩短）。
  final Duration maintenanceInterval;

  /// 保留登记推给宿主的串行队列（任务表与租约的变更可能挨着来）。
  Future<void> _retentionPublishes = Future<void>.value();

  /// 配置里的字幕语言（`subtitle_language`，每轮字幕阶段现读：WebUI 改完下一个任务生效）。
  final String Function() _subtitleLanguage;

  /// 字幕阶段的来源入口：每进一次字幕阶段按当前偏好 / 环境现建一份 registry（生产 =
  /// [buildServerSubtitleRegistry]：只装偏好开着且有 key 的来源），阶段结束即关。
  /// 运行期经互联 / WebUI / ctl 改了 key 或开关，下一轮字幕阶段就用新的，不用重建
  /// 管线；在飞的那一轮用到结束，不会被拔掉 client。测试缝：注入不联网的假来源。
  final VideoSubtitleRegistrySource _subtitleSource;

  /// 在跑的下载运行时（管线 + 订阅，引擎 [DownloadRuntime] 组装）；后端没起来时 null。
  DownloadRuntime? _runtime;
  VideoDownloadPipelineService? get _pipeline => _runtime?.pipeline;
  VideoDownloadSubscriptionService? get _subscriptionService =>
      _runtime?.subscriptions;
  VideoResourceRegistry? _registry;
  PipelineSubscriptionHost? _subscriptions;

  /// 内容订阅面（`/api/subscriptions`）。下载后端没起来时也挂着——能力位如实报
  /// supported=false，路由不 404（客户端好区分「host 不懂」与「host 没配后端」）。
  ///
  /// 返回的是**稳定的转发对象**：互联 server 启动时就把它捕获住了，而资源索引器改完
  /// （[reloadResourceIndexers]）背后的 [PipelineSubscriptionHost] 会换新——每次调用
  /// 现取当前那一份，能力位 `providers` 与 provider 在场校验才跟着新配置走。
  late final HostSubscriptionHost subscriptions = _ForwardingSubscriptionHost(
    () => _subscriptions ??= _buildSubscriptionHost(),
  );

  /// 当前 registry 下可用的 provider id（能力位同源；WebUI 保存索引器后回显用）。
  List<String> get availableResourceProviderIds =>
      (_subscriptions ??= _buildSubscriptionHost()).availableProviderIds;
  TorrentBackend? _backend;

  /// 内置宿主（BUG-3577：跑在专用工作 isolate，本 isolate 只持客户端——服务端的
  /// HTTP 事件循环同样不能被 libtorrent 的同步往返卡住）。槽位负责懒建去重（并发
  /// 解析后端时只起一个工作 isolate，不抢同一个监听端口），并在工作 isolate 意外
  /// 退出后摘下失效客户端，下一个任务解析后端时重建。
  final EmbeddedTorrentHostSlot _embedded = EmbeddedTorrentHostSlot();
  int? _sourceId;

  /// 启动时解析定的后端：`embedded` / `qbittorrent` / null（都不可用）。
  String? _resolvedBackend;

  bool get configured => _resolvedBackend != null;
  bool get _qbConfigured => config.qbittorrentConfigured;

  /// 内置引擎库：配置显式路径（只试这一个）；null = 加载器的默认候选（`FUSHI_TORRENT_LIB`、
  /// 可执行文件旁、bundle 的 `lib/`、裸名，见 `NativeLibraryLoader`）。
  String? get _torrentLibraryPath {
    final String? configured = config.torrentLibraryPath;
    if (configured != null && configured.trim().isNotEmpty) {
      return configured.trim();
    }
    return null;
  }

  Directory get downloadRoot => paths.downloads;

  /// 已配对设备借本机引擎下载时登记的种子（`/api/torrent-engine`）。内置引擎的
  /// resume 保留集合 = 本机任务行 ∪ 这些租约，否则重启剪枝会删掉远程任务。
  late final PeerTorrentLeaseStore peerTorrentLeases = PeerTorrentLeaseStore(
    File(p.join(paths.torrentResume.parent.path, kPeerTorrentLeaseFileName)),
    // 租约一变就把租约这一类持有者的全量记进登记并推给宿主：宿主自己的维护时钟按登记
    // 剪枝，不能等下一轮。租约表交来的就是全量，不回头重读。
    onChanged: (Set<String> hashes) =>
        _reportTorrentRetention(TorrentRetentionHolder.peerLeases, hashes),
  );

  /// 远程任务允许落盘的根：本机下载根 + `torrent.peer_roots`（典型：挂载进来的
  /// 对端媒体库共享目录）。
  HostTorrentPathPolicy peerTorrentPathPolicy() => HostTorrentPathPolicy(
    <String>[downloadRoot.absolute.path, ..._peerTorrentRoots()],
  );

  /// 启动时解析定的后端（`embedded` / `qbittorrent`；null = 都不可用）。
  String? get resolvedBackend => _resolvedBackend;

  /// 用本机当前的下载后端执行 [action]（远程引擎路由用）；没有可用后端 → null。
  /// 内置引擎每次派一个短命视图、用完即关（不连累常驻 session）；外接 qb 复用
  /// 管线那一份客户端，不关。
  Future<R?> withPeerBackend<R>(
    Future<R> Function(TorrentBackend backend) action,
  ) async {
    final TorrentBackend? override = backendOverride;
    if (override != null) return action(override);
    switch (_resolvedBackend) {
      case ServerConfig.torrentEngineEmbedded:
        final TorrentBackend? view = await _embeddedBackend();
        if (view == null) return null;
        try {
          return await action(view);
        } finally {
          view.close();
        }
      case ServerConfig.torrentEngineQbittorrent:
        return action(_qbBackend());
    }
    return null;
  }

  /// 远程引擎能力位的只读快照（`/api/pairing` 的 `torrentEngine` 用）：**不拉起**
  /// 内置引擎——任何已配对设备探一次能力就在本机起 libtorrent 是不该有的副作用。
  /// 引擎还没起时能力报 null（未知；对端乐观处理，真不支持时命令如实回失败）。
  /// 没有可用后端 → null。
  ({TorrentBackendCapabilities? capabilities})? peerBackendTraits() {
    final TorrentBackend? override = backendOverride;
    if (override != null) return _traitsOf(override);
    switch (_resolvedBackend) {
      case ServerConfig.torrentEngineEmbedded:
        final EmbeddedTorrentHostClient? host = _embedded.current;
        if (host == null) {
          return (capabilities: null);
        }
        final TorrentBackend view = host.backendView();
        try {
          return _traitsOf(view);
        } finally {
          view.close();
        }
      case ServerConfig.torrentEngineQbittorrent:
        return _traitsOf(_qbBackend());
    }
    return null;
  }

  /// 内置引擎 session 是否已起 / 在起（诊断与测试用：能力探测不得改变它）。
  bool get embeddedEngineActive =>
      _embedded.current != null || _embedded.isOpening;

  static ({TorrentBackendCapabilities? capabilities}) _traitsOf(
    TorrentBackend b,
  ) => (capabilities: b.capabilities);

  /// 下载后端的唯一构造工厂（选择规则与构造与 app 同一份，见引擎
  /// `torrent_backend_selection.dart`）：外接 qB 与内置引擎都挂 tracker 订阅；服务端
  /// 不借别人的引擎（[UnsupportedRemoteTorrentBackendSource]）。
  late final TorrentBackendFactory _backends = TorrentBackendFactory(
    embedded: _ServerEmbeddedTorrentSource(this),
    remote: const UnsupportedRemoteTorrentBackendSource(),
    trackers: TrackerSubscriptionService(
      httpClientFactory: () async => createAppHttpIoClient(),
    ),
  );

  /// 内置引擎此刻的能力（会话开着读它的，没开按探测）；null = 不可用。
  EmbeddedTorrentHostCapabilities? get _embeddedCapabilities =>
      _embedded.current?.capabilities ??
      (_embeddedEngineProbe != null
          ? _embeddedEngineProbe()
          : EmbeddedTorrentHost.probeCapabilities(
              libraryPath: _torrentLibraryPath,
            ));

  /// 外接 qB 的常驻客户端（管线与远程引擎路由共用一份）。
  TorrentBackend _qbBackend() => _backend ??= _backends.forEnqueue(
    _torrentConfig(QbConnectionConfig.backendQbittorrent),
  );

  /// 内置引擎的后端：先把会话建起来（建不出来 → null，调用方按自己的口径报），再经
  /// 统一工厂取共享会话上的短命视图。
  Future<TorrentBackend?> _embeddedBackend() async {
    final EmbeddedTorrentHostClient? host = await _ensureEmbedded();
    if (host == null) return null;
    return _backends.forEnqueue(
      _torrentConfig(QbConnectionConfig.backendEmbedded),
    );
  }

  /// 内置引擎 resume 的持有登记：本机任务行 + 远程租约（服务端没有旧 JSON 计划）。
  /// 保留集合由登记派生，宿主的剪枝 / 保存 / 关闭只读推过去的那份。
  final TorrentRetentionLedger _torrentRetention = TorrentRetentionLedger(
    const <TorrentRetentionHolder>{
      TorrentRetentionHolder.downloadJobs,
      TorrentRetentionHolder.peerLeases,
    },
  );

  /// 两类持有者各报全量，返回派生出的保留集合。
  Future<TorrentRetention> _refreshTorrentRetention() async {
    _torrentRetention.report(
      TorrentRetentionHolder.downloadJobs,
      await loadEmbeddedTorrentResumeIds(db),
    );
    return _torrentRetention.report(
      TorrentRetentionHolder.peerLeases,
      await peerTorrentLeases.hashes(),
    );
  }

  // ── 「AI 下视频」助手会话（assistant_host.dart）的装配面：与 app 的
  // `createAppVideoAcquisitionService` 接同一组端口。后端没起来时前三项为 null。

  VideoDownloadPipelineService? get pipeline => _pipeline;
  VideoResourceRegistry? get registry => _registry;

  /// 下载落盘根 `<documents>/anime_downloads/content` 的托管来源行；[start] 没起管线时 null。
  Future<MediaSourceRow?> downloadSource() async {
    final int? id = _sourceId;
    return id == null ? null : db.getMediaSourceById(id);
  }

  /// 提交那一刻的下载后端目标（与 `/api/downloads` 入队同一份身份）。
  VideoDownloadBackendTarget backendTarget() => VideoDownloadBackendTarget(
    identity: _identity(),
    category: _qbConfig.category,
  );

  /// 建订阅后立即检查一次；订阅服务没起时什么也不做。
  Future<void> checkSubscriptionsNow() async =>
      _subscriptionService?.checkNow();

  QbConnectionConfig get _qbConfig => _torrentConfig(
    _resolvedBackend == ServerConfig.torrentEngineEmbedded
        ? QbConnectionConfig.backendEmbedded
        : QbConnectionConfig.backendQbittorrent,
  );

  /// `torrent:` 段 + qBittorrent 段折成引擎的下载配置；[backend] 是
  /// `QbConnectionConfig` 的后端词（`torrent.engine` 的三态与它同词）。
  QbConnectionConfig _torrentConfig(String backend) =>
      _torrentSession().applyTo(
        QbConnectionConfig(
          backend: backend,
          baseUrl: config.qbittorrentUrl ?? '',
          username: config.qbittorrentUsername ?? '',
          password: config.qbittorrentPassword ?? '',
        ),
      );

  /// 当前下发给下载后端的完整配置（含 `torrent:` 段会话设置；诊断与测试读映射用）。
  QbConnectionConfig get torrentBackendConfig => _qbConfig;

  /// `torrent:` 段的会话设置改了（WebUI / admin API 保存）：引擎已起就立即按
  /// 新配置整套重铺（限速 / 活跃名额 / 上传策略…），没起则下次起引擎时自然用
  /// 新值。返回是否真的铺到了一个在跑的会话。
  bool applyTorrentSessionSettings() {
    final EmbeddedTorrentHostClient? host = _embedded.current;
    if (host == null) return false;
    host.postConfig(_qbConfig);
    return true;
  }

  /// 一类持有者报了自己的全量（下载运行时的保留集合观察 / 租约表），记进登记并推给在跑
  /// 的宿主。
  Future<void> _reportTorrentRetention(
    TorrentRetentionHolder holder,
    Set<String> hashes,
  ) {
    _torrentRetention.report(holder, hashes);
    return _publishTorrentRetention(() async => _torrentRetention.current);
  }

  /// 把 [retention] 给出的保留集合按序推给在跑的宿主（没有会话时什么也不做，不为此拉起
  /// 引擎；下次打开按当时的登记恢复）。维护扫描与 resume 周期落盘是宿主自己的时钟
  /// （[EmbeddedTorrentHost.runMaintenance]），这里只负责登记跟上变更。默认两类持有者都
  /// 按库重读（投递后的 checkpoint 要在强制落盘前确认登记已含新任务）。
  Future<void> _publishTorrentRetention([
    Future<TorrentRetention> Function()? retention,
  ]) {
    final Future<TorrentRetention> Function() read =
        retention ?? _refreshTorrentRetention;
    final Future<void> next = _retentionPublishes.then((_) async {
      final EmbeddedTorrentHostClient? host = _embedded.current;
      if (host == null) return;
      try {
        await host.publishRetention(await read());
      } on Object catch (e, st) {
        engineLog.log('ServerDownloadHost.publishTorrentRetention', e, st);
      }
    });
    _retentionPublishes = next;
    return next;
  }

  /// `torrent.engine` 三态 → 新任务落在哪个后端：与 app 的落点 / 就绪判据同一条规则
  /// （[resolveTorrentBackendForPlacement]：显式选的后端不可用就是不可用，只有 `auto`
  /// 在内置引擎不可用时退到配好了的 qB）。探测只加载库、不建 session。
  String? _resolveEngine() {
    if (backendOverride != null) return ServerConfig.torrentEngineEmbedded;
    return resolveTorrentBackendForPlacement(
      _torrentConfig(config.torrentEngine),
      _backends.availability,
    );
  }

  Future<void> start() async {
    if (_pipeline != null) return;
    _resolvedBackend = _resolveEngine();
    if (_resolvedBackend == null) {
      engineLog.logDiagnostic(
        'ServerDownloadHost',
        'no torrent backend: engine=${config.torrentEngine}, '
            'embedded lib=${_torrentLibraryPath ?? kFushiTorrentSpec.fileName} unavailable, '
            'qbittorrent ${_qbConfigured ? 'configured' : 'not configured'}',
      );
      return;
    }
    await downloadRoot.create(recursive: true);
    _sourceId = await _ensureDownloadSource();
    // 资源索引器：与 app 同一份用户 BT 站清单 + 同一个 Torznab 偏好键（同一张
    // preferences 表）。订阅服务的在场校验看它，客户端搜到的 provider id 才对得上。
    _startPipeline(_buildRegistry());
    // 有远程租约就立刻起内置引擎：已配对设备交来的种子随本机启动续传，而不是等
    // 对端下一次轮询才把 session 拉起来。
    if (_resolvedBackend == ServerConfig.torrentEngineEmbedded &&
        (await peerTorrentLeases.hashes()).isNotEmpty) {
      unawaited(_ensureEmbedded());
    }
    // getter 每次现建一份 registry（见 [subtitleProviderIds]），这里只算一次。
    final List<String> subtitleIds = subtitleProviderIds;
    engineLog.logDiagnostic(
      'ServerDownloadHost',
      'pipeline started (backend=$_resolvedBackend'
          '${_resolvedBackend == ServerConfig.torrentEngineQbittorrent ? ' ${config.qbittorrentUrl}' : ''}, '
          'root ${downloadRoot.path}, '
          'subtitles ${subtitleIds.isEmpty ? 'none' : subtitleIds.join('+')})',
    );
  }

  /// 下一轮字幕阶段会用哪些来源（按当前偏好 / 环境现算；一家没配时为空）。
  List<String> get subtitleProviderIds {
    final VideoSubtitleRegistryLease? lease = _subtitleSource.acquire();
    if (lease == null) return const <String>[];
    try {
      return <String>[
        for (final VideoSubtitleProvider provider in lease.registry.providers)
          provider.id,
      ];
    } finally {
      lease.release();
    }
  }

  void _startPipeline(VideoResourceRegistry registry) {
    _registry = registry;
    _runtime = DownloadRuntime.start(downloadRuntimeAssembly(registry));
    _subscriptions = null; // 让 getter 按新的 service 重建
  }

  /// 交给引擎下载运行时的装配（与 app 同一个 [DownloadRuntimeAssembly]）。服务端没有的
  /// 能力逐项写明原因，`docs/agent/server-parity-gaps.md` 的下载运行时钩子表由它生成。
  DownloadRuntimeAssembly downloadRuntimeAssembly(
    VideoResourceRegistry registry,
  ) => DownloadRuntimeAssembly(
    database: db,
    prefs: prefs,
    resourceRegistry: registry,
    pipelineWorkerId: 'fushi-server-${identity.deviceId}',
    subscriptionWorkerId: 'fushi-server-sub-${identity.deviceId}',
    pollInterval: pollInterval,
    backendResolver: _resolveBackend,
    scrapeCoordinator: scrape.coordinator,
    // 字幕来源不跟管线起停：每轮字幕阶段现借（见 [_subtitleSource]）。一家都没配
    // 时借不到——管线按「本机没配字幕」处理（best-effort 直接入库，required 的
    // 任务如实报 needsAttention），而不是拿空 registry 白搜一轮。
    subtitleSource: _subtitleSource,
    // 全局字幕语言（配置 `subtitle_language` + 偏好 `default_content_language`）：
    // 每轮字幕阶段开头现读，WebUI / 互联改了下一个任务即生效，在飞的那一轮不变。
    subtitleLanguages: () => VideoDownloadSubtitleLanguages(
      preferred: serverPreferredSubtitleLanguages(_subtitleLanguage()),
      defaultContentLanguage: serverDefaultContentLanguage(prefs),
      format: SubtitleUserChoices.read(prefs).format,
    ),
    // 按作品的字幕语言：读每系列记忆（app 写、经互联同步过来的同一个偏好键）。
    subtitleLanguageResolver: serverDownloadSubtitleLanguageResolver(prefs),
    // 按内嵌字幕轨对时间轴（开关每次现读，默认开）。
    subtitleAligner: serverSubtitleAligner(prefs),
    // 非视频域：整包按域入库（书 / 漫画 / 有声书），见 discovery_import_host.dart。
    discoveryImporter: serverDiscoveryImporter(db),
    manualTorrentDirectory: paths.area(EngineStorageArea.manualTorrents),
    // 目标来源失效的任务重试时改绑到服务端自己的下载来源（BUG-2755）。
    defaultTargetSourceId: () async => _sourceId,
    pipelineHooks: VideoDownloadPipelineHooks(
      embeddedCheckpoint: HostProvided<DownloadEmbeddedCheckpoint>(
        _checkpointEmbedded,
      ),
      downloadOnlyCompleted:
          const HostNotYetWired<DownloadOnlyCompletedHandler>(
            '有声书「只下载」完成后的转录后入库队列：服务端没有转录队列'
            '（server-parity-gaps.md「Download runtime」）',
          ),
      updateFeed: const HostNotApplicable<UpdateFeedPublisher>(
        '更新提醒是 app 的通知 / 首页卡片；服务端没有界面可投递',
      ),
      discArtwork: const HostNotYetWired<DiscCollectionReadyHook>(
        '原盘盘面图写入走 app 的 MediaCoverService（server-parity-gaps.md「Download runtime」）；'
        '合集照常入库，回落刮削图',
      ),
      releaseAudio: const HostNotYetWired<DownloadReleaseAudioHandOff>(
        '服务端没有音乐库（server-parity-gaps.md「Music libraries: deliberately deferred」）',
      ),
      releaseCompanionsRelocated:
          const HostNotYetWired<DownloadReleaseCompanionsRelocated>(
            '服务端没有音乐库（server-parity-gaps.md「Music libraries: deliberately deferred」）',
          ),
    ),
    // 保留集合本身变了才报（引擎运行时从任务表 / 来源表观察派生，与 app 同一个信号源）。
    downloadJobRetention: HostProvided<DownloadJobRetentionReport>(
      (Set<String> hashes) =>
          _reportTorrentRetention(TorrentRetentionHolder.downloadJobs, hashes),
    ),
  );

  /// 内置引擎接到新任务后：保留集合按库刷新、强制落一次 resume——进程在下一次周期保存
  /// 之前被杀，刚投递的任务也能续传（与 app 同一件事）。引擎没起时什么也不做。
  Future<void> _checkpointEmbedded(VideoDownloadJobRow job) async {
    if (job.backendKind != QbConnectionConfig.backendEmbedded) return;
    final EmbeddedTorrentHostClient? host = _embedded.current;
    if (host == null) return;
    try {
      await _publishTorrentRetention();
      await host.saveResumeSnapshot(force: true);
    } on Object catch (e, st) {
      engineLog.log('ServerDownloadHost.checkpointEmbedded', e, st);
    }
  }

  Future<void> _reloadOps = Future<void>.value();

  /// 资源索引器配置（Torznab 清单 / 用户 BT 站清单）改完后调：按偏好重建 registry，
  /// 对正在跑的 host 立即生效，与 app `reloadVideoDownloadPipelineRuntime` 同一形态
  /// ——registry 是构造期快照，管线与订阅服务都持有它，只能整套换新。
  ///
  /// 只换「搜索面」：torrent 后端（内置 libtorrent session / qBittorrent 客户端）与下载
  /// 来源不动，正在下的种子不受影响。旧订阅服务等在飞的检查跑完再退；旧管线最多等
  /// 5 秒交出租约（任务按落库阶段由新管线续上），旧 registry 的 HTTP client 要等旧管线
  /// **真正停下**才关——在飞的 `resolveSelection` 仍拿着它，提前关会让那一步平白失败。
  /// 多次保存串行执行。
  Future<void> reloadResourceIndexers() {
    final Future<void> next = _reloadOps.then((_) => _reloadResourceIndexers());
    _reloadOps = next.then<void>(
      (_) {},
      onError: (Object e, StackTrace st) =>
          engineLog.log('ServerDownloadHost.reloadResourceIndexers', e, st),
    );
    return next;
  }

  Future<void> _reloadResourceIndexers() async {
    final VideoResourceRegistry? oldRegistry = _registry;
    final DownloadRuntime? old = _runtime;
    if (old == null) {
      // 后端没起来：没有管线在用 registry，只换订阅面（能力位 providers 跟着新配置）。
      _registry = null;
      _subscriptions = null;
      oldRegistry?.close();
      return;
    }
    // 换档期间 _registry 仍指向旧的：这段时间来的订阅请求拿旧 registry + 无 service
    // （能力位 supported=false，建订阅 409），不会顺手再造一个没人关的 registry。
    _runtime = null;
    _subscriptions = null;
    await old.dispose(drainTimeout: const Duration(seconds: 5));
    _startPipeline(_buildRegistry());
    unawaited(
      old.pipeline.stop().whenComplete(() {
        oldRegistry?.close();
      }),
    );
    engineLog.logDiagnostic(
      'ServerDownloadHost',
      'resource indexers reloaded: ${availableResourceProviderIds.join(', ')}',
    );
    // 因「没有可用 BT 站」暂停的订阅：来源变了就唤醒重查（不 await——重查要联网搜，
    // 不该拖住保存请求；新服务被下一次重载 dispose 时它自己收手）。
    final VideoDownloadSubscriptionService? fresh = _subscriptionService;
    if (fresh != null) {
      unawaited(
        fresh.wakeBtSiteMissingSubscriptions().catchError(
          (Object e, StackTrace st) => engineLog.log(
            'ServerDownloadHost.wakeBtSiteMissingSubscriptions',
            e,
            st,
          ),
        ),
      );
    }
  }

  /// 内置引擎 session 懒建（幂等）；库/端口失败 → null，调用方报 ActionRequired。
  Future<EmbeddedTorrentHostClient?> _ensureEmbedded() => _embedded.ensure(
    _openEmbedded,
    onLost: (EmbeddedTorrentHostClient _) => engineLog.logDiagnostic(
      'ServerDownloadHost',
      'embedded torrent worker exited unexpectedly; rebuilding on next job',
    ),
  );

  Future<EmbeddedTorrentHostClient?> _openEmbedded() async {
    await paths.torrentResume.create(recursive: true);
    // 保留集合 = video_download_jobs 里仍活着的 embedded 任务 + 已配对设备的远程
    // 租约；resume 目录只是它的镜像。
    final TorrentRetention retention = await _refreshTorrentRetention();
    final EmbeddedTorrentHostClient? host =
        await EmbeddedTorrentHostClient.open(
          EmbeddedTorrentHostOpenArgs(
            libraryPath: _torrentLibraryPath,
            baseSavePath: downloadRoot.path,
            // 整套配置（限速 / 内存 / 会话 / 反吸血 / 上传策略）与 app 同一份下发序列，
            // 由工作 isolate 在握手与维护时钟之前铺上（BUG-5160：此前服务端只铺会话级
            // 设置，「关上传」从未生效；BUG-6236：打开后再投递时，维护时钟会先按
            // 默认配置跑一拍策略）。
            config: _qbConfig,
            resumeDir: paths.torrentResume.path,
            retention: retention,
            listenInterfaces: config.torrentListen,
            maintenanceInterval: maintenanceInterval,
          ),
          httpClientFactory: () async => createAppHttpIoClient(),
          factory: _embeddedHostFactory,
        );
    if (host == null) {
      engineLog.logDiagnostic(
        'ServerDownloadHost',
        'embedded torrent session failed to open',
      );
      return null;
    }
    engineLog.logDiagnostic(
      'ServerDownloadHost',
      'embedded libtorrent ${host.libtorrentVersion} on ${config.torrentListen}',
    );
    return host;
  }

  /// 按偏好建 registry：用户 BT 站（Fushi 不内置任何站点）+ Torznab。
  ///
  /// 保持同步：订阅面的 getter（[subscriptions] / [availableResourceProviderIds]）在
  /// 后端没起来时也要现取一份 registry。逐站点用引擎的单站工厂
  /// `createBtSiteResourceProvider`（与 `createBtSiteResourceProviders` 同一判据、同一
  /// 优先级编号），client 只给真正注册的站点建，所有权交给 provider（registry.close 关）。
  VideoResourceRegistry _buildRegistry() {
    final List<TorznabIndexerConfig> torznab = readTorznabIndexerConfigs(
      prefs,
      onDecodeError: (Object e, StackTrace st) =>
          engineLog.log('ServerDownloadHost.torznabConfig', e, st),
    );
    final List<BtSiteConfig> sites = readBtSiteConfigs(
      prefs,
      onDecodeError: (Object e, StackTrace st) =>
          engineLog.log('ServerDownloadHost.btSiteConfig', e, st),
    );
    final List<VideoResourceProvider> btProviders = <VideoResourceProvider>[];
    int index = 0;
    for (final BtSiteConfig site in sites) {
      if (!site.enabled || site.effectiveVideoCategories.isEmpty) continue;
      final VideoResourceProvider? provider = createBtSiteResourceProvider(
        site,
        createAppHttpIoClient(),
        index: index++,
      );
      if (provider != null) btProviders.add(provider);
    }
    return VideoResourceRegistry(<VideoResourceProvider>[
      ...btProviders,
      // 没有启用的索引器就不注册（判据与 app 同一处，见 torznabHasEnabledIndexer，BUG-2818）。
      if (torznabHasEnabledIndexer(torznab))
        TorznabClient(
          indexers: torznab,
          client: createAppHttpIoClient(),
          closesClient: true,
        ),
    ]);
  }

  /// 当前 registry 里实际注册的用户 BT 站 id（启用且对至少一个视频域生效的站点；
  /// WebUI 标「生效中」用）。
  List<String> get activeBtSiteIds =>
      (_subscriptions ??= _buildSubscriptionHost()).activeBtSiteIds;

  PipelineSubscriptionHost _buildSubscriptionHost() => PipelineSubscriptionHost(
    db: db,
    // 后端没起来时也由本对象持有（stop / 下次重载时关），不留孤儿 HTTP client。
    registry: _registry ??= _buildRegistry(),
    backendTarget: () => VideoDownloadBackendTarget(
      identity: _identity(),
      category: _qbConfig.category,
    ),
    targetSourceId: () =>
        _sourceId ??
        (throw const VideoDownloadPipelineActionRequired(
          'download source not ready',
        )),
    backendName: _resolvedBackend ?? 'none',
    service: _subscriptionService,
  );

  Future<void> stop() async {
    // 等在途的索引器重载落地，否则它会在 stop 之后再起一套没人关的管线。
    await _reloadOps;
    final DownloadRuntime? runtime = _runtime;
    _runtime = null;
    _subscriptions = null;
    await runtime?.dispose(drainTimeout: const Duration(seconds: 5));
    _registry?.close();
    _registry = null;
    _backend?.close();
    _backend = null;
    final EmbeddedTorrentHostClient? embedded = await _embedded.take();
    if (embedded != null) {
      await embedded.updateRetention(await _refreshTorrentRetention());
      await embedded.dispose();
    }
  }

  /// 下载落盘根 `<documents>/anime_downloads/content`（[downloadRoot]）的托管视频源行（管线
  /// organize/import 要靠它落库）。
  Future<int> _ensureDownloadSource() async {
    final String root = p.normalize(downloadRoot.absolute.path);
    for (final MediaSourceRow row in await db.getMediaSourcesByKind('video')) {
      if (row.transport == 'local' && p.normalize(row.rootPath) == root) {
        return row.id;
      }
    }
    return db.insertMediaSource(
      MediaSourcesCompanion(
        label: const Value('fushi_server downloads'),
        mediaKind: const Value('video'),
        transport: const Value('local'),
        rootPath: Value(root),
        recursive: const Value(true),
        createdAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }

  /// 新任务的落点身份（启动时解析定的后端）。
  VideoDownloadBackendIdentity _identity() => _identityOf(
    _resolvedBackend == ServerConfig.torrentEngineEmbedded
        ? QbConnectionConfig.backendEmbedded
        : QbConnectionConfig.backendQbittorrent,
  );

  /// [kind] 这个具体后端的实例身份（配置定成它）。
  VideoDownloadBackendIdentity _identityOf(String kind) =>
      buildVideoDownloadBackendIdentity(
        config: _torrentConfig(kind),
        resolvedBackend: kind,
        embeddedInstallationId: identity.deviceId,
      );

  /// 管线认领任务时取的后端：任务落在哪个后端就问哪个（引擎
  /// [TorrentBackendFactory.claim]，与 app 同一条规则、同一处分类）。`auto` 的新任务落点
  /// 随内置库可用性在重启之间翻转时，已有任务不跟着翻；是不是同一台后端由管线按身份
  /// 指纹核对。这里只把认领结果映射成管线的报错：内置引擎此刻不可用 → ActionRequired；
  /// 配置已容不下它 / 没配好 → null（管线报「原后端没配置」）。
  Future<VideoDownloadBackendBinding?> _resolveBackend(
    VideoDownloadJobRow job,
  ) async {
    final TorrentBackend? override = backendOverride;
    if (override != null) {
      return VideoDownloadBackendBinding(
        backend: override,
        identity: _identity(),
      );
    }
    switch (_backends.claim(
      _torrentConfig(config.torrentEngine),
      job.backendKind,
    )) {
      case TorrentBackendClaimEmbeddedUnavailable():
        throw const VideoDownloadPipelineActionRequired(
          _embeddedUnavailableOnHost,
        );
      case TorrentBackendClaimUnconfigured():
        return null;
      case TorrentBackendClaimed(:final TorrentBackendPlacement placement):
        switch (placement.backend) {
          case QbConnectionConfig.backendEmbedded:
            final TorrentBackend? view = await _embeddedBackend();
            if (view == null) {
              throw const VideoDownloadPipelineActionRequired(
                _embeddedUnavailableOnHost,
              );
            }
            // 短命视图，共享常驻 session（与 app 的后端工厂同一份）。
            return VideoDownloadBackendBinding(
              backend: view,
              identity: _identityOf(QbConnectionConfig.backendEmbedded),
            );
          case QbConnectionConfig.backendQbittorrent:
            return VideoDownloadBackendBinding(
              backend: _qbBackend(),
              identity: _identityOf(QbConnectionConfig.backendQbittorrent),
            );
          default:
            // 服务端不借别人的引擎（UnsupportedRemoteTorrentBackendSource），配置里
            // 选不到 fushi_host：认领按服务端配置定出落点，走到这里是装配写错了。
            throw InvariantError(
              'server cannot claim a ${placement.backend} download job',
            );
        }
    }
  }

  /// 内置引擎此刻建不出来（库缺失 / 端口失败）时管线报给用户的原因。
  static const String _embeddedUnavailableOnHost =
      'embedded torrent engine unavailable on this host';

  @override
  Future<Map<String, Object?>> capability() async => <String, Object?>{
    'supported': configured,
    'backend': _resolvedBackend ?? 'none',
    'kinds': <String>['video', ...kServerDownloadDiscoveryKinds],
  };

  @override
  FushiDatabase get jobsDatabase => db;

  @override
  VideoDownloadPipelineService? get jobsPipeline => _pipeline;

  @override
  Future<String> add(HostDownloadAddRequest request) async {
    // 能力位 `kinds` 之外的域（游戏，或不认识的值）：客户端照规矩不会投，投了按 400 拒。
    // 判据与能力位同一个集合，两边不会各说各话。
    final String? discoveryKind = request.discoveryKind;
    DiscoveryMediaKind? kind;
    if (discoveryKind != null) {
      if (!kServerDownloadDiscoveryKinds.contains(discoveryKind)) {
        throw ArgumentError('this host does not import "$discoveryKind"');
      }
      kind = DiscoveryMediaKind.values.byName(discoveryKind);
    }
    final VideoDownloadPipelineService? pipeline = _pipeline;
    final int? sourceId = _sourceId;
    // 服务端只有一个受管视频来源（`<documents>/downloads`），没有目标库可选。
    final int? requested = request.targetSourceId;
    if (requested != null && (kind != null || requested != sourceId)) {
      throw ArgumentError('this host has no video library $requested');
    }
    if (pipeline == null || sourceId == null) {
      throw const VideoDownloadPipelineActionRequired(
        'downloads are not configured on this host',
      );
    }
    return pipeline.enqueueManual(
      request.toEnqueueRequest(
        backendTarget: VideoDownloadBackendTarget(
          identity: _identity(),
          category: _qbConfig.category,
        ),
        discoveryKind: kind,
        // 非视频任务不进受管视频来源（文件留在下载目录原地，整包按域入库）。
        targetSourceId: kind == null ? sourceId : null,
      ),
    );
  }

  @override
  Future<bool> deleteJob(String jobId, {bool? deleteFiles}) async {
    // [deleteFiles] 是对端的显式选择（BUG-3437），按字面执行；缺省（旧客户端 /
    // admin WebUI 不带参数）保持历史行为：整台机器为对端服务，连下载数据一起删。
    final bool effective = deleteFiles ?? true;
    await requireJobsPipeline.deleteJob(jobId, deleteFiles: effective);
    return effective;
  }
}

/// 见 [ServerDownloadHost.subscriptions]：每次调用转给当前那一份订阅面。
class _ForwardingSubscriptionHost implements HostSubscriptionHost {
  _ForwardingSubscriptionHost(this._current);

  final HostSubscriptionHost Function() _current;

  @override
  Future<Map<String, Object?>> capability() => _current().capability();

  @override
  Future<List<VideoDownloadSubscriptionRow>> list() => _current().list();

  @override
  Future<Map<String, Map<String, int>>> itemCounts() => _current().itemCounts();

  @override
  Future<T> atomicWrite<T>(
    Future<T> Function(HostSubscriptionHost host) write,
  ) => _current().atomicWrite(write);

  @override
  Future<VideoDownloadSubscriptionRow> create(
    HostSubscriptionCreateRequest request, {
    bool insertOnly = false,
  }) => _current().create(request, insertOnly: insertOnly);

  @override
  Future<void> setEnabled(String subscriptionId, bool enabled) =>
      _current().setEnabled(subscriptionId, enabled);

  @override
  Future<void> checkNow(String? subscriptionId) =>
      _current().checkNow(subscriptionId);

  @override
  Future<void> delete(String subscriptionId) =>
      _current().delete(subscriptionId);

  @override
  Future<List<VideoDownloadSubscriptionItemRow>> items(String subscriptionId) =>
      _current().items(subscriptionId);

  @override
  Future<VideoDownloadSubscriptionRow> update(
    String subscriptionId,
    VideoDownloadSubscriptionRuleEdit edit,
  ) => _current().update(subscriptionId, edit);

  @override
  SubscriptionProviderCatalog providerCatalog() => _current().providerCatalog();

  @override
  Future<bool> acceptsTargetSource(int sourceId) =>
      _current().acceptsTargetSource(sourceId);
}

/// 服务端的内置引擎来源（[TorrentBackendFactory] 的端口）。
final class _ServerEmbeddedTorrentSource
    implements EmbeddedTorrentBackendSource {
  _ServerEmbeddedTorrentSource(this._host);

  final ServerDownloadHost _host;

  @override
  bool get supported => true;

  @override
  EmbeddedTorrentHostCapabilities? get capabilities =>
      _host._embeddedCapabilities;

  @override
  Future<EmbeddedTorrentHostClient?> ensure() => _host._ensureEmbedded();

  @override
  bool get holdsTorrents =>
      _host._embedded.current != null ||
      embeddedTorrentResumeDirMayHoldTorrents(_host.paths.torrentResume.path);
}
