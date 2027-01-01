part of '../fushi_sync_server.dart';

/// 互联 host 的端点表（架构重构 A1）：服务器本体自带的每类功能各是一个 [InterconnectHostModule]，与经构造参数
/// 注入的模块排进同一张 [InterconnectModuleTable]。鉴权豁免、分发、`/api/capabilities` 都只读这张表；
/// `_handleRequest` 里不再有路径分支，表里没有的路径才落进 WebDAV 文件树。
///
/// **模块顺序就是 `/api/capabilities` 的顶层键序**（`interconnect_host_surface_test.dart` 逐字节钉住）。
/// 新功能：写一个模块（或在这里加一项），能力位、免 Basic 与否、方法集都在它自己的声明里，不再改别处。
///
/// 「这台 host 装没装某个功能、要不要 TLS」每个功能只声明一次（[InterconnectFeature]，见 `_hostModules`
/// 开头那一组）：路由的门、能力位、同一功能的取流票路由都引用它；没装由表回 404 `not_available`，
/// handler 收到的功能对象恒非空，不再自己判。
final class _HostModule extends InterconnectHostModule {
  _HostModule(
    this.name, {
    this.routes = const <InterconnectRoute<Object?>>[],
    this.capabilities = const <InterconnectCapability>[],
  });

  @override
  final String name;

  @override
  final List<InterconnectRoute<Object?>> routes;

  @override
  final List<InterconnectCapability> capabilities;
}

/// `liveLibrary` 能力分组：成员即线上键序，取自唯一登记处 [HostCapability]（`kinds/host_capability.dart`），
/// 每个成员由下面恰好一个库模块提供。
final InterconnectCapabilityGroup _kLiveLibraryGroup =
    InterconnectCapabilityGroup(kHostCapabilityGroup, HostCapability.wireKeys);

/// 同步种类在 host 上的专属端点：路径与能力位都取自种类登记表（`kinds/sync_kind.dart`，client 的同步
/// 编排读的是同一张表）。
SyncLiveEndpoint _syncEndpoint(SyncKindId kind) =>
    syncKindOf(kind).liveEndpoint!;

InterconnectPath _syncPath(SyncKindId kind) =>
    InterconnectPath.exact(_syncEndpoint(kind).path);

/// 这个种类的能力位（登记表里声明了能力位的种类才能调）。
List<String> _syncCapability(SyncKindId kind) => <String>[
  _syncEndpoint(kind).capability!.wireKey,
];

/// 只回 `true` 或「缺键」的能力位（老 client 以缺键判不支持）。
Object? _trueOrAbsent(bool on) => on ? true : null;

/// 普通端点：任一有效 Basic 凭据，handler 用不到「是谁」。
InterconnectRoute<InterconnectCaller> _route(
  InterconnectPath path,
  Future<shelf.Response> Function(InterconnectRequest request) handler, {
  Set<String>? methods,
}) => InterconnectRoute<InterconnectCaller>(
  path,
  methods: methods,
  gate: InterconnectGate.credential(),
  handler: (InterconnectRequest r, InterconnectCaller _) => handler(r),
);

/// 带门的端点：[gate] 写明准入条件，[handler] 收门产出的凭证。返回类型不带 [C]：凭证类型只由 [gate]
/// 定，不让列表字面量的上下文类型把它推成 `Object?`。
InterconnectRoute<Object?> _gated<C>(
  InterconnectPath path,
  InterconnectGate<C> gate,
  InterconnectHandler<C> handler, {
  Set<String>? methods,
}) =>
    InterconnectRoute<C>(path, methods: methods, gate: gate, handler: handler);

/// 属于某个功能的端点：没装由表回 404，[handler] 收门产出的凭证与表取好的功能对象。
InterconnectRoute<Object?> _on<C, H extends Object>(
  InterconnectPath path,
  InterconnectFeature<H> feature,
  InterconnectGate<C> gate,
  InterconnectFeatureHandler<C, H> handler, {
  Set<String>? methods,
}) => InterconnectRoute.on<C, H>(
  path,
  methods: methods,
  feature: feature,
  gate: gate,
  handler: handler,
);

/// 属于某个功能的普通端点：任一有效 Basic 凭据，handler 用不到「是谁」。
InterconnectRoute<Object?> _of<H extends Object>(
  InterconnectPath path,
  InterconnectFeature<H> feature,
  Future<shelf.Response> Function(InterconnectRequest request, H host)
  handler, {
  Set<String>? methods,
}) => _on<InterconnectCaller, H>(
  path,
  feature,
  InterconnectGate.credential(),
  (InterconnectRequest r, InterconnectCaller _, H host) => handler(r, host),
  methods: methods,
);

InterconnectRoute<InterconnectCaller> _otherMethods(InterconnectPath path) =>
    InterconnectRoute.otherMethods(path);

InterconnectCapability _live(String key, FutureOr<Object?> Function() value) =>
    InterconnectCapability.member(_kLiveLibraryGroup, key, value);

/// 从功能声明派生的 `liveLibrary` 能力位（[keys] 同有同无；要 TLS 的功能明文下不声明）。
InterconnectCapability _liveFeature(
  List<String> keys,
  InterconnectFeature<Object> feature,
) => InterconnectCapability.feature(keys, feature, group: _kLiveLibraryGroup);

/// 图形字幕整轨回传要的两样：反查视频文件的库服务，与装配方注入的抽取实现。
typedef _GraphicSubtitleTrackHost = ({
  FushiLibraryHostService library,
  GraphicSubtitleTrackExporter exporter,
});

const Set<String> _kGet = <String>{'GET'};
const Set<String> _kGetHead = <String>{'GET', 'HEAD'};
const Set<String> _kPost = <String>{'POST'};

/// 服务器本体各功能的声明：**每个功能「装没装 / 要不要 TLS」只写这一遍**。端点表的路由（门）、能力位，
/// 以及 handler 里子资源级的二级分发，读的都是这里的同一个 [InterconnectFeature]。
final class _HostFeatures {
  _HostFeatures(this._s);

  final FushiSyncServer _s;

  /// 库服务的模块表（[LibraryHostModules]）：可选模块装没装只读它的槽位，服务器不对库服务做类型探测。
  LibraryHostModules? get _m => _s._libraryModules;

  late final InterconnectFeature<FushiLibraryHostService> library =
      InterconnectFeature<FushiLibraryHostService>(
        'library',
        () => _s._libraryService,
      );

  late final InterconnectFeature<BookProgressBatchHost> bookProgressBatch =
      InterconnectFeature<BookProgressBatchHost>(
        'bookProgressBatch',
        () => _m?.bookProgressBatch.valueOrNull,
      );

  late final InterconnectFeature<ProgressOnlyHost> progressOnly =
      InterconnectFeature<ProgressOnlyHost>(
        'progressOnly',
        () => _m?.progressOnly.valueOrNull,
      );

  late final InterconnectFeature<ProgressOnlyMangaChapterHost>
  progressOnlyMangaChapters = InterconnectFeature<ProgressOnlyMangaChapterHost>(
    'progressOnlyMangaChapters',
    () => _m?.progressOnlyMangaChapters.valueOrNull,
  );

  late final InterconnectFeature<MangaLibraryHost> manga =
      InterconnectFeature<MangaLibraryHost>(
        'manga',
        () => _m?.manga.valueOrNull,
      );

  late final InterconnectFeature<VideoMetadataHost> videoMetadata =
      InterconnectFeature<VideoMetadataHost>(
        'videoMetadata',
        () => _m?.videoMetadata.valueOrNull,
      );

  late final InterconnectFeature<VideoMetadataOrderingHost>
  videoMetadataOrdering = InterconnectFeature<VideoMetadataOrderingHost>(
    'videoMetadataOrdering',
    () => _m?.videoMetadataOrdering.valueOrNull,
  );

  late final InterconnectFeature<TagSyncHost> tags =
      InterconnectFeature<TagSyncHost>('tags', () => _m?.tags.valueOrNull);

  late final InterconnectFeature<MediaLinkSyncHost> mediaLinks =
      InterconnectFeature<MediaLinkSyncHost>(
        'mediaLinks',
        () => _m?.mediaLinks.valueOrNull,
      );

  late final InterconnectFeature<BookFinishMarkSyncHost> bookFinishMarks =
      InterconnectFeature<BookFinishMarkSyncHost>(
        'bookFinishMarks',
        () => _m?.bookFinishMarks.valueOrNull,
      );

  late final InterconnectFeature<NoticeStateSyncHost> noticeStates =
      InterconnectFeature<NoticeStateSyncHost>(
        'noticeStates',
        () => _m?.noticeStates.valueOrNull,
      );
  late final InterconnectFeature<VideoArchiveMarkSyncHost> videoArchiveMarks =
      InterconnectFeature<VideoArchiveMarkSyncHost>(
        'videoArchiveMarks',
        () => _m?.videoArchiveMarks.valueOrNull,
      );

  late final InterconnectFeature<OnlineLibrarySyncHost> onlineItems =
      InterconnectFeature<OnlineLibrarySyncHost>(
        'onlineItems',
        () => _m?.onlineItems.valueOrNull,
      );

