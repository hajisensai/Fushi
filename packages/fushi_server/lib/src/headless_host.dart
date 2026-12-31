/// 无头 host：把引擎里的互联服务器、本地库服务、远程 OCR 任务管理器、TLS 身份、
/// 配对回调和 mDNS 广播组装成一个可 start/stop 的进程级对象。
///
/// 与 app 的 `FushiSyncServerController._startOrchestration` 一一对应：
/// 同一份 `FushiSyncServer`、同一份 `LocalLibraryHostService`、同一份
/// `MangaOcrHostJobManager`，区别只在回调的实现（没有 UI：PIN 打到日志与 WebUI、
/// 审批以 PIN 为准）。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:fushi_engine/sync/interconnect_owner_devices.dart';
import 'package:fushi_engine/sync/optional_host_modules.dart';
import 'package:fushi_engine/sync/torrent_engine/host_torrent_engine_routes.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_module.dart';
import 'package:fushi_engine/sync/downloads/host_download_routes.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart' show FushiDicts;
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/media/video/video_member_file.dart';
import 'package:fushi_engine/media/video/video_series_index.dart';
import 'package:fushi_engine/asr/asr_host_job_runner.dart';
import 'package:fushi_asr_core/asr_core.dart' as asr show AsrAudioProfile;
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/sync/extension_popup_appearance.dart';
import 'package:fushi_engine/sync/host_update/host_update_protocol.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_engine/sync/interconnect_extension_tokens.dart';
import 'package:fushi_engine/sync/interconnect_host_runtime.dart';
import 'package:fushi_engine/sync/interconnect_p2p.dart';
import 'package:fushi_engine/srs/sync2/srs_host_directory.dart'
    show srsHostUploadedSegmentDevice;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show videoBookDiscTitlePath, videoBookEpisodePath;
import 'package:fushi_engine/media/video/subtitle/video_subtitle_registry.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show VideoSubtitleBackfillReport;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/moss_provisioning.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_host_job_runner.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart'
    show videoSubtitleJobsRootUnder;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart';
import 'package:fushi_engine/ocr/manga_ocr_service_impl.dart';
import 'package:fushi_engine/pdf/pdf_importer.dart';
import 'package:fushi_engine/sync/fushi_manga_ocr_host.dart';
import 'package:fushi_engine/sync/fushi_screen_ocr_host.dart';
import 'package:fushi_engine/sync/assistant/agent_assistant_host.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:fushi_engine/media/music/host/engine_music_library_host.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show VideoSubtitleBackfillRunner;
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/game_stream/game_stream_service.dart';
import 'package:fushi_engine/sync/graphic_subtitle_track_export.dart';
import 'package:fushi_engine/sync/interconnect_leaderboard_link.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/interconnect_plugin_relay.dart';
import 'package:fushi_engine/sync/interconnect_source_share.dart';
import 'package:fushi_engine/sync/video_remote_service.dart';
import 'package:fushi_engine/sync/host_jobs/file_content_hash_cache.dart';
import 'package:fushi_engine/sync/host_jobs/host_audiobook_inputs.dart';
import 'package:fushi_engine/sync/host_jobs/host_input_matcher.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_manager.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_runner.dart';
import 'package:fushi_engine/sync/interconnect_graphic_subtitle_export.dart';
import 'package:fushi_engine/sync/local_audio_library_store.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi_engine/sync/manga_sync_package.dart';
import 'package:fushi_engine/sync/online_library_sync.dart'
    show OnlineLibraryParticipant;
import 'package:fushi_engine/sync/online_manga_host_reader.dart'
    show OnlineMangaHostReader;
import 'package:fushi_engine/sync/override_title_db.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_module.dart'
    show RemoteDebugHost;
import 'package:fushi_engine/sync/pairing/fushi_pair_link.dart';
import 'package:fushi_engine/sync/pairing/fushi_pairing_protocol.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart';
import 'package:fushi_server/src/word_audio_host.dart';
import 'package:fushi_server/src/anki_landing.dart';
import 'package:fushi_server/src/config/server_ai_config.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/self_update/server_self_updater.dart';
import 'package:fushi_server/src/admin/admin_ops.dart';
import 'package:fushi_server/src/agent_host.dart';
import 'package:fushi_server/src/assistant_host.dart';
import 'package:fushi_server/src/dictionary_host.dart';
import 'package:fushi_server/src/download_host.dart';
import 'package:fushi_server/src/host_bindings.dart';
import 'package:fushi_server/src/lan_advertiser.dart';
import 'package:fushi_server/src/peer_torrent_engine.dart';
import 'package:fushi_server/src/leaderboard_link_host.dart';
import 'package:fushi_server/src/profile_hub.dart';
import 'package:fushi_server/src/remote_mining_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_ankiconnect.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_ai_route.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:fushi_server/src/server_srs.dart';
import 'package:fushi_srs/fushi_srs.dart'
    show SrsGen4MigrationBackend, SrsNativeGen4MigrationBackend;
import 'package:fushi_server/src/server_subtitle_backfill.dart';
import 'package:fushi_server/src/server_subtitle_providers.dart';
import 'package:fushi_server/src/video_scrape_host.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_cli/cli_output.dart';

/// 一条待输入的配对 PIN（无头进程的「审批弹窗」：CLI 日志 + WebUI 状态）。按会话持有，
/// 并发的配对请求各占一条，互不覆盖。
class PendingPairing {
  const PendingPairing({
    required this.sessionId,
    required this.pin,
    required this.deviceName,
    required this.remoteAddress,
    required this.createdAt,
  });

  /// 配对会话 id（只在进程内用来按会话收起，不下发给 WebUI）。
  final String sessionId;
  final String pin;
  final String? deviceName;
  final String? remoteAddress;
  final DateTime createdAt;
}

/// 管理员签发配对链接的结果（BUG-4391）：签出 [PairLinkIssued]，或签不出的原因
/// [PairLinkUnavailable]。
sealed class PairLinkOutcome {
  const PairLinkOutcome();
}

/// 一次性配对链接（`fushi://pair?...&k=<票据>`）及票据失效时刻。
final class PairLinkIssued extends PairLinkOutcome {
  const PairLinkIssued({
    required this.uri,
    required this.expiresAt,
    this.addressUrls = const <String>[],
  });

  final String uri;
  final DateTime expiresAt;

  /// 链接里公布的地址 URL（admin API 据此判断「手机其实连不上」并提示）。
  final List<String> addressUrls;
}

/// 签不出链接。[reason] 是 admin API 的 wire 值：`not_running`（互联服务没在跑）/
/// `no_reachable_address`（没有可公布的地址：明文 host 的网卡地址不公布，又没有
/// HTTPS 公网地址 / P2P，app 解析不出这种链接）。
final class PairLinkUnavailable extends PairLinkOutcome {
  const PairLinkUnavailable(this.reason);

  static const String notRunning = 'not_running';
  static const String noReachableAddress = 'no_reachable_address';

  final String reason;
}

/// 串行化库变动（对应 app 的 `runExclusiveWithSync`）。
class _AsyncMutex {
  Future<void> _tail = Future<void>.value();

  Future<void> run(Future<void> Function() body) {
    final Completer<void> done = Completer<void>();
    final Future<void> prev = _tail;
    _tail = done.future;
    return prev.then((_) => body()).whenComplete(done.complete);
  }
}

