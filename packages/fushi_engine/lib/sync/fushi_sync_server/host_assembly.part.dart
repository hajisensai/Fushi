part of '../fushi_sync_server.dart';

/// 互联 host 的装配（架构重构 A4，审计 host-assembly-nullable-hooks）。
///
/// 以前 [FushiSyncServer] 有十几个可空构造参数，外加二十多个构造之后才用级联赋值的可写字段：`null` 同时
/// 表示「这一侧不适用」「还没接」「忘了」，app（`FushiServerController`）与无头服务端（`headless_host.dart`）
/// 两份装配清单只能靠人对齐，漏一个没人知道（BUG-2815、BUG-5160）。现在装配是一个不可变对象：每个钩子
/// 都是 required 的 [HostSlot]，装配方必须明说「接了 / 不适用 / 未接」，新增钩子时两处装配都编不过；服务器
/// 起来之后钩子不可再改。没接的槽位由 [FushiHostAssembly.slots] 列出，`docs/agent/server-parity-gaps.md`
/// 的钩子表从它生成。
/// 词典媒体字节：可以异步（app 的词典引擎在自己的 isolate 里，字节是一条命令的回信）。
typedef HostDictionaryMediaProvider =
    FutureOr<Uint8List?> Function(String dictionary, String path);
typedef HostDictionaryStylesProvider = Map<String, String> Function();
typedef HostPairApproval = Future<bool> Function(FushiPairRequest request);
typedef HostPairPinSupplier = String Function(FushiPairSession session);
typedef HostLanRequiresPin = Future<bool> Function();
typedef HostTrustedProxies = List<String> Function();
typedef HostPairSessionResolved = void Function(String sessionId);
typedef HostPeerPaired =
    Future<void> Function(FushiPairedPeerRegistration registration);
typedef HostPairedPeerTokens = Future<Set<String>> Function();
typedef HostPairedPeerCredentials = Future<Map<String, String>> Function();
typedef HostClientWrite = void Function(String relativePath);
typedef HostClientUpload =
    void Function(String relativePath, String? peerToken);
typedef HostSrsSync2Joined = bool Function();
typedef HostSrsRemoteStore = SrsRemoteStoreService? Function();
typedef HostAiRelaySettings = AiSettingsSource Function();
typedef HostAiRelayClientFactory = AiCancellableClientFactory;
typedef HostPublicUrls = Future<List<String>> Function();
typedef HostExtraAddresses = List<InterconnectHostAddress> Function();

@hostAssembly
final class FushiHostAssembly {
  const FushiHostAssembly({
    required this.remoteLookupService,
    required this.miningService,
    required this.historyService,
    required this.library,
    required this.mangaOcrJobs,
    required this.screenOcr,
    required this.hostJobs,
    required this.subscriptions,
    required this.downloads,
    required this.torrentEngine,
    required this.assistant,
    required this.musicLibrary,
    required this.gameStreamService,
    required this.videoRemoteService,
    required this.prefs,
    required this.dictionaryMediaProvider,
    required this.dictionaryStylesProvider,
    required this.extensionPopupAppearance,
    required this.onPairRequest,
    required this.onPairPinGenerated,
    required this.lanRequiresPinProvider,
    required this.trustedProxiesProvider,
    required this.onPairSessionResolved,
    required this.onPeerPaired,
    required this.pairedPeerTokensProvider,
    required this.pairedPeerCredentialsProvider,
    required this.onClientWrite,
    required this.onClientUpload,
    required this.srsSync2Joined,
    required this.srsRemoteStoreProvider,
    required this.leaderboardLinkHost,
    required this.sourceShareHost,
    required this.pluginRelayHost,
    required this.aiRelaySettings,
    required this.aiRelayClientFactory,
    required this.hostId,
    required this.videoSubtitleBackfill,
    required this.graphicSubtitleTrackExporter,
    required this.hostSelfUpdater,
    required this.remoteDebug,
    required this.publicUrlsProvider,
    required this.extraAddressesProvider,
    required this.loopbackPeerIsLan,
    required this.pinApprovalIsManual,
    required this.modules,
  });

  /// 查词（`/api/lookup/*`）。
  final HostSlot<FushiRemoteLookupService> remoteLookupService;

  /// 远程制卡。
  final HostSlot<FushiRemoteMiningService> miningService;

  /// 查词历史。
  final HostSlot<FushiRemoteHistoryService> historyService;

  /// 库服务与它的功能模块表（[LibraryHostModules]）。
  final HostSlot<LibraryHostModules> library;

  /// 漫画远程 OCR 任务。
  final HostSlot<MangaOcrHostJobManager> mangaOcrJobs;