  late final InterconnectFeature<DeletionTombstoneHost> tombstones =
      InterconnectFeature<DeletionTombstoneHost>(
        'tombstones',
        () => _m?.tombstones.valueOrNull,
      );

  // 远端原盘：能力位、签发会话的子路径、免 Basic 的会话 token 路由读同一份声明。
  late final InterconnectFeature<VideoDiscShareHost> discShare =
      InterconnectFeature<VideoDiscShareHost>(
        'discShare',
        () => _m?.discShare.valueOrNull,
      );

  // 「立即补字幕」：要有库服务，也要装配方注入了补字幕实现，两样齐了才算装了。
  late final InterconnectFeature<VideoSubtitleBackfillRunner>
  videoSubtitleBackfill = InterconnectFeature<VideoSubtitleBackfillRunner>(
    'videoSubtitleBackfill',
    () => _s._libraryService == null ? null : _s.videoSubtitleBackfill,
  );

  // 图形字幕整轨回传：同上，库服务 + 装配方注入的抽取实现。
  late final InterconnectFeature<_GraphicSubtitleTrackHost>
  videoGraphicSubtitleTrack = InterconnectFeature<_GraphicSubtitleTrackHost>(
    'videoGraphicSubtitleTrack',
    () => switch ((_s._libraryService, _s.graphicSubtitleTrackExporter)) {
      (
        final FushiLibraryHostService library,
        final GraphicSubtitleTrackExporter exporter,
      ) =>
        (library: library, exporter: exporter),
      _ => null,
    },
  );

  // 以下是 `/api/library/videos/<id>/…`、`/api/library/audiobooks/<id>/…` 子资源级的可选能力：能力位读它，
  // handler 在二级分发里也读它（取不到回 [InterconnectFeature.notInstalled]）。
  late final InterconnectFeature<StreamVideoSyncHost> streamVideos =
      InterconnectFeature<StreamVideoSyncHost>(
        'streamVideos',
        () => _m?.streamVideos.valueOrNull,
      );

  late final InterconnectFeature<VideoDeletionHost> videoDeletion =
      InterconnectFeature<VideoDeletionHost>(
        'videoDeletion',
        () => _m?.videoDeletion.valueOrNull,
      );

  late final InterconnectFeature<VideoSubtitleDefaultHost>
  videoSubtitleDefault = InterconnectFeature<VideoSubtitleDefaultHost>(
    'videoSubtitleDefault',
    () => _m?.videoSubtitleDefault.valueOrNull,
  );

  late final InterconnectFeature<VideoSubtitleClearHost> videoSubtitleClear =
      InterconnectFeature<VideoSubtitleClearHost>(
        'videoSubtitleClear',
        () => _m?.videoSubtitleClear.valueOrNull,
      );

  late final InterconnectFeature<VideoSidecarSubtitleListHost>
  videoSidecarSubtitles = InterconnectFeature<VideoSidecarSubtitleListHost>(
    'videoSidecarSubtitles',
    () => _m?.videoSidecarSubtitles.valueOrNull,
  );

  late final InterconnectFeature<VideoSidecarAudioListHost> videoSidecarAudio =
      InterconnectFeature<VideoSidecarAudioListHost>(
        'videoSidecarAudio',
        () => _m?.videoSidecarAudio.valueOrNull,
      );

  late final InterconnectFeature<VideoClipExportHost> videoClipExport =
      InterconnectFeature<VideoClipExportHost>(
        'videoClipExport',
        () => _m?.videoClipExport.valueOrNull,
      );

  late final InterconnectFeature<VideoDiscTitleAudioHost> videoDiscTitleAudio =
      InterconnectFeature<VideoDiscTitleAudioHost>(
        'videoDiscTitleAudio',
        () => _m?.videoDiscTitleAudio.valueOrNull,
      );

  late final InterconnectFeature<VideoDanmakuKeyHost> videoDanmakuKey =
      InterconnectFeature<VideoDanmakuKeyHost>(
        'videoDanmakuKey',
        () => _m?.videoDanmakuKey.valueOrNull,
      );

  late final InterconnectFeature<VideoPlaybackSyncHost> videoPlaybackSync =
      InterconnectFeature<VideoPlaybackSyncHost>(
        'videoPlaybackSync',
        () => _m?.videoPlaybackSync.valueOrNull,
      );

  late final InterconnectFeature<AudiobookDelayHost> audiobookDelay =
      InterconnectFeature<AudiobookDelayHost>(
        'audiobookDelay',
        () => _m?.audiobookDelay.valueOrNull,
      );

  late final InterconnectFeature<AudiobookSubtitleHost> audiobookSubtitles =
      InterconnectFeature<AudiobookSubtitleHost>(
        'audiobookSubtitles',
        () => _m?.audiobookSubtitles.valueOrNull,
      );

  late final InterconnectFeature<AudiobookPartialPackageHost>
  audiobookPartialPackage = InterconnectFeature<AudiobookPartialPackageHost>(
    kAudiobookPartialPackageCapability,
    () => _m?.audiobookPartialPackage.valueOrNull,
  );

  // 载荷带 API key 与连接凭据：必须 HTTPS + 已配对设备自己的 token，没有写方法。
  late final InterconnectFeature<InterconnectServiceConfigHost> serviceConfig =
      InterconnectFeature<InterconnectServiceConfigHost>(
        'serviceConfig',
        () => _m?.serviceConfig.valueOrNull,
        tlsRequired: true,
      );

  // 载荷是用户的整套设置：同 serviceConfig 的门；host 侧用户开关由 handler 判（关着回 403）。
  late final InterconnectFeature<InterconnectProfileHost> profile =
      InterconnectFeature<InterconnectProfileHost>(
        'profileTransfer',
        () => _m?.profile.valueOrNull,
        tlsRequired: true,
      );

  // WebRTC 的 DTLS-SRTP 机密性全靠信令通道的完整性：明文 HTTP 上路径中的攻击者换掉 answer 里的
  // `a=fingerprint` 就成了真正的对端（游戏画面、回环音频、往 host 游戏窗口注入输入）。TLS 在这里是
  // 信任链的根。
  late final InterconnectFeature<FushiRemoteGameStreamService> gameStream =
      InterconnectFeature<FushiRemoteGameStreamService>(
        'gameStream',
        () => _s._gameStreamService,
        tlsRequired: true,
      );

  late final InterconnectFeature<HostSelfUpdater> hostUpdate =
      InterconnectFeature<HostSelfUpdater>(
        'hostUpdate',
        () => _s.hostSelfUpdater,
      );

  // 载荷带服务器密码 / API key 与插件包：必须 HTTPS +「我的设备」。
  late final InterconnectFeature<InterconnectSourceShareHost> sourceShare =
      InterconnectFeature<InterconnectSourceShareHost>(
        'sourceShare',
        () => _s.sourceShareHost,
        tlsRequired: true,
      );

  // 插件中继的管理端点与免 Basic 的流票路由读同一份声明。
  late final InterconnectFeature<InterconnectPluginRelayHost> pluginRelay =
      InterconnectFeature<InterconnectPluginRelayHost>(
        'pluginRelay',
        () => _s.pluginRelayHost,
        tlsRequired: true,
      );

  late final InterconnectFeature<InterconnectLeaderboardLinkHost>
  leaderboardLink = InterconnectFeature<InterconnectLeaderboardLinkHost>(
    'leaderboardLink',
    () => _s.leaderboardLinkHost,
    tlsRequired: true,
  );

  late final InterconnectFeature<VideoRemoteService> videoRemote =
      InterconnectFeature<VideoRemoteService>(
        'videoRemote',
        () => _s._videoRemoteService,
      );

  late final InterconnectFeature<FushiRemoteLookupService> lookup =
      InterconnectFeature<FushiRemoteLookupService>(
        'lookup',
        () => _s._remoteLookupService,
      );

  late final InterconnectFeature<Map<String, String> Function()>
  dictionaryStyles = InterconnectFeature<Map<String, String> Function()>(
    'dictionaryStyles',
    () => _s._dictionaryStylesProvider,
  );

  late final InterconnectFeature<FutureOr<Uint8List?> Function(String, String)>
  dictionaryMedia =
      InterconnectFeature<FutureOr<Uint8List?> Function(String, String)>(
        'dictionaryMedia',
        () => _s._dictionaryMediaProvider,
      );

  // 此刻可用的制卡 service（[activeRemoteMiningService]）：服务端没有任何可写的落点时当没接。
  late final InterconnectFeature<FushiRemoteMiningService> mining =
      InterconnectFeature<FushiRemoteMiningService>(
        'mining',
        () => _s._lookupRoutes.mining,
      );

  late final InterconnectFeature<FushiRemoteMiningTargetService> miningTargets =
      InterconnectFeature<FushiRemoteMiningTargetService>(
        'miningTargets',
        () => switch (_s._lookupRoutes.mining) {
          final FushiRemoteMiningTargetService targeted => targeted,
          _ => null,
        },
      );