class HeadlessHost {
  HeadlessHost({
    required ServerConfig config,
    required this.paths,
    required this.db,
    required this.prefs,
    required this.identity,
    ServerDictionaryHost? dictionaryHost,
    HostSelfUpdater Function({
      required Future<bool> Function() isAllowed,
      required void Function() onInstalled,
      Future<void> Function()? beforeInstall,
    })?
    selfUpdaterFactory,
    VideoSubtitleRegistry Function()? subtitleRegistryFactory,
    HttpClient Function()? srsRwkvHttpClient,
    SrsGen4MigrationBackend? srsMigration,
  }) : _config = config,
       _srsRwkvHttpClient = srsRwkvHttpClient,
       _srsMigration = srsMigration,
       _injectedDictionaryHost = dictionaryHost,
       _selfUpdaterFactory =
           selfUpdaterFactory ?? ServerSelfUpdater.forRunningBundle,
       _subtitleRegistryFactory =
           subtitleRegistryFactory ??
           (() => buildServerSubtitleRegistry(prefs));

  ServerConfig _config;

  /// 当前配置（WebUI 改完经 [applyConfig] 推进来）。只有运行期可变的项从这里
  /// 实时读（公网地址 / 局域网 PIN / P2P）；端口、绑定、TLS 这类要重启的，在
  /// [start] 时取快照（见 [_loopbackOnly]），不跟着新配置漂。
  ServerConfig get config => _config;

  /// 互联远程自更新的装配（测试可注入；生产按运行中的发布包建）。
  final HostSelfUpdater Function({
    required Future<bool> Function() isAllowed,
    required void Function() onInstalled,
    Future<void> Function()? beforeInstall,
  })
  _selfUpdaterFactory;

  /// 远程更新换包之前要做的事（`serve` 接上更新前整机备份，见 server_backup_service.dart `runPreUpdate`）。
  /// 现读：在 [start] 之后接上也生效。
  Future<void> Function()? beforeSelfUpdateInstall;
  final Completer<void> _selfUpdateInstalled = Completer<void>();

  /// 远程更新已把新版换进安装目录：`serve` 等到它就停服，以 [kExitSelfUpdated]
  /// 退出，由服务管理器拉起新版。
  Future<void> get selfUpdateInstalled => _selfUpdateInstalled.future;

  /// 在线字幕来源（下载管线字幕阶段 + 单视频补字幕）。生产 =
  /// [buildServerSubtitleRegistry]：只装偏好开着且有 key 的来源；测试注入假来源。
  final VideoSubtitleRegistry Function() _subtitleRegistryFactory;

  /// 复习库下载 RWKV 权重用的 HTTP 客户端（测试注入不碰网络的；null = 全局代理设置下的缺省客户端）。
  final HttpClient Function()? _srsRwkvHttpClient;

  /// 复习库换代迁移的执行端（测试接缝：让整机备份等 admin 端点在「迁移进行中」下走真 [HeadlessHost]；null = 原生库）。
  final SrsGen4MigrationBackend? _srsMigration;
  final ServerPaths paths;
  final FushiDatabase db;
  final ServerPrefs prefs;
  final ServerIdentity identity;

  /// 互联 host 的运行时（引擎 [InterconnectHostRuntime]，与 app 当 host 同一份）：持有在跑的 server，
  /// 管配对落库、凭据源与 P2P 隧道挂接。这里只给它数据库连接、P2P 端点操作口与配置里开关的读法。
  late final InterconnectHostRuntime _runtime = InterconnectHostRuntime(
    database: () => db,
    p2p: _p2pPort,
    // 实时读配置：WebUI 改完经 [applyConfig] 让运行时对账一次。
    p2pEnabled: () async => config.p2p,
    p2pEndpointFailureText: () => tr(
      'P2P 端点启动失败（详见日志）',
      'Failed to start the P2P endpoint (see the log)',
    ),
    // 状态由 [p2pStatus] / 配对列表按需现读，没有要推的视图。
    onP2pChanged: () {},
    onPairedPeersChanged: () {},
  );

  /// P2P 端点：私钥存服务端偏好表（设备身份，不进用户手改的配置文件）；只为 host 而开，隧道
  /// 卸下就关掉（关掉才不再连公共中继；NodeId 不变，私钥持久）。
  late final _ServerP2pHostPort _p2pPort = _ServerP2pHostPort(
    InterconnectP2pRuntime(
      loadSecret: () async =>
          prefs.prefOrNull<String>(kInterconnectP2pSecretPref),
      saveSecret: (String secret) =>
          prefs.setPref(kInterconnectP2pSecretPref, secret),
      // 实时读：换中继时运行时关掉旧端点，下一次 ensure 按新值重建。
      loadRelayUrls: () async => config.p2pRelays,
    ),
  );

  FushiSyncServer? get _server => _runtime.server;

  /// 运行中的互联 server（未启动为 null）；admin API 经它进程内代调互联接口。
  FushiSyncServer? get syncServer => _server;

  /// 进程内调 admin API 的入口（`serve` 建好 admin API 后接上）。远端 AI 助手会话的
  /// 工具集就是服务端描述的 admin 操作，没接上时能力位报 `not_ready`。
  AdminInvoke? adminInvoke;
  LanAdvertiser? _advertiser;
  MangaOcrServiceImpl? _ocrService;
  Map<String, MangaOcrServiceImpl> _ocrModelServices =
      const <String, MangaOcrServiceImpl>{};
  HostJobManager? _jobs;
  ServerDownloadHost? _downloads;
  ServerAgentHistoryPruner? _agentHistoryPruner;
  ServerAnkiLanding? _anki;
  ServerRemoteMiningService? _mining;
  ServerSrs? _srs;

  /// 复习出处的系列名来源（服务端的视频库，BUG-6332）。
  late final VideoSeriesIndexSource _videoSeries = VideoSeriesIndexSource(
    () => db,
  );
  ServerAnkiConnect? _ankiConnect;
  ServerVideoScrape? _videoScrape;

  /// 测试注入的词典引擎（指定原生库 / 变形表目录）；null = [start] 按 bundle 布局建。
  final ServerDictionaryHost? _injectedDictionaryHost;
  ServerDictionaryHost? _dictionaries;
  final _AsyncMutex _mutex = _AsyncMutex();

  /// 同步状态域的窄锁（对应 app 的 `runExclusiveWithSyncStateApply`）：对端聚合 /
  /// 合集 / 进度与播放位置这类单行读-比较-写只彼此互斥，不排在 [_mutex] 罩着的
  /// 书 / 视频大文件导入后面——那样对端 15s 内拿不到响应就判超时。
  final _AsyncMutex _syncStateMutex = _AsyncMutex();

  /// 互联「配置文件」寄存处（对端推来 / 拉走的配置方案；WebUI 列表与指定也走它）。
  late final ServerProfileHub profiles = ServerProfileHub(
    directory: paths.interconnectProfiles,
    readPinnedId: () => prefs.getRaw(ServerProfileHub.pinnedPrefKey),
    writePinnedId: (String? id) =>
        prefs.setRaw(ServerProfileHub.pinnedPrefKey, id ?? ''),
  );

  /// [start] 时的监听范围是否只在本机回环（重启前改了 `bind` 也按实际监听判；
  /// 判据只有 [FushiListenScope.isLoopbackOnly] 一份，`::1` / `127.0.0.2` 也算）。
  bool _loopbackOnly = false;

  /// 按会话持有的待输入 PIN（插入序 = 时间序），上限 [_maxPendingPairings]。
  final LinkedHashMap<String, PendingPairing> _pendingPairings =
      LinkedHashMap<String, PendingPairing>();
  static const int _maxPendingPairings = 8;
  String? _hostFingerprint;
  SecurityContext? _securityContext;