  /// 截屏识字。
  final HostSlot<ScreenOcrHost> screenOcr;

  /// 通用任务。
  final HostSlot<HostJobManager> hostJobs;

  /// 订阅。
  final HostSlot<InterconnectHostModule> subscriptions;

  /// 代下载。
  final HostSlot<InterconnectHostModule> downloads;

  /// BT 引擎后端。
  final HostSlot<PeerTorrentEngineModuleFactory> torrentEngine;

  /// 助手。
  final HostSlot<HostAssistantProvider> assistant;

  /// 音乐库。
  final HostSlot<EngineMusicLibraryHost> musicLibrary;

  /// 游戏串流（主机本地点了「开始串流」才有）。
  final HostSlot<FushiRemoteGameStreamService> gameStreamService;

  /// 视频遥控。
  final HostSlot<VideoRemoteService> videoRemoteService;

  /// 引擎按请求实时读的 host 偏好。
  final HostSlot<PrefStore> prefs;

  /// 词典内嵌媒体字节（gaiji / 声调 SVG）。
  final HostSlot<HostDictionaryMediaProvider> dictionaryMediaProvider;

  /// 本机词典样式（对端弹窗渲染本机查词结果用）。
  final HostSlot<HostDictionaryStylesProvider> dictionaryStylesProvider;

  /// 浏览器扩展直连本 host 时的弹窗外观：查词响应的 `theme` / `appLocale`、
  /// `/api/extension/status` 的 `locale`、`POST /api/extension/popup-size`。没接时这些字段
  /// 省略、端点 404（扩展退回 CSS 兜底）。
  final HostSlot<ExtensionPopupAppearance> extensionPopupAppearance;

  /// 交互式配对审批；没接时每个配对请求都被拒。
  final HostSlot<HostPairApproval> onPairRequest;

  /// 本会话 PIN 的供给器；没接时 server 自己生成。
  final HostSlot<HostPairPinSupplier> onPairPinGenerated;

  /// 「LAN 自动发现也要 PIN」偏好；没接 = 自家免 PIN。
  final HostSlot<HostLanRequiresPin> lanRequiresPinProvider;

  /// 可信反代地址（BUG-4390），每请求现读。
  final HostSlot<HostTrustedProxies> trustedProxiesProvider;

  /// 对端提交 confirm 后收起常驻 PIN 弹窗。
  final HostSlot<HostPairSessionResolved> onPairSessionResolved;

  /// confirm 成功后把 per-peer 凭据落库；没接时回退派发共享 token。
  final HostSlot<HostPeerPaired> onPeerPaired;

  /// 未吊销的 per-peer token 集合（不带 peerId 的旧供给口）。
  final HostSlot<HostPairedPeerTokens> pairedPeerTokensProvider;

  /// 未吊销的已配对设备凭据（peerId → token，BUG-4393）。
  final HostSlot<HostPairedPeerCredentials> pairedPeerCredentialsProvider;

  /// 对端经 WebDAV 写 / 删同步目录后回调。
  final HostSlot<HostClientWrite> onClientWrite;

  /// 对端经 WebDAV 写入后回调，带写入方设备 token。
  final HostSlot<HostClientUpload> onClientUpload;

  /// host 自己是否已加入复习同步 v2（BUG-4320），每请求现读。
  final HostSlot<HostSrsSync2Joined> srsSync2Joined;

  /// 远程复习库，每请求现取（复习模块关着时回 null）。
  final HostSlot<HostSrsRemoteStore> srsRemoteStoreProvider;

  /// 已配对设备跟随本机账户自动登录。
  final HostSlot<InterconnectLeaderboardLinkHost> leaderboardLinkHost;

  /// 来源共享。
  final HostSlot<InterconnectSourceShareHost> sourceShareHost;

  /// 插件中继。
  final HostSlot<InterconnectPluginRelayHost> pluginRelayHost;

  /// 「互联主机」AI 提供商的本机设置，每请求现取。
  final HostSlot<HostAiRelaySettings> aiRelaySettings;

  /// AI 中继执行补全用的客户端；没给 = 默认 [AiChatClient]。
  final HostSlot<HostAiRelayClientFactory> aiRelayClientFactory;

  /// 本 host 的稳定设备 id（与 LAN 广播 TXT `id=` 同值）。
  final HostSlot<String> hostId;

  /// 「立即给这个视频补字幕」。
  final HostSlot<VideoSubtitleBackfillRunner> videoSubtitleBackfill;

  /// 图形字幕整轨回传的抽取实现。
  final HostSlot<GraphicSubtitleTrackExporter> graphicSubtitleTrackExporter;