  late final InterconnectFeature<FushiRemoteMinePreviewService> minePreview =
      InterconnectFeature<FushiRemoteMinePreviewService>(
        'minePreview',
        () => switch (_s._lookupRoutes.mining) {
          final FushiRemoteMinePreviewService preview => preview,
          _ => null,
        },
      );

  late final InterconnectFeature<FushiRemoteSourceNoteService> sourceNotes =
      InterconnectFeature<FushiRemoteSourceNoteService>(
        'sourceNotes',
        () => switch (_s._lookupRoutes.mining) {
          final FushiRemoteSourceNoteService notes => notes,
          _ => null,
        },
      );

  late final InterconnectFeature<bool Function()> srsSyncStatus =
      InterconnectFeature<bool Function()>(
        'srsSyncStatus',
        () => _s.srsSync2Joined,
      );

  // 没有 hostId 的 host（老调用方 / 单测）：client 无从分组，也就不学地址集。
  late final InterconnectFeature<String> hostIdentity =
      InterconnectFeature<String>('hostId', () => _s.hostId);

  late final InterconnectFeature<SrsRemoteStoreService> srsRemoteStore =
      InterconnectFeature<SrsRemoteStoreService>(
        'srsRemoteStore',
        () => _s.srsRemoteStoreProvider?.call(),
      );

  // 远程永久删除不可恢复：口令在明文上被人听走就能冒充有授权的设备，必须 HTTPS。
  late final InterconnectFeature<SrsRemoteStoreService> srsRemotePurge =
      InterconnectFeature<SrsRemoteStoreService>(
        'srsRemotePurge',
        () => _s.srsRemoteStoreProvider?.call(),
        tlsRequired: true,
      );

  late final InterconnectFeature<ScreenOcrHost> screenOcr =
      InterconnectFeature<ScreenOcrHost>('screenOcr', () => _s._screenOcr);

  late final InterconnectFeature<AiRelayHostService> aiRelay =
      InterconnectFeature<AiRelayHostService>('aiRelay', () => _s._aiRelay);
}