  /// 给 CLI / WebUI 看的状态：最新一条待输入 PIN（兼容单条展示）。
  PendingPairing? get pendingPairing {
    final List<PendingPairing> all = pendingPairings;
    return all.isEmpty ? null : all.last;
  }

  /// 所有未过期的待输入 PIN（旧→新）。会话过了 [kFushiPairSessionTtl] 就不可能再被
  /// confirm，读前剔除。
  List<PendingPairing> get pendingPairings {
    final DateTime cutoff = DateTime.now().subtract(kFushiPairSessionTtl);
    _pendingPairings.removeWhere(
      (String _, PendingPairing p) => p.createdAt.isBefore(cutoff),
    );
    return List<PendingPairing>.unmodifiable(_pendingPairings.values);
  }

  String? get hostFingerprint => _hostFingerprint;

  /// 已落盘的证书是 BUG-4985 之前的旧格式（Chrome 拒收，WebUI 打不开）；
  /// `fushi_server admin reset-tls` 重签。
  bool get tlsCertificateChromeRejected => _tlsCertificateChromeRejected;
  bool _tlsCertificateChromeRejected = false;

  /// 互联端口用的 TLS 上下文；admin 端口复用同一份自签证书。
  SecurityContext? get securityContext => _securityContext;
  bool get isRunning => _server != null;
  int get port => _server?.port ?? config.port;
  MangaOcrServiceImpl? get ocrService => _ocrService;

  /// 对端可点名的漫画 OCR 模型（key → 服务）：本平台列得出的每个本机模型一份。
  /// WebUI 逐个显示就绪态、逐个下载。
  Map<String, MangaOcrServiceImpl> get ocrModelServices => _ocrModelServices;
  HostJobManager? get jobs => _jobs;
  ServerDownloadHost? get downloads => _downloads;
  HostSubscriptionHost? get subscriptions => _downloads?.subscriptions;

  /// 进程共享的视频刮削（扫描补刮 / 下载导入 / 客户端远程重刮共用）。[start] 之后非空。
  ServerVideoScrape? get videoScrape => _videoScrape;

  /// Anki 落地（手机的待发卡经互联同步进来，这里写进 Anki 并同步）。
  ServerAnkiLanding? get anki => _anki;

  /// 服务端复习库（`srs:` 段选了 profile 才开；见 server_srs.dart）。[start] 之后非空。
  ServerSrs? get srs => _srs;

  /// AnkiConnect 兼容监听（`ankiconnect:` 段，默认关）。[start] 之后非空。
  ServerAnkiConnect? get ankiConnect => _ankiConnect;

  /// 词典引擎（互联查词 / 词典媒体）。[start] 之后非空：原生库加载不了时 [start] 直接抛
  /// （`NativeLibraryUnavailableError`），没有「起来了但查不了词」的状态。
  ServerDictionaryHost? get dictionaries => _dictionaries;

  /// 吊销一台已配对设备（连同「我的设备」标记与设备钥匙指纹），返回是否真的删了。删后服务器
  /// 重读凭据，旧 token 立刻失效。
  Future<bool> revokePeer(String peerId) => _runtime.revokePeer(peerId);

  /// 签一枚浏览器扩展凭据，立即生效；token 只从这里返回一次。
  Future<({BrowserExtensionToken entry, String token})> issueExtensionToken({
    required String? name,
  }) => _runtime.issueExtensionToken(name: name);

  /// 吊销一枚浏览器扩展凭据，立即生效；返回是否真的删了。
  Future<bool> revokeExtensionToken(String id) =>
      _runtime.revokeExtensionToken(id);

  /// 没点名落点的卡（浏览器扩展制的卡都是）此刻落到哪；互联 host 没起来时为 null。
  Future<ServerMiningDestination?> miningDestination() async =>
      _server == null ? null : await _mining?.defaultDestination();

  /// 因 PIN 失败过多而暂停配对的来源类别及解锁时刻（BUG-4391）；host 没跑时为空。
  Map<FushiPairOriginClass, DateTime> get pairingLockouts =>
      _server?.pairingLockouts ?? const <FushiPairOriginClass, DateTime>{};

  /// 管理员解除配对锁定（BUG-4391）。
  void resetPairingLockout() => _server?.resetPairingLockout();

  /// 管理员签发一次性配对链接（BUG-4391）：票据配对凭 192-bit secret，不走 PIN、
  /// 不进 PIN 失败预算，公网类别被爆破锁住时只能从公网接入的用户仍有路可走。
  /// 票据 TTL 用引擎默认；再签一张即作废上一张（引擎语义）。链接没有可公布地址时
  /// 立刻作废票据并报 [PairLinkUnavailable.noReachableAddress]，不发 app 解析不了
  /// 的废链接。
  Future<PairLinkOutcome> createPairLink() async {
    final FushiSyncServer? server = _server;
    if (server == null) {
      return const PairLinkUnavailable(PairLinkUnavailable.notRunning);
    }
    final FushiPairTicket ticket = server.issuePairTicket();
    final FushiPairLink link = await server.buildPairLink(ticket: ticket);
    if (link.addresses.isEmpty) {
      server.revokePairTicket();
      return const PairLinkUnavailable(PairLinkUnavailable.noReachableAddress);
    }
    return PairLinkIssued(
      uri: link.toUri(),
      expiresAt: ticket.expiresAt,
      addressUrls: <String>[
        for (final InterconnectHostAddress a in link.addresses) a.url,
      ],
    );
  }

  /// 配对 PIN 出现/消失时的观察者（WebUI SSE、CLI 打印）。
  final StreamController<PendingPairing?> pairingEvents =
      StreamController<PendingPairing?>.broadcast();