  /// 远程更新本机。
  final HostSlot<HostSelfUpdater> hostSelfUpdater;

  /// 限时远程调试（拍板台 Q-VhIhw-1v）：本机调试窗口、日志源与 client 推送收件箱。
  final HostSlot<RemoteDebugHost> remoteDebug;

  /// 用户填的公网 / 反代 / DDNS 地址，每次实时读。
  final HostSlot<HostPublicUrls> publicUrlsProvider;

  /// 网卡之外的附加地址（P2P 节点等），每次实时读。
  final HostSlot<HostExtraAddresses> extraAddressesProvider;

  /// BUG-4390：回环 TCP 对端（127/8、::1）是否算局域网来源。app 是（同机多实例 / 本机联调）；无头端
  /// 不是——经回环进来的几乎都是本机反代 / 穿透，把它当 LAN 会让公网请求免 PIN。
  final bool loopbackPeerIsLan;

  /// BUG-4391：pinRequired 会话的 [onPairRequest] 批准是不是人点的。app 是（弹审批框），无头端不是
  /// （自动放行、PIN 本身就是人因）。人工批准过的会话不会被会话上限淘汰。
  final bool pinApprovalIsManual;

  /// 宿主另外带进来的互联模块（服务器自带的与各槽位对应的模块之外）。
  final List<InterconnectHostModule> modules;

  /// 全部可以不给的槽位（钩子表与守卫用；库服务装了时连同它的模块表一起列）。字段与这里一一对应，
  /// 守卫见 `fushi_host_assembly_test.dart`。
  List<HostSlotEntry> get slots => <HostSlotEntry>[
    HostSlotEntry('remoteLookupService', remoteLookupService),
    HostSlotEntry('miningService', miningService),
    HostSlotEntry('historyService', historyService),
    HostSlotEntry('library', library),
    ...?library.valueOrNull?.slots,
    HostSlotEntry('mangaOcrJobs', mangaOcrJobs),
    HostSlotEntry('screenOcr', screenOcr),
    HostSlotEntry('hostJobs', hostJobs),
    HostSlotEntry('subscriptions', subscriptions),
    HostSlotEntry('downloads', downloads),
    HostSlotEntry('torrentEngine', torrentEngine),
    HostSlotEntry('assistant', assistant),
    HostSlotEntry('musicLibrary', musicLibrary),
    HostSlotEntry('gameStreamService', gameStreamService),
    HostSlotEntry('videoRemoteService', videoRemoteService),
    HostSlotEntry('prefs', prefs),
    HostSlotEntry('dictionaryMediaProvider', dictionaryMediaProvider),
    HostSlotEntry('dictionaryStylesProvider', dictionaryStylesProvider),
    HostSlotEntry('extensionPopupAppearance', extensionPopupAppearance),
    HostSlotEntry('onPairRequest', onPairRequest),
    HostSlotEntry('onPairPinGenerated', onPairPinGenerated),
    HostSlotEntry('lanRequiresPinProvider', lanRequiresPinProvider),
    HostSlotEntry('trustedProxiesProvider', trustedProxiesProvider),
    HostSlotEntry('onPairSessionResolved', onPairSessionResolved),
    HostSlotEntry('onPeerPaired', onPeerPaired),
    HostSlotEntry('pairedPeerTokensProvider', pairedPeerTokensProvider),
    HostSlotEntry(
      'pairedPeerCredentialsProvider',
      pairedPeerCredentialsProvider,
    ),
    HostSlotEntry('onClientWrite', onClientWrite),
    HostSlotEntry('onClientUpload', onClientUpload),
    HostSlotEntry('srsSync2Joined', srsSync2Joined),
    HostSlotEntry('srsRemoteStoreProvider', srsRemoteStoreProvider),
    HostSlotEntry('leaderboardLinkHost', leaderboardLinkHost),
    HostSlotEntry('sourceShareHost', sourceShareHost),
    HostSlotEntry('pluginRelayHost', pluginRelayHost),
    HostSlotEntry('aiRelaySettings', aiRelaySettings),
    HostSlotEntry('aiRelayClientFactory', aiRelayClientFactory),
    HostSlotEntry('hostId', hostId),
    HostSlotEntry('videoSubtitleBackfill', videoSubtitleBackfill),
    HostSlotEntry('graphicSubtitleTrackExporter', graphicSubtitleTrackExporter),
    HostSlotEntry('hostSelfUpdater', hostSelfUpdater),
    HostSlotEntry('remoteDebug', remoteDebug),
    HostSlotEntry('publicUrlsProvider', publicUrlsProvider),
    HostSlotEntry('extraAddressesProvider', extraAddressesProvider),
  ];
}