extension _FushiSyncServerHostRoutes on FushiSyncServer {
  /// 完整模块表的顺序。[injected] 是构造参数带进来的模块（漫画 OCR、任务、代下载、BT 引擎、订阅、助手、
  /// `modules`、章级进度），排在 `srsChangesV1` 之后、`lookup` 之前——与迁移前的键序相同。
  List<InterconnectHostModule> _hostModules(
    List<InterconnectHostModule> injected,
  ) {
    // 功能声明（装没装 / 要不要 TLS）在 [_HostFeatures]，每个功能一份；下面的路由与能力位都引用它。
    final _HostFeatures f = _features;
    bool lib() => f.library.isAvailable;
    final InterconnectGate<InterconnectOwnerCaller> sourceShareOwner =
        InterconnectGate.ownerDevice(
          isOwner: (String peerToken) async =>
              await sourceShareHost?.isOwnerDevicePeer(peerToken) ?? false,
        );
    final InterconnectGate<InterconnectOwnerCaller> pluginRelayOwner =
        InterconnectGate.ownerDevice(isOwner: _isPluginRelayOwner);
    final InterconnectGate<InterconnectOwnerCaller> leaderboardLinkOwner =
        InterconnectGate.ownerDevice(
          isOwner: (String peerToken) async =>
              await leaderboardLinkHost?.isOwnerDevicePeer(peerToken) ?? false,
        );
    return <InterconnectHostModule>[
      // 复习同步的长轮询通知与参与状态。老 host 没有 `srsChangesV1`，客户端只按定时同步。
      _HostModule(
        'srsChanges',
        capabilities: <InterconnectCapability>[
          InterconnectCapability('srsChangesV1', () => true),
          // 认得重建库的命名空间（`srs_host_directory.dart` 的变更通知、清理）：没有它，别的设备不经这台主机安全重建。
          InterconnectCapability(kSrsRebuildCapability, () => true),
        ],
        routes: <InterconnectRoute<Object?>>[
          _gated(
            const InterconnectPath.exact('/api/srs/changes'),
            InterconnectGate.credential(),
            (InterconnectRequest r, InterconnectCaller caller) =>
                _handleSrsChanges(r.raw, caller),
            methods: _kGet,
          ),
          // 复习同步 v2 的参与状态（BUG-4320）：客户端一轮跑完问 host 自己加入了没有。
          _of(
            const InterconnectPath.exact(kSrsSyncStatusPath),
            f.srsSyncStatus,
            (InterconnectRequest r, bool Function() joined) async =>
                jsonResponse(<String, dynamic>{'joined': joined()}),
            methods: _kGet,
          ),
        ],
      ),
      ...injected,
      // 查词 / 查词历史 / 词典媒体 / 浏览器扩展探活。能力位只说「懂不懂这条路由」，不代表此刻一定成功。
      _HostModule(
        'lookup',
        capabilities: <InterconnectCapability>[
          InterconnectCapability(
            'lookup',
            () => <String, dynamic>{
              'dictionary': f.lookup.isAvailable,
              'history': _historyService != null,
            },
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          // 查词音频文件交给平台播放器裸 GET；门是 URL 里的短时不透明 id。
          _gated(
            const InterconnectPath.exact('/api/lookup/audio/file'),
            InterconnectGate.ticket<RemoteAudioToken>(
              '查词音频短时 id',
              (InterconnectRequest r) => _lookupRoutes.admitAudioFile(r.raw),
            ),
            (InterconnectRequest r, InterconnectTicket<RemoteAudioToken> t) =>
                Future<shelf.Response>.value(
                  _lookupRoutes.serveAudioFile(
                    t.grant,
                    headOnly: r.upperMethod == 'HEAD',
                  ),
                ),
            methods: _kGetHead,
          ),
          _otherMethods(const InterconnectPath.exact('/api/lookup/audio/file')),
          _of(
            const InterconnectPath.exact('/api/lookup/dictionary'),
            f.lookup,
            (InterconnectRequest r, FushiRemoteLookupService service) =>
                _handleDictionaryLookup(r.raw, service),
            methods: _kPost,
          ),
          _of(
            const InterconnectPath.exact('/api/lookup/dictionary/styles'),
            f.dictionaryStyles,
            (InterconnectRequest r, Map<String, String> Function() provider) =>
                _handleRemoteDictionaryStyles(r.raw, provider),
            methods: _kPost,
          ),
          _of(
            const InterconnectPath.exact('/api/lookup/dictionary/media'),
            f.dictionaryMedia,
            (
              InterconnectRequest r,
              FutureOr<Uint8List?> Function(String, String) provider,
            ) => _handleRemoteDictionaryMedia(r.raw, provider),
            methods: _kPost,
          ),
          // 查词音频：签发的短时 id 记签发凭据的指纹（BUG-4393，吊销即连带作废）。
          _on(
            const InterconnectPath.exact('/api/lookup/audio'),
            f.lookup,
            InterconnectGate.credential(),
            (
              InterconnectRequest r,
              InterconnectCaller caller,
              FushiRemoteLookupService service,
            ) => _lookupRoutes.audioLookup(
              r.raw,
              service,
              issuer: caller.credentialFingerprint,
            ),
            methods: _kPost,
          ),
          _on(
            const InterconnectPath.exact('/api/lookup/audio/list'),
            f.lookup,
            InterconnectGate.credential(),
            (
              InterconnectRequest r,
              InterconnectCaller caller,
              FushiRemoteLookupService service,
            ) => _lookupRoutes.audioList(
              r.raw,
              service,
              issuer: caller.credentialFingerprint,
            ),
            methods: _kPost,
          ),
          // 查词弹窗内容内搜索的变形匹配（词元 + 原形），只读、不出音频 id。
          _of(
            const InterconnectPath.exact('/api/lookup/lemmas'),
            f.lookup,
            (InterconnectRequest r, FushiRemoteLookupService service) =>
                _lookupRoutes.lemmas(r.raw, service),
            methods: _kPost,
          ),
          for (final String path in const <String>[
            '/api/lookup/dictionary',
            '/api/lookup/dictionary/styles',
            '/api/lookup/dictionary/media',
            '/api/lookup/audio',
            '/api/lookup/audio/list',
            '/api/lookup/lemmas',
          ])
            _otherMethods(InterconnectPath.exact(path)),
          // `/api/lookup/` 下其余的路径不是端点 → 404（不落进 WebDAV 文件树）。
          _route(
            const InterconnectPath.under('/api/lookup/'),
            (InterconnectRequest r) async =>
                shelf.Response.notFound('Not found'),
          ),
          // TODO-1215：词典媒体由网页 <img src> 取，带不了 Authorization，改用 query 凭据；无效 / 缺省的
          // query 凭据落到 Basic（app 内 / Basic 客户端照常用）。
          _on(
            const InterconnectPath.exact('/api/media/dictionary'),
            f.dictionaryMedia,
            InterconnectGate.queryTicketOrCredential(
              _dictionaryMediaTokenValid,
            ),
            (
              InterconnectRequest r,
              InterconnectCaller? _,
              FutureOr<Uint8List?> Function(String, String) provider,
            ) => _lookupRoutes.dictionaryMedia(
              r.raw,
              provider,
              headOnly: r.upperMethod == 'HEAD',
              allowAnyOrigin: true,
            ),
            methods: _kGetHead,
          ),
          _route(
            const InterconnectPath.exact('/api/extension/status'),
            (InterconnectRequest r) async => _handleExtensionStatus(),
            methods: _kPost,
          ),
          _route(
            const InterconnectPath.exact(kExtensionPopupSizePath),
            (InterconnectRequest r) => _handleExtensionPopupSize(r.raw),
            methods: _kPost,
          ),
        ],
      ),
      // 制卡（含 Anki 笔记类型 / 来源笔记 / 媒体去重 / 查重）。
      _HostModule(
        'mining',
        capabilities: <InterconnectCapability>[
          InterconnectCapability.feature(const <String>['mining'], f.mining),
        ],
        routes: <InterconnectRoute<Object?>>[
          _of(
            const InterconnectPath.exact('/api/mine'),
            f.mining,
            (InterconnectRequest r, FushiRemoteMiningService svc) =>
                _lookupRoutes.mine(r.raw, svc),
            methods: _kPost,
          ),
          // POST 与其它 /api/mine* 一致：客户端走同一条带钉扎的互联 POST 传输（请求体为空对象）。主机
          // 不支持挑落点 → 没装（客户端据此只显示「主机默认」）。
          _of(
            const InterconnectPath.exact('/api/mine/targets'),
            f.miningTargets,
            (InterconnectRequest r, FushiRemoteMiningTargetService targeted) =>
                _lookupRoutes.miningTargets(targeted),
            methods: _kPost,
          ),
          // 浏览器扩展「调整制卡」列字段用：只渲染，不落卡。
          _of(
            const InterconnectPath.exact(kRemoteMinePreviewPath),
            f.minePreview,
            (InterconnectRequest r, FushiRemoteMinePreviewService preview) =>
                _lookupRoutes.minePreview(r.raw, preview),
            methods: _kPost,
          ),
          _of(
            const InterconnectPath.exact('/api/mine/forward'),
            f.mining,
            (InterconnectRequest r, FushiRemoteMiningService svc) =>
                _lookupRoutes.mineForward(r.raw, svc),
            methods: _kPost,
          ),
          _of(
            const InterconnectPath.under('/api/anki/note-type/'),
            f.mining,
            (InterconnectRequest r, FushiRemoteMiningService svc) =>
                _lookupRoutes.ankiNoteType(r.raw, svc, r.path),
            methods: _kPost,
          ),
          _of(
            const InterconnectPath.under('/api/anki/source/'),
            f.sourceNotes,
            (InterconnectRequest r, FushiRemoteSourceNoteService notes) =>
                _lookupRoutes.sourceNote(r.raw, notes, r.path),
            methods: _kPost,
          ),
          _of(
            const InterconnectPath.under('/api/anki/media/dedup/'),
            f.mining,
            (InterconnectRequest r, FushiRemoteMiningService svc) =>
                _handleAnkiMediaDedup(r.raw, svc, r.path),
            methods: _kPost,
          ),
          _route(
            const InterconnectPath.exact('/api/duplicate'),
            (InterconnectRequest r) => _lookupRoutes.handleDuplicate(r.raw),
            methods: _kPost,
          ),
        ],
      ),
      _HostModule(
        'gameStream',
        capabilities: <InterconnectCapability>[
          // 明文 host 也照常声明：存量局域网 host 默认明文，client 要据此告诉用户「去开 HTTPS」，而不是
          // 把串流入口整个藏掉。
          InterconnectCapability.feature(
            const <String>['gameStream'],
            f.gameStream,
            advertiseWithoutTls: true,
          ),
        ],
        // 路径只登记在 [GameStreamEndpoint]（串流服务按同一个枚举分发）：这里不另抄一份。
        routes: <InterconnectRoute<Object?>>[
          for (final GameStreamEndpoint endpoint in GameStreamEndpoint.values)
            _on(
              endpoint.pattern,
              f.gameStream,
              InterconnectGate.pairedPeer(),
              (
                InterconnectRequest r,
                InterconnectPairedCaller caller,
                FushiRemoteGameStreamService service,
              ) => _handleGameStream(
                r.raw,
                r.upperMethod,
                r.path,
                caller,
                service,
              ),
            ),
        ],
      ),
      // 远程更新 host（反馈 Pp8XPyve0N）：client 据此决定是否显示「主机版本」行。只收已配对设备自己的
      // token（共享 token 不收）；不按信任区拒（反馈 d639PMD5mS）。
      _HostModule(
        'hostUpdate',
        capabilities: <InterconnectCapability>[
          InterconnectCapability.feature(const <String>[
            'hostUpdate',
          ], f.hostUpdate),
        ],
        routes: <InterconnectRoute<Object?>>[
          _on(
            const InterconnectPath.exact(kHostUpdatePath),
            f.hostUpdate,
            InterconnectGate.pairedPeer(),
            (
              InterconnectRequest r,
              InterconnectPairedCaller caller,
              HostSelfUpdater updater,
            ) => _handleHostUpdate(r.raw, r.upperMethod, caller, updater),
            methods: const <String>{'GET', 'POST'},
          ),
        ],
      ),
      // 同步根树列举（BUG-3743）：PROPFIND `Depth: infinity` 完整列出的层数。WebDAV 树本身是表外的
      // 兜底（`_handleRequest` 末尾），这里只声明它的能力位。当前 client 已不走互联文件箱、不读
      // 这一位；老版本 client 仍会读，能力位照常广播（wire 只增不改）。
      _HostModule(
        'webdav',
        capabilities: <InterconnectCapability>[
          InterconnectCapability(
            kInterconnectDavCapabilityGroup,
            () => <String, dynamic>{
              kInterconnectDavTreeListingLevelsField: kDavTreeListingMaxLevels,
            },
          ),
        ],
      ),
      _HostModule(
        'libraryDictionaries',
        capabilities: <InterconnectCapability>[
          _liveFeature(const <String>['dictionaries'], f.library),
          _liveFeature(const <String>['dictionaryEditions'], f.library),
        ],
        routes: <InterconnectRoute<Object?>>[
          _of(
            const InterconnectPath.subtree('/api/library/dictionaries'),
            f.library,
            (InterconnectRequest r, FushiLibraryHostService svc) =>
                _handleLibraryDictionaries(r.raw, r.upperMethod, r.path, svc),
          ),
        ],
      ),
      _HostModule(
        'libraryBooks',
        capabilities: <InterconnectCapability>[
          _liveFeature(const <String>['books'], f.library),
          // 单项端点认不透明标识（[LibraryItemAddress]）。老 host 无此字段 → client 不发。
          _liveFeature(<String>[
            HostCapability.opaqueItemAddress.wireKey,
          ], f.library),
          // 能否收下对端推来的 PDF 书（反馈 Jq1_ujHa4t）。老 host 无此字段 → client 不推 PDF。
          _live(
            kLiveLibraryPdfBooksCapability,
            () => _libraryModules?.pdfBooks.isProvided ?? false,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          // host 不实现 [BookProgressBatchHost] → 没装，client 回落逐本 GET。
          _of(
            _syncPath(SyncKindId.bookProgress),
            f.bookProgressBatch,
            (InterconnectRequest r, BookProgressBatchHost host) =>
                _handleLibraryBookProgressBatch(r.upperMethod, host),
          ),
          _of(
            const InterconnectPath.subtree('/api/library/books'),
            f.library,
            (InterconnectRequest r, FushiLibraryHostService svc) =>
                _handleLibraryBooks(r.raw, r.upperMethod, r.path, svc),
          ),
        ],
      ),
      // 替 client 记住 host 库里没有的书 / 有声书 / 视频的进度（progress-only 记录，设计稿
      // docs/specs/2026-11-28-progress-only-books-design.md）。老 host 无此能力位 → client 不把本机独有的
      // 有声书 / 视频算进进度 sweep，并提示升级对端。书的记录走逐本 / 批量书进度端点，这里只有有声书 /
      // 视频位置记录的批量读。
      _HostModule(
        'libraryProgressOnly',
        capabilities: <InterconnectCapability>[
          _liveFeature(const <String>[
            kLiveLibraryProgressOnlyCapability,
          ], f.progressOnly),
          // 在线源章节式漫画的每章状态（同一设计稿 §7）：记录读写走章级进度模块的同一条路由
          // （[kMangaChapterProgressPath]），这里只声明能力位。老 host 无此位 → client 不对本机的
          // 在线源漫画发章级请求，并提示升级对端。
          _liveFeature(const <String>[
            kLiveLibraryProgressOnlyMangaChaptersCapability,
          ], f.progressOnlyMangaChapters),
        ],
        routes: <InterconnectRoute<Object?>>[
          _of(
            const InterconnectPath.exact(kProgressOnlyPositionsPath),
            f.progressOnly,
            (InterconnectRequest r, ProgressOnlyHost host) =>
                _handleProgressOnlyPositions(r.raw, host),
            methods: _kGet,
          ),
        ],
      ),
      _HostModule(
        'libraryLocalAudio',
        capabilities: <InterconnectCapability>[
          // `localAudioContentIdV2`：本地音频清单带内容身份 contentId、单项端点认 contentId（拍板 pr3481）。
          _liveFeature(const <String>[
            'audio',
            kLiveLibraryLocalAudioContentIdCapability,
          ], f.library),
        ],
        routes: <InterconnectRoute<Object?>>[
          _of(
            const InterconnectPath.subtree('/api/library/localaudio'),
            f.library,
            (InterconnectRequest r, FushiLibraryHostService svc) =>
                _handleLibraryLocalAudio(r.raw, r.upperMethod, r.path, svc),
          ),
        ],
      ),
      _HostModule(
        'libraryAudiobooks',
        capabilities: <InterconnectCapability>[
          _liveFeature(const <String>[
            kAudiobookPartialPackageCapability,
          ], f.audiobookPartialPackage),
        ],
        routes: <InterconnectRoute<Object?>>[
          // 增量包（只传对方没有的文件）：可选功能，没装由表回 404，能力位读同一份声明。
          _of(
            const InterconnectPath.where(
              '/api/library/audiobooks',
              _isAudiobookResourceCheckPath,
            ),
            f.audiobookPartialPackage,
            (InterconnectRequest r, AudiobookPartialPackageHost host) =>
                _handleAudiobookResourceCheck(r.raw, r.path, host),
            methods: _kPost,
          ),
          _otherMethods(
            const InterconnectPath.where(
              '/api/library/audiobooks',
              _isAudiobookResourceCheckPath,
            ),
          ),
          _of(
            const InterconnectPath.where(
              '/api/library/audiobooks',
              _isAudiobookPartialPreparePath,
            ),
            f.audiobookPartialPackage,
            (InterconnectRequest r, AudiobookPartialPackageHost host) =>
                _handleAudiobookPartialPrepare(r.raw, r.path, host),
            methods: _kPost,
          ),
          _otherMethods(
            const InterconnectPath.where(
              '/api/library/audiobooks',
              _isAudiobookPartialPreparePath,
            ),
          ),
          _of(
            const InterconnectPath.where(
              '/api/library/audiobooks',
              _isAudiobookPartialDownloadPath,
            ),
            f.audiobookPartialPackage,
            (InterconnectRequest r, AudiobookPartialPackageHost host) =>
                _handleAudiobookPartialDownload(r.raw, r.path, host),
            methods: _kGet,
          ),
          _otherMethods(
            const InterconnectPath.where(
              '/api/library/audiobooks',
              _isAudiobookPartialDownloadPath,
            ),
          ),
          _of(
            const InterconnectPath.subtree('/api/library/audiobooks'),
            f.library,
            (InterconnectRequest r, FushiLibraryHostService svc) =>
                _handleLibraryAudiobooks(r.raw, r.upperMethod, r.path, svc),
          ),
        ],
      ),
      _HostModule(
        'libraryVideos',
        capabilities: <InterconnectCapability>[
          _liveFeature(const <String>['videos'], f.library),
          // 流媒体书注册（`PUT /api/library/videos/<id>/streamentry`，拍板台 Z2OhxAjKVv）。
          _liveFeature(const <String>[
            kLiveLibraryStreamVideosCapability,
          ], f.streamVideos),
          // 视频删除（`DELETE /api/library/videos/<id>`）。有位但 false → 不叫用户去升级对端。
          _liveFeature(const <String>[
            kLiveLibraryVideoDeletionCapability,
          ], f.videoDeletion),
          // 弱网实时转码：随用户开关与本机 ffmpeg 可用性实时变化；最终真相仍是 `/streamurl` 的 `transcoded`。
          _live('videoTranscode', () => lib() && _videoTranscodeEnabled),
          // 「设为这一集的默认字幕」（`X-Fushi-Subtitle-Default: 1`）。老 host 无此字段 → client 不上传
          // （BUG-2728）。`videoSubtitleDefaultEpisode` 是同一端点带 `?episode=N`：老 host 无此字段 →
          // client 对第 N 集不上传。
          _liveFeature(const <String>[
            'videoSubtitleDefault',
            'videoSubtitleDefaultEpisode',
          ], f.videoSubtitleDefault),
          // `DELETE .../subtitle?which=` 与 `POST .../subtitle/backfill`。
          _liveFeature(const <String>[
            'videoSubtitleClear',
          ], f.videoSubtitleClear),
          // 列出一集的全部外挂字幕 + 按名下载（反馈 -CaVsioFhG）。
          _liveFeature(const <String>[
            kVideoSidecarSubtitlesCapability,
          ], f.videoSidecarSubtitles),
          // 外挂音轨（`externalAudioTracks` + `.../sidecaraudio`，M9OEh1PeYH）。
          _liveFeature(const <String>[
            kVideoSidecarAudioCapability,
          ], f.videoSidecarAudio),
          // 互联远端片段导出（`GET .../clipvideo`，反馈 6nBmSBj_2W）。
          _liveFeature(const <String>[
            kVideoClipExportCapability,
          ], f.videoClipExport),
          // `clipaudio?discTitle=`：按（盘, title）裁音频；角度成员路径、DVD title、DVD 角度三项同一实现。
          _liveFeature(const <String>[
            kVideoClipAudioDiscTitleCapability,
            kVideoClipAudioDiscTitleAngleCapability,
            kVideoClipAudioDiscTitleDvdCapability,
            kVideoClipAudioDiscTitleDvdAngleCapability,
          ], f.videoDiscTitleAudio),
          // 立即补字幕（`POST .../subtitle/backfill`）。
          _liveFeature(const <String>[
            'videoSubtitleBackfill',
          ], f.videoSubtitleBackfill),
          // 图形字幕整轨回传（`GET .../graphicsubtitle?embeddedStreamIndex=`）。
          _liveFeature(const <String>[
            'videoGraphicSubtitleTrack',
          ], f.videoGraphicSubtitleTrack),
        ],
        routes: <InterconnectRoute<Object?>>[
          // 视频流 / HLS / 蓝光码流 / 外挂音轨：media_kit 拿裸 URL 播放，门是 URL 里的短时流 token。
          _on(
            const InterconnectPath.where(
              '/api/library/videos',
              _isVideoStreamPath,
            ),
            f.library,
            InterconnectGate.ticket<_VideoStreamToken>(
              '视频流 token',
              _admitVideoStream,
            ),
            (
              InterconnectRequest r,
              InterconnectTicket<_VideoStreamToken> t,
              FushiLibraryHostService svc,
            ) => _serveVideoStream(r.raw, r.path, t.grant, svc),
            methods: _kGet,
          ),
          // 取流路径只有 GET：别的方法不落进下面的子树 handler。
          _otherMethods(
            const InterconnectPath.where(
              '/api/library/videos',
              _isVideoStreamPath,
            ),
          ),
          // 立即补字幕 / 图形字幕整轨回传：各是一个可选功能（库服务 + 装配方注入的实现），没装由表回
          // 404，能力位读同一份声明。各只有一个方法，别的方法不落进下面的子树 handler。
          _of(
            const InterconnectPath.where(
              '/api/library/videos',
              _isVideoSubtitleBackfillPath,
            ),
            f.videoSubtitleBackfill,
            (InterconnectRequest r, VideoSubtitleBackfillRunner runner) =>
                _handleVideoSubtitleBackfill(r.raw, r.path, runner),
            methods: _kPost,
          ),
          _otherMethods(
            const InterconnectPath.where(
              '/api/library/videos',
              _isVideoSubtitleBackfillPath,
            ),
          ),
          _of(
            const InterconnectPath.where(
              '/api/library/videos',
              _isVideoGraphicSubtitlePath,
            ),
            f.videoGraphicSubtitleTrack,
            (InterconnectRequest r, _GraphicSubtitleTrackHost host) =>
                _handleGraphicSubtitleTrack(
                  host.library,
                  host.exporter,
                  r.raw,
                  r.path,
                ),
            methods: _kGet,
          ),
          _otherMethods(
            const InterconnectPath.where(
              '/api/library/videos',
              _isVideoGraphicSubtitlePath,
            ),
          ),
          _on(
            const InterconnectPath.subtree('/api/library/videos'),
            f.library,
            InterconnectGate.credential(),
            (
              InterconnectRequest r,
              InterconnectCaller caller,
              FushiLibraryHostService svc,
            ) =>
                _handleLibraryVideos(r.raw, r.upperMethod, r.path, caller, svc),
          ),
        ],
      ),
      // 远端原盘的只读盘目录（整盘下载 + 流式原盘菜单）。
      _HostModule(
        'libraryDiscShare',
        capabilities: <InterconnectCapability>[
          _liveFeature(const <String>[kDiscShareCapability], f.discShare),
        ],
        routes: <InterconnectRoute<Object?>>[
          // libbluray / libdvdnav 在 libmpv 里直接取文件，带不了 Authorization；门是路径里的会话 token
          // （按空闲过期；签发凭据被吊销即作废）。只有 GET：别的方法由表回 405。
          _on(
            const InterconnectPath.under(kDiscShareRoutePrefix),
            f.discShare,
            InterconnectGate.ticket<DiscShareAccess>(
              '原盘会话 token',
              (InterconnectRequest r) => admitDiscShareRequest(
                _discShares.value,
                r.path,
                issuerValid: _issuerStillValid,
              ),
            ),
            (
              InterconnectRequest r,
              InterconnectTicket<DiscShareAccess> t,
              VideoDiscShareHost _,
            ) => serveDiscShareRequest(t.grant, r.raw),
            methods: _kGet,
          ),
        ],
      ),
      // 互联漫画源（按页在线阅读）。老 host 无此字段 → client 把这一行标成「对端版本过低」。
      _HostModule(
        'libraryManga',
        capabilities: <InterconnectCapability>[
          _liveFeature(const <String>['manga'], f.manga),
        ],
        routes: <InterconnectRoute<Object?>>[
          _of(
            const InterconnectPath.under('/api/library/manga/'),
            f.manga,
            (InterconnectRequest r, MangaLibraryHost host) =>
                _handleLibraryManga(r.raw, r.upperMethod, r.path, host),
          ),
        ],
      ),
      // 视频刮削元数据同步 / 远程刮削 / 代刮回写，以及 TMDB 备选排序（`/metadata/episode-group*`）。
      _HostModule(
        'libraryVideoMetadata',
        capabilities: <InterconnectCapability>[
          _liveFeature(
            _syncCapability(SyncKindId.videoMetadata),
            f.videoMetadata,
          ),
          _liveFeature(const <String>['videoMetadataByKeys'], f.videoMetadata),
          _liveFeature(const <String>[
            'videoMetadataOrdering',
          ], f.videoMetadataOrdering),
        ],
        routes: <InterconnectRoute<Object?>>[
          // TMDB 备选排序（Shoko PreferredAlternateOrderingID）是可选能力：host 不实现 → 没装，客户端
          // 归一成「对端不支持」。
          for (final String path in const <String>[
            '/api/library/metadata/episode-groups',
            '/api/library/metadata/episode-group',
          ]) ...<InterconnectRoute<Object?>>[
            _of(
              InterconnectPath.exact(path),
              f.videoMetadataOrdering,
              (InterconnectRequest r, VideoMetadataOrderingHost ordering) =>
                  _handleVideoMetadataOrdering(r.raw, r.path, ordering),
              methods: _kPost,
            ),
            _otherMethods(InterconnectPath.exact(path)),
          ],
          _of(
            const InterconnectPath.exact('/api/library/metadata/works'),
            f.videoMetadata,
            (InterconnectRequest r, VideoMetadataHost host) =>
                _handleVideoMetadataByKeys(r.raw, r.upperMethod, host),
          ),
          _of(
            InterconnectPath.subtree(
              _syncEndpoint(SyncKindId.videoMetadata).path,
            ),
            f.videoMetadata,
            (InterconnectRequest r, VideoMetadataHost host) =>
                _handleLibraryVideoMetadata(r.raw, r.upperMethod, r.path, host),
          ),
        ],
      ),
      _HostModule(
        'libraryTags',
        capabilities: <InterconnectCapability>[
          _liveFeature(_syncCapability(SyncKindId.tags), f.tags),
        ],
        routes: <InterconnectRoute<Object?>>[
          _of(
            _syncPath(SyncKindId.tags),
            f.tags,
            (InterconnectRequest r, TagSyncHost host) => _handleLibraryManifest(
              r.raw,
              r.upperMethod,
              kTagsManifestKind,
              read: host.getTagManifest,
              merge: host.mergeTagManifest,
            ),
          ),
        ],
      ),
      _HostModule(
        'libraryMediaLinks',
        capabilities: <InterconnectCapability>[
          _liveFeature(_syncCapability(SyncKindId.mediaLinks), f.mediaLinks),
        ],
        routes: <InterconnectRoute<Object?>>[
          _of(
            _syncPath(SyncKindId.mediaLinks),
            f.mediaLinks,
            (InterconnectRequest r, MediaLinkSyncHost host) =>
                _handleLibraryManifest(
                  r.raw,
                  r.upperMethod,
                  kMediaLinksManifestKind,
                  read: host.getMediaLinkManifest,
                  merge: host.mergeMediaLinkManifest,
                ),
          ),
        ],
      ),
      // 书的读完标记清单（BUG-5948）。老 host 没有这条路由 → client 记「对端版本过旧」。
      _HostModule(
        'libraryBookFinishMarks',
        capabilities: <InterconnectCapability>[
          _liveFeature(
            _syncCapability(SyncKindId.bookFinishMarks),
            f.bookFinishMarks,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _of(
            _syncPath(SyncKindId.bookFinishMarks),
            f.bookFinishMarks,
            (InterconnectRequest r, BookFinishMarkSyncHost host) =>
                _handleLibraryManifest(
                  r.raw,
                  r.upperMethod,
                  kBookFinishMarksManifestKind,
                  read: host.getBookFinishMarkManifest,
                  merge: host.mergeBookFinishMarkManifest,
                ),
          ),
        ],
      ),
      // 通知的已读 / 清除状态清单（反馈 Zb7o3jYFLb）。老 host 没有这条路由 → client 记
      // 「对端版本过旧」。
      _HostModule(
        'libraryNoticeStates',
        capabilities: <InterconnectCapability>[
          _liveFeature(
            _syncCapability(SyncKindId.noticeStates),
            f.noticeStates,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _of(
            _syncPath(SyncKindId.noticeStates),
            f.noticeStates,
            (InterconnectRequest r, NoticeStateSyncHost host) =>
                _handleLibraryManifest(
                  r.raw,
                  r.upperMethod,
                  kNoticeStatesManifestKind,
                  read: host.getNoticeStateManifest,
                  merge: host.mergeNoticeStateManifest,
                ),
          ),
        ],
      ),
      // 视频的归档标记清单（拍板台 design-video-archive-sync-ask1）。
      _HostModule(
        'libraryVideoArchiveMarks',
        capabilities: <InterconnectCapability>[
          _liveFeature(
            _syncCapability(SyncKindId.videoArchiveMarks),
            f.videoArchiveMarks,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _of(
            _syncPath(SyncKindId.videoArchiveMarks),
            f.videoArchiveMarks,
            (InterconnectRequest r, VideoArchiveMarkSyncHost host) =>
                _handleLibraryManifest(
                  r.raw,
                  r.upperMethod,
                  kVideoArchiveMarksManifestKind,
                  read: host.getVideoArchiveMarkManifest,
                  merge: host.mergeVideoArchiveMarkManifest,
                ),
          ),
        ],
      ),
      // 在线源条目清单（拍板台 mY5VWg1nD-）。
      _HostModule(
        'libraryOnlineItems',
        capabilities: <InterconnectCapability>[
          _liveFeature(
            _syncCapability(SyncKindId.onlineLibrary),
            f.onlineItems,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _of(
            _syncPath(SyncKindId.onlineLibrary),
            f.onlineItems,
            (InterconnectRequest r, OnlineLibrarySyncHost host) =>
                _handleLibraryOnlineItems(r.raw, r.upperMethod, host),
          ),
        ],
      ),
      // 删除墓碑列举。老 host 无此位 → client 遇 404 时提示升级对端；有位但 false → 不叫用户去升级。
      _HostModule(
        'tombstones',
        capabilities: <InterconnectCapability>[
          _liveFeature(
            _syncCapability(SyncKindId.deletionTombstones),
            f.tombstones,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _of(
            _syncPath(SyncKindId.deletionTombstones),
            f.tombstones,
            (InterconnectRequest r, DeletionTombstoneHost host) =>
                _handleTombstones(
                  r.upperMethod,
                  host,
                  receiptClock:
                      r.raw.url.queryParameters['receiptClock'] == '1',
                ),
          ),
        ],
      ),
      // 聚合清单 / 活动 / 收藏集（没有自己的能力位：随 `liveLibrary` 一起存在）。
      _HostModule(
        'libraryState',
        routes: <InterconnectRoute<Object?>>[
          _of(
            _syncPath(SyncKindId.aggregate),
            f.library,
            (InterconnectRequest r, FushiLibraryHostService svc) =>
                _handleLibraryAggregate(r.raw, r.upperMethod, r.path, svc),
          ),
          _of(
            const InterconnectPath.exact('/api/library/activity'),
            f.library,
            (InterconnectRequest r, FushiLibraryHostService svc) =>
                _handleLibraryActivity(r.raw, r.upperMethod, svc),
          ),
          _of(
            _syncPath(SyncKindId.collections),
            f.library,
            (InterconnectRequest r, FushiLibraryHostService svc) =>
                _handleLibraryManifest(
                  r.raw,
                  r.upperMethod,
                  kCollectionsManifestKind,
                  read: svc.getCollectionManifest,
                  merge: svc.mergeCollectionManifest,
                ),
          ),
        ],
      ),
      // 统一流票（设计 2026-11-23 §4.3）：签发 / 释放要 Basic，取流免 Basic（门是 URL 里的短时票，签发凭据
      // 被吊销即作废）。
      _HostModule(
        'libraryMediaStreams',
        routes: <InterconnectRoute<Object?>>[
          _gated(
            const InterconnectPath.exact(kLibraryMediaStreamPath),
            InterconnectGate.ticket<_MediaStreamAccess>(
              '统一流票',
              _admitLibraryMediaStream,
            ),
            (InterconnectRequest r, InterconnectTicket<_MediaStreamAccess> t) =>
                _serveLibraryMediaStream(r.raw, t.grant),
            methods: _kGetHead,
          ),
          _gated(
            const InterconnectPath.exact(kLibraryMediaStreamUrlPath),
            InterconnectGate.credential(),
            (InterconnectRequest r, InterconnectCaller caller) =>
                _issueLibraryMediaStream(r.raw, caller),
            methods: _kPost,
          ),
          _gated(
            const InterconnectPath.exact(kLibraryMediaStreamReleasePath),
            InterconnectGate.credential(),
            (InterconnectRequest r, InterconnectCaller caller) async =>
                _releaseLibraryMediaStream(r.raw, caller),
            methods: _kPost,
          ),
        ],
      ),
      _HostModule(
        'serviceConfig',
        capabilities: <InterconnectCapability>[
          _liveFeature(
            _syncCapability(SyncKindId.serviceConfig),
            f.serviceConfig,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _on(
            _syncPath(SyncKindId.serviceConfig),
            f.serviceConfig,
            InterconnectGate.pairedPeer(),
            (
              InterconnectRequest r,
              InterconnectPairedCaller _,
              InterconnectServiceConfigHost host,
            ) => _handleInterconnectServiceConfig(host),
            methods: _kGet,
          ),
        ],
      ),
      // 互联「来源共享」（服务器来源 + 插件包）：必须 TLS +「我的设备」；host 开关由 handler 判。
      _HostModule(
        'sourceShare',
        capabilities: <InterconnectCapability>[
          _liveFeature(_syncCapability(SyncKindId.sourceShare), f.sourceShare),
        ],
        routes: <InterconnectRoute<Object?>>[
          _on(
            _syncPath(SyncKindId.sourceShare),
            f.sourceShare,
            sourceShareOwner,
            (
              InterconnectRequest r,
              InterconnectOwnerCaller _,
              InterconnectSourceShareHost host,
            ) => _handleSourceShareCatalog(host),
            methods: _kGet,
          ),
          _on(
            const InterconnectPath.exact(kInterconnectSourceSharePackagePath),
            f.sourceShare,
            sourceShareOwner,
            (
              InterconnectRequest r,
              InterconnectOwnerCaller _,
              InterconnectSourceShareHost host,
            ) => _handleSourceSharePackage(r.raw, host),
            methods: _kGet,
          ),
        ],
      ),
      // 互联「插件中继」（替没有插件运行时的「我的设备」代跑插件）：同来源共享，必须 TLS +「我的设备」。
      _HostModule(
        'pluginRelay',
        capabilities: <InterconnectCapability>[
          _liveFeature(const <String>[
            kInterconnectPluginRelayFeature,
          ], f.pluginRelay),
        ],
        routes: <InterconnectRoute<Object?>>[
          _on(
            const InterconnectPath.exact(kInterconnectPluginRelayPath),
            f.pluginRelay,
            pluginRelayOwner,
            (
              InterconnectRequest r,
              InterconnectOwnerCaller caller,
              InterconnectPluginRelayHost host,
            ) => _handlePluginRelayCatalog(r.raw, caller, host),
            methods: _kGet,
          ),
          _on(
            const InterconnectPath.exact(kInterconnectPluginRelayInvokePath),
            f.pluginRelay,
            pluginRelayOwner,
            (
              InterconnectRequest r,
              InterconnectOwnerCaller caller,
              InterconnectPluginRelayHost host,
            ) => _handlePluginRelayInvoke(r.raw, caller, host),
            methods: _kPost,
          ),
          _on(
            const InterconnectPath.exact(kInterconnectPluginRelayCoversPath),
            f.pluginRelay,
            pluginRelayOwner,
            (
              InterconnectRequest r,
              InterconnectOwnerCaller caller,
              InterconnectPluginRelayHost host,
            ) => _handlePluginRelayCovers(r.raw, caller, host),
            methods: _kPost,
          ),
          _on(
            const InterconnectPath.exact(kInterconnectPluginRelayMediaPath),
            f.pluginRelay,
            pluginRelayOwner,
            (
              InterconnectRequest r,
              InterconnectOwnerCaller caller,
              InterconnectPluginRelayHost host,
            ) => _handlePluginRelayMedia(r.raw, caller, host),
            methods: _kPost,
          ),
          // 插件中继的媒体流：播放器拿裸 URL 取流；门是路径里的流票，校验时现查签发凭据仍是已配对的
          // 「我的设备」。「装没装 / 要 TLS」与上面几条读同一份 `pluginRelay` 声明。
          _on(
            const InterconnectPath.where(
              kInterconnectPluginRelayPath,
              _isPluginRelayStreamPath,
            ),
            f.pluginRelay,
            InterconnectGate.ticket<_PluginRelayStream>(
              '插件中继流票',
              _admitPluginRelayStream,
            ),
            (
              InterconnectRequest r,
              InterconnectTicket<_PluginRelayStream> t,
              InterconnectPluginRelayHost host,
            ) => _servePluginRelayStream(r.raw, t.grant, host),
            methods: _kGetHead,
          ),
          // 上面几条路径上别的方法 → 405；子树里其余的路径不是端点 → 404（都不落进 WebDAV 文件树）。
          for (final InterconnectPath path in const <InterconnectPath>[
            InterconnectPath.exact(kInterconnectPluginRelayPath),
            InterconnectPath.exact(kInterconnectPluginRelayInvokePath),
            InterconnectPath.exact(kInterconnectPluginRelayCoversPath),
            InterconnectPath.exact(kInterconnectPluginRelayMediaPath),
            InterconnectPath.where(
              kInterconnectPluginRelayPath,
              _isPluginRelayStreamPath,
            ),
          ])
            _otherMethods(path),
          _route(
            const InterconnectPath.subtree(kInterconnectPluginRelayPath),
            (InterconnectRequest r) async =>
                shelf.Response.notFound('Unknown plugin relay route'),
          ),
        ],
      ),
      // 互联「配置文件」（Profile）双向搬运：与 serviceConfig 同门槛（必须 TLS）。能力位只说「懂这个端点」，
      // 端点还会再查用户开关，关着时回 403。
      _HostModule(
        'profileTransfer',
        capabilities: <InterconnectCapability>[
          _liveFeature(const <String>['profileTransfer'], f.profile),
        ],
        routes: <InterconnectRoute<Object?>>[
          _on(
            const InterconnectPath.exact(kInterconnectProfilePath),
            f.profile,
            InterconnectGate.pairedPeer(),
            (
              InterconnectRequest r,
              InterconnectPairedCaller _,
              InterconnectProfileHost host,
            ) => _handleInterconnectProfile(r.raw, r.upperMethod, host),
            methods: const <String>{'GET', 'PUT'},
          ),
        ],
      ),
      // 配对、探活、能力表与地址集（TODO-961 M1 能力协商：老 client 读不到也不崩）。
      _HostModule(
        'pairing',
        capabilities: <InterconnectCapability>[
          InterconnectCapability(
            'tls',
            () => <String, dynamic>{
              'enabled': _securityContext != null,
              if (_hostFingerprint != null) 'fingerprint': _hostFingerprint,
            },
          ),
          InterconnectCapability(
            'pairing',
            () => <String, dynamic>{'v2': true},
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          // 配对：client 还没有 token——这正是它在获取的东西。门是 handler 里的配对窗口 / PIN proof +
          // host 人工确认（TODO-961 M1）。
          _gated(
            const InterconnectPath.exact('/api/pair'),
            InterconnectGate.pairingBootstrap,
            (InterconnectRequest r, InterconnectAnonymous _) =>
                _handlePair(r.raw),
            methods: _kPost,
          ),
          _gated(
            const InterconnectPath.exact('/api/pair/v2'),
            InterconnectGate.pairingBootstrap,
            (InterconnectRequest r, InterconnectAnonymous _) =>
                _handlePairV2(r.raw),
            methods: _kPost,
          ),
          _gated(
            const InterconnectPath.exact('/api/pair/v2/confirm'),
            InterconnectGate.pairingBootstrap,
            (InterconnectRequest r, InterconnectAnonymous _) =>
                _handlePairConfirm(r.raw),
            methods: _kPost,
          ),
          // TODO-963 M2：无鉴权轻量探测（配对前确认地址可达 + 取能力 / 指纹做 TOFU），只读。
          _gated(
            const InterconnectPath.exact('/api/ping'),
            InterconnectGate.reachabilityProbe,
            (InterconnectRequest r, InterconnectAnonymous _) async =>
                _handlePing(),
            methods: _kGet,
          ),
          _gated(
            const InterconnectPath.exact('/api/capabilities'),
            InterconnectGate.credential(),
            (InterconnectRequest r, InterconnectCaller caller) =>
                _capabilitiesRoute(caller),
            methods: _kGet,
          ),
          _of(
            const InterconnectPath.exact('/api/host/addresses'),
            f.hostIdentity,
            (InterconnectRequest r, String id) => _handleHostAddresses(id),
            methods: _kGet,
          ),
        ],
      ),
      _HostModule(
        'videoRemote',
        capabilities: <InterconnectCapability>[
          InterconnectCapability.feature(
            const <String>['videoRemoteControlV1'],
            f.videoRemote,
            encode: _trueOrAbsent,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          // 独占遥控权必须绑在已配对凭据上：body 里的 peerId 和 Basic 用户名都不是经过认证的身份。
          _on(
            const InterconnectPath.under('/api/video-remote/'),
            f.videoRemote,
            InterconnectGate.pairedPeer(),
            (
              InterconnectRequest r,
              InterconnectPairedCaller caller,
              VideoRemoteService service,
            ) => _handleVideoRemote(r.raw, r.path, caller, service),
            methods: _kPost,
          ),
        ],
      ),
      // 「跟随已配对设备自动登录 Fushi 账户」：必须 TLS +「我的设备」；host 开关由 handler 判。
      _HostModule(
        'leaderboardLink',
        capabilities: <InterconnectCapability>[
          InterconnectCapability.feature(
            const <String>[kInterconnectLeaderboardLinkCapability],
            f.leaderboardLink,
            encode: _trueOrAbsent,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _on(
            const InterconnectPath.exact(kInterconnectLeaderboardLinkPath),
            f.leaderboardLink,
            leaderboardLinkOwner,
            (
              InterconnectRequest r,
              InterconnectOwnerCaller _,
              InterconnectLeaderboardLinkHost host,
            ) => _handleInterconnectLeaderboardLink(r.raw, host),
            methods: _kPost,
          ),
        ],
      ),
      // 远程复习库：已配对设备不下载卡组，直接在本机的复习库上复习。两代能力名同有同无（V2 是真端点，
      // V1 只是拒绝桩）：一项声明、provider 只取一次。
      _HostModule(
        'srsRemoteStore',
        capabilities: <InterconnectCapability>[
          InterconnectCapability.feature(
            const <String>[
              kSrsRemoteStoreCapabilityV2,
              kSrsRemoteStoreCapability,
            ],
            f.srsRemoteStore,
            encode: _trueOrAbsent,
          ),
          // 线格式的代号：客户端据此在连之前就知道该升级哪一边（没有这个键的是第 4 代主机）。
          InterconnectCapability.feature(
            const <String>[kSrsRemoteWireGenerationCapability],
            f.srsRemoteStore,
            encode: (bool on) => on ? kSrsRemoteWireGeneration : null,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          // 永久删除：只认已配对设备自己的口令，逐台授权由服务现查（拍板 design-srs-remote-purge）。
          _on(
            const InterconnectPath.exact(kSrsRemotePurgePath),
            f.srsRemotePurge,
            InterconnectGate.pairedPeer(),
            (
              InterconnectRequest r,
              InterconnectPairedCaller peer,
              SrsRemoteStoreService review,
            ) => handleSrsRemotePurgeRequest(
              review,
              r.raw,
              peerToken: peer.peerToken,
            ),
            methods: const <String>{'GET', 'POST'},
          ),
          // V2 的「复习关着」是协议里的业务状态，不是「没装」：回 503 + 机读码，新客户端据「404 而没有
          // 这个机读码」判断对端是不认 V2 的旧主机，两者不能混。所以这条路由不挂功能声明，由 handler 回
          // 协议规定的那一种。
          _route(const InterconnectPath.under(kSrsRemoteStoreV2PathPrefix), (
            InterconnectRequest r,
          ) async {
            final SrsRemoteStoreService? review = f.srsRemoteStore.resolve();
            return review == null
                ? _srsRemoteStoreUnavailable()
                : handleSrsRemoteStoreRequest(
                    review,
                    r.raw,
                    r.upperMethod,
                    r.path,
                  );
          }),
          _of(
            const InterconnectPath.under(kSrsRemoteStorePathPrefix),
            f.srsRemoteStore,
            (InterconnectRequest r, SrsRemoteStoreService review) =>
                handleSrsRemoteStoreRequest(
                  review,
                  r.raw,
                  r.upperMethod,
                  r.path,
                ),
          ),
        ],
      ),
      // 截屏识字（Steam Deck 游戏内识字等）：处理逻辑在 fushi_screen_ocr_host.dart。
      _HostModule(
        'screenOcr',
        capabilities: <InterconnectCapability>[
          InterconnectCapability(
            kScreenOcrCapability,
            () async => _trueOrAbsent(await _screenOcr?.isAvailable() ?? false),
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _of(
            const InterconnectPath.exact(kScreenOcrPath),
            f.screenOcr,
            (InterconnectRequest r, ScreenOcrHost host) => host.handle(r.raw),
          ),
        ],
      ),
      _HostModule(
        'aiRelay',
        capabilities: <InterconnectCapability>[
          InterconnectCapability(
            kAiRelayCapability,
            () => _trueOrAbsent(_aiRelayAdvertised),
          ),
          InterconnectCapability(
            kAiRelayHeartbeatCapability,
            () => _trueOrAbsent(_aiRelayAdvertised),
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _of(
            const InterconnectPath.under(kAiRelayPathPrefix),
            f.aiRelay,
            (InterconnectRequest r, AiRelayHostService relay) =>
                handleAiRelayRequest(
                  relay,
                  r.raw,
                  r.upperMethod,
                  r.path,
                  enabled: readInterconnectAiRelayEnabled(_prefs),
                ),
          ),
        ],
      ),
    ];
  }

  /// 复习同步快速通道（设计 §6.3）：令牌变了立刻回，没变挂到下一次写入或超时。`own`：这段推进全是提问的
  /// 这台设备自己写 head 引起的（BUG-4382，见 [SrsChangePoll.ownOnly]）。
  Future<shelf.Response> _handleSrsChanges(
    shelf.Request request,
    InterconnectCaller caller,
  ) async {
    final SrsChangePoll poll = await srsChanges.poll(
      int.tryParse(request.url.queryParameters['after'] ?? ''),
      // 「是不是自己写的」按设备 token 比（已配对设备的专属口令与 `legacy-` 行 token 都是每台设备一枚）；
      // 只有共享口令多台设备共用、分不出是谁。这里要的是「哪台设备」，不是已配对设备信任级。
      reader: caller.deviceToken,
    );
    return jsonResponse(<String, dynamic>{
      'token': poll.token,
      'own': poll.ownOnly,
    });
  }

  /// 远程复习库 V2「复习关着」：协议规定的 503 + 机读码（见端点表上这条路由的注释）。
  shelf.Response _srsRemoteStoreUnavailable() => shelf.Response(
    503,
    body: jsonEncode(<String, dynamic>{
      'error': SrsRemoteStoreError.unavailable,
    }),
    headers: const <String, String>{'Content-Type': 'application/json'},
  );

  shelf.Response _handleExtensionStatus() {
    final ExtensionPopupAppearance? appearance = _extensionPopupAppearance;
    return jsonResponse(<String, dynamic>{
      'app': 'fushi',
      'ready': true,
      'port': port,
      // BUG-4394：能力位——扩展见到它才把词典图片 URL 的 token 换成派生 key。
      'dictionaryMediaKey': kDictionaryMediaKeyScheme,
      // 扩展界面语言跟随 host（与 app FushiApiServer 的 `locale` 同一字段）。
      if (appearance != null) 'locale': appearance.appLocale,
      // 这台 host 是什么（无头服务端回 `server`；app 当 host 时没接这个槽位，缺键）。
      'hostKind': ?appearance?.hostKind,
    });
  }

  /// `POST /api/extension/popup-size {maxWidth, maxHeight}`：扩展拖角 / 设置页改弹窗尺寸后
  /// 回写（与 app `FushiExtensionApiCore` 同一请求 / 响应形状）。下次查词的 `theme` 带回新值。
  Future<shelf.Response> _handleExtensionPopupSize(
    shelf.Request request,
  ) async {
    final ExtensionPopupAppearance? appearance = _extensionPopupAppearance;
    if (appearance == null) return shelf.Response.notFound('Not found');
    final Map<String, dynamic>? body = await readJsonObjectBody(request);
    if (body == null) return shelf.Response(400, body: 'Invalid JSON');
    final Object? w = body['maxWidth'];
    final Object? h = body['maxHeight'];
    if (w is! num || h is! num) {
      return shelf.Response(400, body: 'Missing maxWidth/maxHeight');
    }
    await appearance.applyPopupSize(w.toDouble(), h.toDouble());
    return jsonResponse(<String, dynamic>{'ok': true});
  }
}