  Future<void> start() async {
    if (_server != null) return;
    await paths.ensureLayout();
    // 本地音频库补内容身份 + 收掉内容相同的重复登记（拍板 pr3481）。要在开始
    // 接推送之前跑完：它读改写同一个登记偏好，与并发的导入交错会丢条目。只有
    // 升级后第一次启动要扫库，身份写回登记后再启动就是纯读偏好。
    try {
      await localAudio.normalizeContentIdentities();
    } catch (e, stack) {
      engineLog.log('HeadlessHost.localAudioIdentity', e, stack);
    }
    // 大库头一次补查询索引要几秒，后台先做，免得第一次查发音等它。
    unawaited(wordAudio.prepareLibraries());
    // 远程更新的启动收尾（还原中断的换包、删旧文件）不在这里：它必须先于开库，
    // 在 withServerRuntime 里做（server_update_recovery.dart）。

    SecurityContext? securityContext;
    FushiHostTransport transport = const FushiHostPlainHttp();
    if (config.tls) {
      final InterconnectHostTls tls = await InterconnectHostTls.load(
        dataDir: paths.syncData.path,
      );
      securityContext = tls.securityContext;
      _hostFingerprint = tls.fingerprintSha256;
      _tlsCertificateChromeRejected = tls.chromeRejectedLegacyCertificate;
      transport = FushiHostHttps(
        securityContext: tls.securityContext,
        fingerprint: tls.fingerprintSha256,
      );
    }
    _securityContext = securityContext;

    final MangaOcrServiceImpl ocrService = MangaOcrServiceImpl();
    _ocrService = ocrService;
    // 用户导入的自定义槽是 app 独有（导入入口只在 app 设置页），服务端不列。
    _ocrModelServices = <String, MangaOcrServiceImpl>{
      for (final MangaOcrLocalModel model in MangaOcrLocalModel.builtInValues)
        if (MangaOcrLocalModel.forPlatform(model.key) == model)
          // 默认模型复用 [ocrService] 这一个实例（它就是按默认模型建的）。
          model.key: model == kDefaultMangaOcrLocalModel
              ? ocrService
              : MangaOcrServiceImpl(localModel: model),
    };
    final MangaOcrHostJobManager ocrJobs = MangaOcrHostJobManager(
      service: ocrService,
      modelServices: _ocrModelServices,
      jobRoot: paths.mangaOcrJobs,
    );

    // 通用任务（第 1 期：ASR）。任务目录持久化，重启可续。
    final HostJobManager jobs = HostJobManager(
      jobRoot: paths.hostJobs,
      // 对端交来的有声书转录：本机库里已有内容相同（SHA-256）的音频就不必上传。
      inputMatcher: HostInputMatcher(
        candidates: () => hostAudiobookInputCandidates(db),
        // 纯派生缓存放缓存根 `<data_dir>/cache`（与 app 的 appCache 同落点），不进 support 根。
        cache: FileContentHashCache(
          store: File(paths.area(EngineStorageArea.contentHashCache).path),
        ),
      ),
      runners: <HostJobRunner>[
        AsrHostJobRunner(
          serviceFactory: (asr.AsrAudioProfile profile) =>
              createServerAsrTranscriptionService(audioProfile: profile),
          resolveVideoPath: _resolveVideoPath,
        ),
        // 视频日语字幕管线（MOSS / 滑窗识别 + AI 校对 + 导出）。AI 用配置 `ai:` 段那一家
        // （ServerAiSettings 把字幕校对指给它）；管线缓存与 `subgen` 命令共用一个根。
        VideoSubtitleHostJobRunner(
          resolveRecognizer:
              (
                VideoSubtitleSegmenterMode mode,
                MossBackendPreference mossBackend,
                VideoSubtitleLanguage language,
              ) => resolveServerVideoSubtitleRecognizer(
                mode: mode,
                mossBackend: mossBackend,
                language: language,
              ),
          pipelineJobsRoot: videoSubtitleJobsRootUnder(paths.support),
          database: () => db,
          resolveVideoPath: _resolveVideoPath,
          resolveDiscTitlePath: _resolveDiscTitlePath,
          aiSettings: () => ServerAiSettings(() => config.ai),
          mossStatus: (MossBackendPreference backend) =>
              mossProvisionStatus(backend: backend),
        ),
      ],
    );
    await jobs.load();
    _jobs = jobs;

    // 视频刮削：一个进程一套，与 app 的 HomePage 同一装配形状（见 video_scrape_host.dart）。
    final ServerVideoScrape videoScrape = ServerVideoScrape(
      db: db,
      prefs: prefs,
      config: () => config,
      // 刮完下载来的作品 → 给仍缺字幕的分集补字幕（与 app 下载管线同一个钩子）。
      onWorkScraped: subtitleBackfill.onWorkScraped,
    );
    _videoScrape = videoScrape;

    // 代下载（第 2 期）：qBittorrent 配了才起管线；没配也挂接口，能力位如实报 supported=false。
    final ServerDownloadHost downloads = ServerDownloadHost(
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: identity,
      scrape: videoScrape,
      // 字幕语言现读配置（WebUI 改完经 applyConfig 进来，下一个任务的字幕阶段生效）。
      subtitleLanguage: () => config.subtitleLanguage,
      subtitleRegistryFactory: _subtitleRegistryFactory,
      // 远程任务的落盘白名单现读配置：`ctl settings set` 改完下一条命令即生效。
      peerTorrentRoots: () => config.torrentPeerRoots,
      // 内置引擎会话设置现读配置：WebUI 改完经 applyConfig 重铺到常驻会话。
      torrentSession: () => config.torrentSession,
    );
    await downloads.start();
    _downloads = downloads;
    // 下载那一刻没搜到字幕的分集，过几小时再找（与 app 同：随下载管线起）。
    if (downloads.configured) subtitleBackfill.startRetryLoop();

    // AI 助手存档（远端会话 + 操作记录）按保留期清：服务端常驻，起来清一次、之后定时清。
    final ServerAgentHistoryPruner agentHistoryPruner =
        ServerAgentHistoryPruner(db);
    _agentHistoryPruner = agentHistoryPruner;
    await agentHistoryPruner.start();

    // 词典引擎：原生库随包（bin/../lib/libfushidicts_ffi.so）或 FUSHI_DICTS_LIB 指定。它是硬依赖：
    // 加载不了 [ServerDictionaryHost.start] 抛 NativeLibraryUnavailableError，服务端启动失败
    // （先收掉上面已经起来的定时任务，再把错误原样抛给调用方）。
    final ServerDictionaryHost dictionaries =
        _injectedDictionaryHost ??
        ServerDictionaryHost(
          db: db,
          dictionaryResourceRoot: paths.dictionaryResources,
          indexCacheDirectory: paths.area(
            EngineStorageArea.dictionaryFilterCache,
          ),
        );
    try {
      await dictionaries.start();
    } catch (_) {
      await _stopPipelines();
      rethrow;
    }
    _dictionaries = dictionaries;

    // Anki 落地 / 互联制卡共用一份同步客户端会话；卡也可以改发到用户自己电脑上的 Anki
    // （[ServerExternalAnki]）；两样都没有、也没有复习库时制卡路由当没接线。
    final ServerAnkiLanding anki = ServerAnkiLanding(
      prefs: prefs,
      db: db,
      support: paths.support,
      syncData: paths.syncData,
      deviceId: identity.deviceId,
      deviceName: config.deviceName,
    );
    _anki = anki;

    // 复习库：服务端当一台复习设备（远程复习 / 本机目录同步）。没选 profile 时什么都不开。
    final ServerSrs srs = ServerSrs(
      support: paths.support,
      syncData: paths.syncData,
      deviceId: identity.deviceId,
      hostId: identity.deviceId,
      config: () => config.srs,
      // 发出了新段：叫醒客户端 `/api/srs/changes` 长轮询（与 app 当 host 同）。
      onPublished: () => _server?.notifySrsChanged(),
      series: _videoSeries,
      deviceName: () => config.deviceName,
      mayPurge: InterconnectOwnerDeviceStore(db).isSrsPurgePeerToken,
      rwkvHttpClient: _srsRwkvHttpClient,
      migration: _srsMigration ?? const SrsNativeGen4MigrationBackend(),
    );
    _srs = srs;
    final ServerAnkiConnect ankiConnect = ServerAnkiConnect(
      srs: srs,
      config: () => config.ankiConnect,
    );
    _ankiConnect = ankiConnect;

    final ({FushiListenScope scope, String? warning}) listen = parseBindSetting(
      config.bind,
    );
    if (listen.warning != null) {
      engineLog.logDiagnostic('HeadlessHost', listen.warning!);
    }
    // 互联 host 的装配：每个服务 / 钩子都在这里明说（接了 / 不适用 / 未接），新增钩子时这里编不过。
    // 没接的那些就是 docs/agent/server-parity-gaps.md 钩子表的内容（由 `host_assembly_parity_doc_test.dart`
    // 从这份装配生成并守卫）。
    final FushiHostAssembly assembly = FushiHostAssembly(
      library: HostProvided<LibraryHostModules>(libraryService.modules),
      mangaOcrJobs: HostProvided<MangaOcrHostJobManager>(ocrJobs),
      // 截屏识字（Steam Deck 游戏内识字插件）：用默认本地模型，常驻会话空闲 5 分钟关。
      screenOcr: HostProvided<ScreenOcrHost>(
        ScreenOcrHost(
          service: ocrService,
          workDir: paths.area(EngineStorageArea.screenOcr),
        ),
      ),
      hostJobs: HostProvided<HostJobManager>(jobs),
      downloads: HostProvided<InterconnectHostModule>(
        HostDownloadsInterconnectModule(downloads),
      ),
      // 把本机 BT 引擎借给已配对设备当下载后端（桌面端「下载后端 = 互联设备」）。
      torrentEngine: HostProvided<PeerTorrentEngineModuleFactory>(
        HostTorrentEngineInterconnectModule.factoryFor(
          ServerPeerTorrentEngine(downloads),
        ),
      ),
      subscriptions: HostProvided<InterconnectHostModule>(
        HostSubscriptionsInterconnectModule(downloads.subscriptions),
      ),
      // 互联共享音乐库（设计 2026-11-23）：与 app 当 host 同一个引擎实现。服务端自己扫描音乐
      // 是第 3 期（扫描栈搬进引擎 + 随包 native/fushi_music），在那之前曲库为空，客户端照出
      // 这台 host、页面提示还没有音乐来源。
      musicLibrary: HostProvided<EngineMusicLibraryHost>(
        EngineMusicLibraryHost(database: () => db),
      ),
      // 无头服务端的 host 偏好读侧（「允许为对端转码视频」等），与 app 侧同一张
      // `preferences` 表、同一份默认值。
      prefs: HostProvided<PrefStore>(prefs),
      // 「AI 下视频」助手会话：手机把下载执行设备设成服务端时整场在这里跑。没配
      // `ai:` 段时能力位如实报 no_provider（路由照挂，客户端好区分「不懂」与「没配」）。
      // 另有整场「AI 助手」会话（feature `agent`）：工具集是服务端自己描述的 admin
      // 操作，模型同样来自 `ai:` 段，记账与撤销落服务端库。
      assistant: HostProvided<HostAssistantProvider>(
        CompositeHostAssistantProvider(<String, HostAssistantProvider>{
          // 第一个放 AI 下视频：老客户端只认顶层 reason，它取第一个 feature 的。
          kHostAssistantFeatureVideoAcquire: createServerAssistantHost(
            config: () => config,
            prefs: prefs,
            db: db,
            downloads: downloads,
          ),
          kHostAssistantFeatureAgent: createServerAgentAssistantHost(
            config: () => config,
            db: db,
            invoke: () => adminInvoke,
            downloads: () => downloads,
            jobs: () => _jobs,
            dictionaries: () => _dictionaries,
            srs: () => _srs,
            subscriptions: () => subscriptions,
            aiRoute: ServerAiRoute(
              prefs: prefs,
              db: db,
              provider: () => config.ai?.provider(),
            ),
          ),
        }),
      ),
      // 互联查词 / 查词历史 / 词典媒体。
      remoteLookupService: HostProvided<FushiRemoteLookupService>(
        ServerRemoteLookupService(
          dictionaries,
          wordAudio: wordAudio,
          // 运行期现读：WebUI / `ctl settings set` 改完即生效。
          scriptVariantsEnabled: () => config.lookupChineseScriptVariants,
        ),
      ),
      historyService: HostProvided<FushiRemoteHistoryService>(
        ServerRemoteHistoryService(db),
      ),
      dictionaryMediaProvider: HostProvided<HostDictionaryMediaProvider>(
        dictionaries.mediaFile,
      ),
      dictionaryStylesProvider: HostProvided<HostDictionaryStylesProvider>(
        dictionaries.styles,
      ),
      // 浏览器扩展直连服务端：查词弹窗的主题身份 / 尺寸盒 / UI 语言，与 app 的扩展端口同一
      // 契约（弹窗尺寸读写 app 同名偏好键；语言 = 服务端配置的 `language`）。
      extensionPopupAppearance: HostProvided<ExtensionPopupAppearance>(
        PrefExtensionPopupAppearance(prefs, locale: () => outputLanguage),
      ),
      // 互联制卡（/api/mine、/api/mine/forward、/api/duplicate、/api/mine/targets、/api/anki/*）：
      // 落到本机 Anki 同步客户端库（需要随包的 fushi-anki-sync）、用户电脑上的 Anki，或服务端复习库（`srs:` 段选的
      // profile），手机可挑落点；都没配时回 notConfigured。
      miningService: HostProvided<FushiRemoteMiningService>(
        _mining = ServerRemoteMiningService.forHost(
          landing: anki,
          srs: srs,
          srsConfig: () => config.srs,
          dictionaries: dictionaries,
        ),
      ),
      // 游戏串流需要 Windows 桌面 app 与正在跑的游戏：这个功能没装，端点表回 404
      // `not_available`，capabilities 报 `gameStream: false`。
      gameStreamService: const HostNotApplicable<FushiRemoteGameStreamService>(
        '游戏串流要 Windows 桌面 app 与正在跑的游戏',
      ),
      videoRemoteService: const HostNotApplicable<VideoRemoteService>(
        '遥控播放要有一块正在放视频的屏幕',
      ),
      // 本会话 PIN 由 server 生成，经 [FushiPairRequest.pin] 交给 [_approvePairing] 登记。
      onPairRequest: HostProvided<HostPairApproval>(_approvePairing),
      onPairPinGenerated: const HostNotApplicable<HostPairPinSupplier>(
        'PIN 由引擎逐会话生成，经配对请求交给宿主（宿主不存共享单槽）',
      ),
      onPairSessionResolved: HostProvided<HostPairSessionResolved>(
        _clearPendingPairing,
      ),
      // 这里与下面公网地址的 provider 都读 [config] getter：WebUI 改完即生效。
      lanRequiresPinProvider: HostProvided<HostLanRequiresPin>(
        () async => config.lanRequiresPin,
      ),
      // BUG-4390：无头端经回环进来的几乎都是本机反代 / 穿透，不算局域网；
      // 可信代理只影响限速键与展示 IP。
      loopbackPeerIsLan: false,
      trustedProxiesProvider: HostProvided<HostTrustedProxies>(
        () => config.trustedProxies,
      ),
      // BUG-4391：要 PIN 的会话由 [_approvePairing] 自动放行、没人点过，不受会话
      // 上限淘汰保护（否则谁都能刷出一堆占住位置）。
      pinApprovalIsManual: false,
      // 配对落库与凭据源都是运行时的（与 app 当 host 同一份实现）。无头审批不授予「我的设备」，
      // 所以落库只会清掉旧标记、记下指纹，供管理员之后手动标记。
      onPeerPaired: HostProvided<HostPeerPaired>(_runtime.persistPairedPeer),
      pairedPeerTokensProvider: const HostNotApplicable<HostPairedPeerTokens>(
        '走带 peerId 的 pairedPeerCredentialsProvider',
      ),
      pairedPeerCredentialsProvider: HostProvided<HostPairedPeerCredentials>(
        _runtime.loadPairedPeerCredentials,
      ),
      // 地址集：与 LAN 广播同一个设备 id；公网 / 反代地址与 app 同一个偏好键。
      hostId: HostProvided<String>(identity.deviceId),
      publicUrlsProvider: HostProvided<HostPublicUrls>(
        () async => config.publicUrls,
      ),
      // P2P 隧道挂着时带上 `p2p://` 地址（运行时每次现读）。
      extraAddressesProvider: HostProvided<HostExtraAddresses>(
        _runtime.extraAddresses,
      ),
      // 「我的设备」跟随本机 Fushi 账户自动登录（见 leaderboard_link_host.dart）。
      leaderboardLinkHost: HostProvided<InterconnectLeaderboardLinkHost>(
        buildLeaderboardLinkHost(),
      ),
      sourceShareHost: const HostNotYetWired<InterconnectSourceShareHost>(
        '服务端没有可共享的服务器来源（OPDS / AList / Kavita / Subsonic / 媒体服务器）与插件宿主：'
        'docs/specs/2026-11-16-interconnect-source-share.md',
      ),
      pluginRelayHost: const HostNotYetWired<InterconnectPluginRelayHost>(
        '服务端没有音乐插件管理器：docs/specs/2026-11-16-interconnect-source-share.md §5',
      ),
      // 图形字幕（PGS / VobSub / DVB）整轨回传：与 app 当 host 同一份引擎实现（抽轨走
      // 引擎 ffmpeg 后端解析——配置里的 ffmpeg 路径 / `FUSHI_FFMPEG` / PATH），缓存落
      // 服务端自己的临时目录。
      graphicSubtitleTrackExporter: HostProvided<GraphicSubtitleTrackExporter>(
        InterconnectGraphicSubtitleExporter(
          locateExportDirectory: () async =>
              paths.area(EngineStorageArea.graphicSubTracks),
        ).export,
      ),
      // 远程自更新：与 app 当 host 同一个端点。开关是配置 `remote_update`（默认关，
      // 现读）；不是发布包时端点照挂、回 unsupported。
      hostSelfUpdater: HostProvided<HostSelfUpdater>(
        _selfUpdaterFactory(
          isAllowed: () async => config.remoteUpdate,
          onInstalled: () {
            if (!_selfUpdateInstalled.isCompleted) {
              _selfUpdateInstalled.complete();
            }
          },
          beforeInstall: () async => beforeSelfUpdateInstall?.call(),
        ),
      ),
      // 「立即给这个视频补字幕」：与 app 当 host 同一个引擎服务（身份取已落库的刮削
      // 结论，只补缺的，不覆盖已有字幕）。
      videoSubtitleBackfill: HostProvided<VideoSubtitleBackfillRunner>(
        backfillVideoSubtitle,
      ),
      // 「互联主机」AI 提供商：已配对设备用本服务端 `ai:` 段配的提供商（key 不出本机）；
      // 开关是 preferences 表里的 interconnect_ai_relay_enabled（缺省开）。
      aiRelaySettings: HostProvided<HostAiRelaySettings>(
        () => ServerAiSettings(() => config.ai),
      ),
      aiRelayClientFactory: const HostNotApplicable<HostAiRelayClientFactory>(
        '用引擎默认的 AiChatClient',
      ),
      // 复习库：远程复习按客户端点名的 profile 走；已配对设备写进来的复习数据叫醒对应那份同步。
      srsRemoteStoreProvider: HostProvided<HostSrsRemoteStore>(
        () => srs.remoteStore,
      ),
      srsSync2Joined: const HostNotApplicable<HostSrsSync2Joined>(
        '服务端没有「首次 v2 同步确认」这一步：端点 404，客户端按「不报告」处理',
      ),
      onClientWrite: HostProvided<HostClientWrite>(
        (String path) => unawaited(srs.onClientWrite(path)),
      ),
      onClientUpload: HostProvided<HostClientUpload>(_onClientUpload),
      // 限时远程调试（拍板台 Q-VhIhw-1v）是给「用户手里的设备」开的：无头服务端的日志走
      // stderr + 滚动文件，管理员本来就能经 admin API / SSH 看，不开这个口。
      remoteDebug: const HostNotApplicable<RemoteDebugHost>(
        '无头服务端的日志走 stderr + 滚动文件与 admin API，不开限时调试窗',
      ),
      modules: const <InterconnectHostModule>[],
    );
    final FushiSyncServer server = FushiSyncServer(
      syncDataDir: paths.syncData.path,
      port: config.port,
      token: identity.hostToken,
      listenScope: listen.scope,
      host: assembly,
      transport: transport,
      deviceName: config.deviceName,
      internals: FushiHostInternals.production(),
    );
    // 绑端口（之前先清掉同步根下已无人读取的客户端文件箱，BUG-4985）并按配置挂上 P2P 隧道：都在
    // 运行时里，与 app 当 host 同一条路径。P2P 挂不上只留痕（记进 lastError），不算启动失败。
    try {
      await _runtime.start(server);
    } catch (_) {
      // 绑端口失败（端口被占等）：先起的下载管线 / 订阅检查已经在跑，不收回就会
      // 在调用方关库之后撞上已关的连接崩掉进程，把真正的错误（端口被占）吞掉
      // （BUG-2959）。与 [stop] 同一条拆卸路径。
      await _stopPipelines();
      rethrow;
    }
    _loopbackOnly = !server.listensBeyondLoopback;
    final InterconnectP2pNode? node = _p2pPort.runtime.current;
    if (_runtime.p2pAttached && node != null) {
      engineLog.logDiagnostic('HeadlessHost', 'p2p node ${node.nodeId}');
    }

    anki.start();
    await srs.start();
    await ankiConnect.apply();

    _advertiser = LanAdvertiser(
      deviceName: config.deviceName,
      deviceId: identity.deviceId,
      port: server.port,
      tlsEnabled: securityContext != null,
    );
    await _advertiser!.start();
    engineLog.logDiagnostic(
      'HeadlessHost',
      'listening on ${server.boundAddress?.address}:${server.port} '
          '(${securityContext != null ? 'https' : 'http'}, device=${config.deviceName})',
    );
  }

  // ── P2P 隧道 ──────────────────────────────────────────────────────────
  //
  // 配置 `p2p: true` 时：起 iroh 端点、开信任区监听口、把 `p2p://<nodeId>` 加进地址集。挂载 /
  // 卸载 / 换中继都在运行时的串行队列里对账（[InterconnectHostRuntime.reconcileP2p]）；只监听
  // 本机时运行时不开隧道（地址集为空、对外不可达，开隧道等于给公网单开一扇门）。失败只留痕，
  // 不影响互联本身。

  /// 运行中改配置（WebUI）：内存配置换新，「远程可达」三项即时生效——公网地址
  /// 由 provider 实时读；P2P 开关与中继变更在正在跑的 host 上挂载 / 卸载 / 重建
  /// 端点。返回时本次变更引起的 P2P 动作（以及排在它之前的）都已落地。
  Future<void> applyConfig(ServerConfig next) async {
    final ServerConfig prev = _config;
    _config = next;
    // 内置 BT 引擎的会话设置（上传开关 / 限速 / 活跃名额…）保存即重铺到常驻
    // 会话（BUG-5160）。与互联 host 是否在跑无关，放在下面的早退之前。
    if (prev.torrentSession != next.torrentSession) {
      _downloads?.applyTorrentSessionSettings();
    }
    final FushiSyncServer? server = _server;
    if (server == null) return;
    // 复习库选的 profile 变了：新加的打开、去掉的关掉（不重启）。
    if (!identical(prev.srs, next.srs)) await _srs?.applyConfig();
    // AnkiConnect 开关 / 端口 / key 变了：起停或换端口，不重启。
    if (!identical(prev.ankiConnect, next.ankiConnect) ||
        !identical(prev.srs, next.srs)) {
      await _ankiConnect?.apply();
    }
    final bool relaysChanged = !_sameStrings(prev.p2pRelays, next.p2pRelays);
    if (prev.p2p == next.p2p && !relaysChanged) return;
    // 换中继 = 先整个卸下（关旧端点）再按新中继挂上，与 app 的 setP2pRelayUrls 同一个入口。
    if (relaysChanged) {
      await _runtime.restartP2pEndpoint();
    } else {
      await _runtime.reconcileP2p();
    }
  }

  static bool _sameStrings(List<String> a, List<String> b) =>
      a.length == b.length &&
      Iterable<int>.generate(a.length).every((int i) => a[i] == b[i]);

  /// 给 WebUI / admin API 的 P2P 状态。未生效时 `reason` 说明原因：
  /// `disabled`（没开）/ `host_stopped` / `loopback_bind`（只监听本机）/
  /// `start_failed`（见 `lastError` 与日志；libfushi_p2p 加载不了也在这里，`lastError`
  /// 带库名与试过的路径）。
  Map<String, Object?> p2pStatus() {
    final InterconnectP2pNode? node = _p2pPort.runtime.current;
    final bool active = _runtime.p2pAttached && node != null;
    // 拨号提示（home relay / 直连地址）从地址集里的 `p2p://` 反解，与对端看到的一致。
    final String? p2pUrl = active
        ? _runtime
              .extraAddresses()
              .map((InterconnectHostAddress a) => a.url)
              .firstOrNull
        : null;
    final ({
      String nodeId,
      bool tls,
      String? relayUrl,
      List<String> directAddrs,
    })?
    hints = p2pUrl == null ? null : parseInterconnectP2pUrl(p2pUrl);
    return <String, Object?>{
      'enabled': config.p2p,
      'active': active,
      'nodeId': node?.nodeId,
      'address': p2pUrl,
      'relayUrl': hints?.relayUrl,
      'directAddrs': hints?.directAddrs ?? const <String>[],
      'reason': active ? null : _p2pInactiveReason(),
      'lastError': _runtime.p2pLastError,
    };
  }

  String _p2pInactiveReason() {
    if (!config.p2p) return 'disabled';
    if (_server == null) return 'host_stopped';
    if (_loopbackOnly) return 'loopback_bind';
    return 'start_failed';
  }

  Future<void> stop() async {
    final ServerAnkiLanding? anki = _anki;
    _anki = null;
    await anki?.stop();
    final LanAdvertiser? adv = _advertiser;
    _advertiser = null;
    await adv?.stop();
    // 隧道排在所有在飞的 P2P 动作之后卸下（之前的挂载先落地、再被这次拆掉），然后关 server。
    await _runtime.stop();
    final ServerAnkiConnect? ankiConnect = _ankiConnect;
    _ankiConnect = null;
    await ankiConnect?.stop();
    final ServerSrs? srs = _srs;
    _srs = null;
    await srs?.stop();
    await _videoSeries.dispose();
    await _stopPipelines();
    await pairingEvents.close();
  }

  /// 停下载管线（含订阅检查，等在途的一轮落地）再关刮削：正常停机与启动半途失败
  /// 共用。
  Future<void> _stopPipelines() async {
    await subtitleBackfill.stop();
    _agentHistoryPruner?.stop();
    _agentHistoryPruner = null;
    final ServerDownloadHost? downloads = _downloads;
    _downloads = null;
    await downloads?.stop();
    // 下载管线借用它，管线停了再关。
    _videoScrape?.close();
    _videoScrape = null;
    // 引擎持有词典文件映射：停机释放（与 app 切数据根同一个出口）。启动半途失败
    // 也走这里——词典引擎在绑端口之前就装好了。
    if (_dictionaries case final ServerDictionaryHost dictionaries) {
      // 启动期补写还在维护 isolate 里读写词典目录时不释放引擎。
      await dictionaries.backfillsDone;
      await FushiDicts.disposeInstance();
    }
    _dictionaries = null;
  }

  // ── 配对回调 ──────────────────────────────────────────────────────────

  /// 无头进程没有「允许/拒绝」按钮：要 PIN 的会话，PIN 本身就是人因（谁能读到
  /// 服务端日志/WebUI 上的 PIN 谁才配得上）；免 PIN 会话只在配置显式关掉
  /// `lan_requires_pin` 时放行。
  Future<bool> _approvePairing(FushiPairRequest request) async {
    if (request.pinRequired) {
      final String? pin = request.pin;
      final String? sessionId = request.sessionId;
      if (pin != null && sessionId != null) {
        _registerPendingPairing(
          PendingPairing(
            sessionId: sessionId,
            pin: pin,
            deviceName: request.deviceName,
            remoteAddress: request.remoteAddress,
            createdAt: DateTime.now(),
          ),
        );
      }
      return true;
    }
    return !config.lanRequiresPin;
  }

  /// 登记一条待输入 PIN：按会话各占一条（并发请求互不覆盖），满了丢最旧。
  void _registerPendingPairing(PendingPairing pending) {
    _pendingPairings.remove(pending.sessionId);
    while (_pendingPairings.length >= _maxPendingPairings) {
      _pendingPairings.remove(_pendingPairings.keys.first);
    }
    _pendingPairings[pending.sessionId] = pending;
    // PIN 是敏感值，但它的存在意义就是给操作服务端的人读：打到 stdout（日志文件
    // 也记，与 app 在屏幕上显示同级）。
    stdout.writeln(
      '[pair] ${pending.deviceName ?? 'unknown device'} '
      '(${pending.remoteAddress ?? '?'}) requests pairing — PIN: ${pending.pin}',
    );
    if (!pairingEvents.isClosed) pairingEvents.add(pending);
  }

  /// server 通知某个会话已 confirm / 过期：只删它那一条。表空推 null，否则推最新一条。
  void _clearPendingPairing(String sessionId) {
    if (_pendingPairings.remove(sessionId) == null) return;
    if (pairingEvents.isClosed) return;
    pairingEvents.add(pendingPairing);
  }

  /// 已配对设备写成功一个文件：复习段按对端名给那台设备补名字。
  void _onClientUpload(String relativePath, String? peerToken) {
    final ServerSrs? srs = _srs;
    if (srs == null || peerToken == null) return;
    // 只有某台设备自己的段才补名字；书 / 视频等别的写入不查对端表。
    if (srsHostUploadedSegmentDevice(relativePath) == null) return;
    unawaited(() async {
      try {
        await srs.onClientUpload(
          relativePath,
          await _runtime.peerDeviceNameForToken(peerToken),
        );
      } catch (e, stack) {
        // 只是补个显示名：失败记日志，不影响那次写入。
        engineLog.log('HeadlessHost.srsDeviceHint', e, stack);
      }
    }());
  }

  /// 补字幕（单视频 / 刮削后 / 下载后缺字幕重试）的装配，见 server_subtitle_backfill.dart。
  late final ServerSubtitleBackfill subtitleBackfill = ServerSubtitleBackfill(
    db: db,
    prefs: prefs,
    config: () => config,
    registryFactory: _subtitleRegistryFactory,
  );

  /// 给库里一个视频补一条字幕（互联 `POST /api/library/videos/<id>/subtitle/backfill`）。
  /// 视频不存在返回 null（路由 404）；一家字幕来源都没配时回 `unavailable`。
  Future<VideoSubtitleBackfillReport?> backfillVideoSubtitle(
    String videoId, {
    String? language,
  }) => subtitleBackfill.backfillVideo(videoId, language: language);

  /// 「跟随已配对设备自动登录」的 host 侧装配（[start] 用；测试也直接拿它挂到自建的 TLS
  /// [FushiSyncServer] 上）。总闸现读 [config]，账户每次请求现读激活 Profile 的账户文件。
  ServerLeaderboardLinkHost buildLeaderboardLinkHost() =>
      ServerLeaderboardLinkHost(
        db: db,
        supportRoot: paths.support,
        enabled: () => config.leaderboardLink,
      );

  /// `asr` / `video_subtitle` 任务的 `videoId`（+ 播放列表集下标 [episodeIndex]）→
  /// host 库里那一集的视频文件；按集取文件与播放端点同一判据（[videoBookEpisodePath]）。
  Future<String?> _resolveVideoPath(
    String videoId, {
    int episodeIndex = 0,
  }) async {
    final VideoBookRow? row = await VideoBookRepository(
      db,
    ).getByBookUid(videoId);
    if (row == null) return null;
    final String? path = videoBookEpisodePath(
      videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
      playlistJson: row.playlistJson,
      episodeIndex: episodeIndex,
    );
    if (path == null) return null;
    return await hasLocalMediaFile(path) ? path : null;
  }

  /// host 库里那一行所在蓝光盘上的另一条 title（远端原盘会话里库中没有行的 title）；
  /// 判据是 [videoBookDiscTitlePath]，与 app 当 host 同一份。
  Future<String?> _resolveDiscTitlePath(
    String videoId,
    String discTitle,
  ) async {
    final VideoBookRow? row = await VideoBookRepository(
      db,
    ).getByBookUid(videoId);
    if (row == null) return null;
    final String? path = videoBookDiscTitlePath(
      videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
      discTitle: discTitle,
    );
    if (path == null) return null;
    return await hasLocalMediaFile(path) ? path : null;
  }

  // ── 库服务 ────────────────────────────────────────────────────────────

  /// 本地音频库登记（BUG-2815）：库副本落 `<support>/local_audio/local_audio_<n>.db`、
  /// 登记落 `local_audio_dbs` 偏好——与 app 的 `LocalAudioManager` 同目录同键。存、列、导出、
  /// 删之外，[wordAudio] 也从这里查发音。
  late final LocalAudioLibraryStore localAudio = LocalAudioLibraryStore(
    db: db,
    prefs: prefs,
    databaseDirectory: paths.localAudioLibraries,
  );

  /// 单词发音（本地音频库 + 管理员配的在线来源）。
  late final ServerWordAudio wordAudio = ServerWordAudio(
    prefs: prefs,
    libraries: () => localAudio.entries,
  );

  /// 互联推送与 WebUI 共用的那一个库服务实例：删词典等改动都经它的库锁与引擎重载。
  late final LocalLibraryHostService libraryService = buildLibraryService();

  /// 在库互斥锁里跑 [body]，与互联推送的导入 / 删除串行（WebUI 改词典用）。
  Future<void> runLibraryExclusive(Future<void> Function() body) =>
      _mutex.run(body);

  /// 互联 host 的库服务装配（[start] 用；测试也直接拿它挂到自建的 TLS
  /// [FushiSyncServer] 上驱动端点，免得起整套下载 / ASR / 局域网广播）。
  LocalLibraryHostService buildLibraryService() => LocalLibraryHostService(
    database: () => db,
    dictionaryResourceRoot: paths.dictionaryResources,
    // 导入 / 删除词典后按 DB 重载引擎（没装引擎时是空操作，只改 DB 与目录）。
    refreshDictionaryCache: () async => _dictionaries?.refresh(),
    runExclusive: _mutex.run,
    runSyncStateExclusive: _syncStateMutex.run,
    importBookFromFile: (File bookFile, {String? title}) async {
      final String resolvedTitle = (title != null && title.isNotEmpty)
          ? title
          : p.basenameWithoutExtension(bookFile.path);
      if (await isMangaPackage(bookFile)) {
        return importMangaPackageFile(
          db: db,
          file: bookFile,
          title: resolvedTitle,
        );
      }
      return EpubImporter.importFromPath(
        db: db,
        filePath: bookFile.path,
        fileName: '$resolvedTitle.epub',
      );
    },
    localAudioStagingDir: paths.temp,
    // 以前三件都没接：清单恒空、推送传完才抛 UnsupportedError（BUG-2815）。现在是 required。
    localAudioEntries: () => localAudio.entries,
    onLocalAudioImported: localAudio.importPackage,
    removeLocalAudioEntry: localAudio.remove,
    audioDatabaseRoot: paths.area(EngineStorageArea.audiobooks),
    // 自动挑字幕的目标语言：配置 `subtitle_language`（空 = 自动）> 每个视频自己的语言链
    // > 偏好 `default_content_language`（与下载 / 补字幕同一份默认内容语言）。
    videoSubtitleExplicitLanguage: () => config.subtitleLanguage,
    videoDefaultContentLanguage: () =>
        serverDefaultContentLanguage(prefs) ?? '',
    // 客户端经互联发起的重刮 / 手动指定身份 / 分集排序：以前这里没接，
    // 这些请求在服务端恒返回空结果或 notPlanned。
    scrapeController: () async => _videoScrape?.controller,
    videoCoversDirectory: VideoStorage.coversDir,
    uploadedVideoRoot: paths.area(EngineStorageArea.remoteVideos),
    videoCoverExtractor:
        ({required String videoPath, required String bookUid}) =>
            extractVideoCover(videoPath: videoPath, bookUid: bookUid),
    hostDependencies: LibraryHostDependencies(
      // 推来的 PDF 原件：与 app 同一份引擎导入（PDFium 经 `pdfium` 钩子由 initServerPdfium 加载）。
      pdfBookImporter: HostProvided<LibraryPdfBookImporter>(
        (File pdfFile, String title) =>
            PdfImporter.importPushed(db, pdfFile, title),
      ),
      bookDiskCleanup: const HostNotApplicable<LibraryBookDiskCleanup>(
        '服务端的有声书按引用入库、没有 override 封面与 MediaSource 缓存：删书只删 DB 行',
      ),
      dictionaryDeletedCleanup:
          const HostNotApplicable<LibraryDictionaryDeletedCleanup>(
            '服务端不跑词典自带脚本（没有弹窗沙箱与 dictStorage 桥），词典没有 DB 行与资源目录以外的附属数据',
          ),
      onlineMangaReader: HostNotApplicable<OnlineMangaHostReader>(
        '服务端没有在线漫画源运行时：只供已下载的章',
      ),
      onlineLibraryParticipant: HostNotApplicable<OnlineLibraryParticipant>(
        '服务端自己没有在线书架：只当信箱，替各设备转存清单',
      ),
    ),
    // 互联「配置文件」搬运：服务端只寄存、不 apply（见 ServerProfileHub）。开关每次
    // 现读配置（`profile_transfer`，默认关），WebUI 改完即生效；关着时端点回 403。
    isProfileTransferEnabled: () async => config.profileTransfer,
    exportActiveProfileJson: profiles.exportShared,
    importProfileJson: profiles.importJson,
    // 书名覆盖：服务端没有 MediaSource 内存缓存，只写 DB（LWW 判据同 app）。
    adoptOverrideTitle:
        ({
          required String bookKey,
          required String title,
          required int updatedAt,
        }) => adoptOverrideTitleInDb(
          db,
          bookKey: bookKey,
          title: title,
          updatedAt: updatedAt,
        ),
  );
}

/// 无头端的 P2P 端点操作口：端点由本进程独占（没有 client 侧选路要用它），隧道卸下就关掉。
final class _ServerP2pHostPort implements InterconnectP2pHostPort {
  _ServerP2pHostPort(this.runtime);

  final InterconnectP2pRuntime runtime;

  @override
  Future<bool> ensure() async => (await runtime.ensure()) != null;

  @override
  void hostListen(int port) => runtime.current?.hostListen(port);

  @override
  void hostStop() => runtime.current?.hostStop();

  // 查当前端点而不是捕获某一个：换中继会重建端点。
  @override
  String? hostPeer(int remotePort) => runtime.current?.hostPeer(remotePort);

  @override
  List<InterconnectHostAddress> hostAddresses({required bool tls}) =>
      runtime.hostAddresses(tls: tls);

  @override
  Future<void> restart() => runtime.restart();

  @override
  Future<void> release() => runtime.dispose();
}
