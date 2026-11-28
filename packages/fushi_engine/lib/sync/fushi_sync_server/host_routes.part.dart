part of '../fushi_sync_server.dart';

/// 互联 host 的端点表（架构重构 A1）：服务器本体自带的每类功能各是一个 [InterconnectHostModule]，与经构造参数
/// 注入的模块排进同一张 [InterconnectModuleTable]。鉴权豁免、分发、`/api/capabilities` 都只读这张表；
/// `_handleRequest` 里不再有路径分支，表里没有的路径才落进 WebDAV 文件树。
///
/// **模块顺序就是 `/api/capabilities` 的顶层键序**（`interconnect_host_surface_test.dart` 逐字节钉住）。
/// 新功能：写一个模块（或在这里加一项），能力位、免 Basic 与否、方法集都在它自己的声明里，不再改别处。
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

/// `liveLibrary` 能力分组：成员即线上键序，每个成员由下面恰好一个库模块提供。
const InterconnectCapabilityGroup _kLiveLibraryGroup =
    InterconnectCapabilityGroup('liveLibrary', <String>[
      'dictionaries',
      'books',
      'audio',
      kLiveLibraryLocalAudioContentIdCapability,
      'videos',
      'manga',
      'videoMetadata',
      'tags',
      kLiveLibraryPdfBooksCapability,
      'mediaLinks',
      kLiveLibraryOnlineItemsCapability,
      kLiveLibraryStreamVideosCapability,
      kLiveLibraryDeletionTombstonesCapability,
      kLiveLibraryVideoDeletionCapability,
      'videoTranscode',
      'videoSubtitleDefault',
      'videoSubtitleDefaultEpisode',
      'videoSubtitleClear',
      kVideoSidecarSubtitlesCapability,
      kVideoSidecarAudioCapability,
      kDiscShareCapability,
      kVideoClipExportCapability,
      kVideoClipAudioDiscTitleCapability,
      kVideoClipAudioDiscTitleAngleCapability,
      kVideoClipAudioDiscTitleDvdCapability,
      kVideoClipAudioDiscTitleDvdAngleCapability,
      'videoSubtitleBackfill',
      'videoGraphicSubtitleTrack',
      'videoMetadataOrdering',
      'serviceConfig',
      kInterconnectSourceShareFeature,
      kInterconnectPluginRelayFeature,
      'profileTransfer',
    ]);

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

/// [path] 上「前面的路由没受理的方法」：带了凭据回 405。写在同一路径的具名方法路由之后、更宽的子树
/// 路由之前，免得别的方法落进子树 handler。
InterconnectRoute<InterconnectCaller> _otherMethods(InterconnectPath path) =>
    _route(
      path,
      (InterconnectRequest r) async =>
          interconnectDenialResponse(InterconnectDenial.methodNotAllowed),
    );

InterconnectCapability _live(String key, FutureOr<Object?> Function() value) =>
    InterconnectCapability.member(_kLiveLibraryGroup, key, value);

/// 从门派生的 `liveLibrary` 能力位（要 TLS 的功能：明文下不声明）。
InterconnectCapability _liveGate(String key, InterconnectGate<Object?> gate) =>
    InterconnectCapability.gate(key, gate, group: _kLiveLibraryGroup);

/// 同有同无的几个 `liveLibrary` 键：一次求值写进每一个。
InterconnectCapability _liveAll(
  List<String> keys,
  FutureOr<Object?> Function() value,
) => InterconnectCapability.members(_kLiveLibraryGroup, keys, value);

const Set<String> _kGet = <String>{'GET'};
const Set<String> _kGetHead = <String>{'GET', 'HEAD'};
const Set<String> _kPost = <String>{'POST'};

extension _FushiSyncServerHostRoutes on FushiSyncServer {
  /// 完整模块表的顺序。[injected] 是构造参数带进来的模块（漫画 OCR、任务、代下载、BT 引擎、订阅、助手、
  /// `modules`、章级进度），排在 `srsChangesV1` 之后、`lookup` 之前——与迁移前的键序相同。
  List<InterconnectHostModule> _hostModules(
    List<InterconnectHostModule> injected,
  ) {
    bool lib() => _libraryService != null;
    // 带门的功能：门只声明一次，路由与能力位都引用它（明文下拒 ⇔ 明文下不声明）。
    final InterconnectGate<InterconnectPairedCaller> gameStreamGate =
        InterconnectGate.pairedPeer(
          available: () => _gameStreamService != null,
          // WebRTC 的 DTLS-SRTP 机密性全靠信令通道的完整性：明文 HTTP 上路径中的攻击者换掉 answer 里的
          // `a=fingerprint` 就成了真正的对端（游戏画面、回环音频、往 host 游戏窗口注入输入）。TLS 在这里是
          // 信任链的根。
          tlsRequired: true,
        );
    final InterconnectGate<InterconnectPairedCaller> hostUpdateGate =
        InterconnectGate.pairedPeer(available: () => hostSelfUpdater != null);
    // 载荷带 API key 与连接凭据：必须 HTTPS + 已配对设备自己的 token，没有写方法。
    final InterconnectGate<InterconnectPairedCaller> serviceConfigGate =
        InterconnectGate.pairedPeer(
          available: () => _libraryService is InterconnectServiceConfigHost,
          tlsRequired: true,
        );
    // 载荷是用户的整套设置：同 serviceConfig 的门；host 侧用户开关由 handler 判（关着回 403）。
    final InterconnectGate<InterconnectPairedCaller> profileGate =
        InterconnectGate.pairedPeer(
          available: () => _libraryService is InterconnectProfileHost,
          tlsRequired: true,
        );
    // 载荷带服务器密码 / API key 与插件包：必须 HTTPS +「我的设备」。
    final InterconnectGate<InterconnectOwnerCaller> sourceShareGate =
        InterconnectGate.ownerDevice(
          isOwner: (String peerToken) async =>
              await sourceShareHost?.isOwnerDevicePeer(peerToken) ?? false,
          available: () => sourceShareHost != null,
          tlsRequired: true,
        );
    final InterconnectGate<InterconnectOwnerCaller> pluginRelayGate =
        InterconnectGate.ownerDevice(
          isOwner: _isPluginRelayOwner,
          available: () => pluginRelayHost != null,
          tlsRequired: true,
        );
    final InterconnectGate<InterconnectOwnerCaller> leaderboardLinkGate =
        InterconnectGate.ownerDevice(
          isOwner: (String peerToken) async =>
              await leaderboardLinkHost?.isOwnerDevicePeer(peerToken) ?? false,
          available: () => leaderboardLinkHost != null,
          tlsRequired: true,
        );
    // 独占遥控权必须绑在已配对凭据上：body 里的 peerId 和 Basic 用户名都不是经过认证的身份。
    final InterconnectGate<InterconnectPairedCaller> videoRemoteGate =
        InterconnectGate.pairedPeer(
          available: () => _videoRemoteService != null,
        );
    return <InterconnectHostModule>[
      // 复习同步的长轮询通知与参与状态。老 host 没有 `srsChangesV1`，客户端只按定时同步。
      _HostModule(
        'srsChanges',
        capabilities: <InterconnectCapability>[
          InterconnectCapability('srsChangesV1', () => true),
        ],
        routes: <InterconnectRoute<Object?>>[
          _route(
            const InterconnectPath.exact('/api/srs/changes'),
            (InterconnectRequest r) => _handleSrsChanges(r.raw),
            methods: _kGet,
          ),
          _route(
            const InterconnectPath.exact(kSrsSyncStatusPath),
            (InterconnectRequest r) async => _handleSrsSyncStatus(),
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
              'dictionary': _remoteLookupService != null,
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
          _route(
            const InterconnectPath.under('/api/lookup/'),
            (InterconnectRequest r) =>
                _handleLookupApi(r.raw, r.upperMethod, r.path),
          ),
          // TODO-1215：词典媒体由网页 <img src> 取，带不了 Authorization，改用 query 凭据；无效 / 缺省的
          // query 凭据落到 Basic（app 内 / Basic 客户端照常用）。
          _gated(
            const InterconnectPath.exact('/api/media/dictionary'),
            InterconnectGate.queryTicketOrCredential(
              _dictionaryMediaTokenValid,
            ),
            (InterconnectRequest r, InterconnectCaller? _) async =>
                _handleDictionaryMedia(r.raw, r.upperMethod == 'HEAD'),
            methods: _kGetHead,
          ),
          _route(
            const InterconnectPath.exact('/api/extension/status'),
            (InterconnectRequest r) async => _handleExtensionStatus(),
            methods: _kPost,
          ),
        ],
      ),
      // 制卡（含 Anki 笔记类型 / 来源笔记 / 媒体去重 / 查重）。
      _HostModule(
        'mining',
        capabilities: <InterconnectCapability>[
          InterconnectCapability(
            'mining',
            () => activeRemoteMiningService(_miningService) != null,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _route(
            const InterconnectPath.exact('/api/mine'),
            (InterconnectRequest r) => _lookupRoutes.handleMine(r.raw),
            methods: _kPost,
          ),
          // POST 与其它 /api/mine* 一致：客户端走同一条带钉扎的互联 POST 传输（请求体为空对象）。
          _route(
            const InterconnectPath.exact('/api/mine/targets'),
            (InterconnectRequest r) => _lookupRoutes.handleMiningTargets(r.raw),
            methods: _kPost,
          ),
          _route(
            const InterconnectPath.exact('/api/mine/forward'),
            (InterconnectRequest r) => _lookupRoutes.handleMineForward(r.raw),
            methods: _kPost,
          ),
          _route(
            const InterconnectPath.under('/api/anki/note-type/'),
            (InterconnectRequest r) =>
                _lookupRoutes.handleAnkiNoteType(r.raw, r.path),
            methods: _kPost,
          ),
          _route(
            const InterconnectPath.under('/api/anki/source/'),
            (InterconnectRequest r) =>
                _lookupRoutes.handleSourceNote(r.raw, r.path),
            methods: _kPost,
          ),
          _route(
            const InterconnectPath.under('/api/anki/media/dedup/'),
            (InterconnectRequest r) => _handleAnkiMediaDedup(r.raw, r.path),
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
          InterconnectCapability.gate(
            'gameStream',
            gameStreamGate,
            advertiseWithoutTls: true,
          ),
        ],
        // 路径只登记在 [GameStreamEndpoint]（串流服务按同一个枚举分发）：这里不另抄一份。
        routes: <InterconnectRoute<Object?>>[
          for (final GameStreamEndpoint endpoint in GameStreamEndpoint.values)
            _gated(
              endpoint.pattern,
              gameStreamGate,
              (InterconnectRequest r, InterconnectPairedCaller caller) =>
                  _handleGameStream(r.raw, r.upperMethod, r.path, caller),
            ),
        ],
      ),
      // 远程更新 host（反馈 Pp8XPyve0N）：client 据此决定是否显示「主机版本」行。只收已配对设备自己的
      // token（共享 token 不收）；不按信任区拒（反馈 d639PMD5mS）。
      _HostModule(
        'hostUpdate',
        capabilities: <InterconnectCapability>[
          InterconnectCapability.gate('hostUpdate', hostUpdateGate),
        ],
        routes: <InterconnectRoute<Object?>>[
          _gated(
            const InterconnectPath.exact(kHostUpdatePath),
            hostUpdateGate,
            (InterconnectRequest r, InterconnectPairedCaller caller) =>
                _handleHostUpdate(r.raw, r.upperMethod, caller),
            methods: const <String>{'GET', 'POST'},
          ),
        ],
      ),
      // 互联文件箱的同步根树列举（BUG-3743）：PROPFIND `Depth: infinity` 完整列出的层数。WebDAV 树本身是
      // 表外的兜底（`_handleRequest` 末尾），这里只声明它的能力位。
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
        capabilities: <InterconnectCapability>[_live('dictionaries', lib)],
        routes: <InterconnectRoute<Object?>>[
          _route(
            const InterconnectPath.subtree('/api/library/dictionaries'),
            (InterconnectRequest r) =>
                _handleLibraryDictionaries(r.raw, r.upperMethod, r.path),
          ),
        ],
      ),
      _HostModule(
        'libraryBooks',
        capabilities: <InterconnectCapability>[
          _live('books', lib),
          // 能否收下对端推来的 PDF 书（反馈 Jq1_ujHa4t）。老 host 无此字段 → client 不推 PDF。
          _live(kLiveLibraryPdfBooksCapability, () {
            return switch (_libraryService) {
              final PdfBookImportHost host => host.acceptsPdfBooks,
              _ => false,
            };
          }),
        ],
        routes: <InterconnectRoute<Object?>>[
          _route(
            const InterconnectPath.exact(kBookProgressBatchPath),
            (InterconnectRequest r) =>
                _handleLibraryBookProgressBatch(r.upperMethod),
          ),
          _route(
            const InterconnectPath.subtree('/api/library/books'),
            (InterconnectRequest r) =>
                _handleLibraryBooks(r.raw, r.upperMethod, r.path),
          ),
        ],
      ),
      _HostModule(
        'libraryLocalAudio',
        capabilities: <InterconnectCapability>[
          // `localAudioContentIdV2`：本地音频清单带内容身份 contentId、单项端点认 contentId（拍板 pr3481）。
          _liveAll(const <String>[
            'audio',
            kLiveLibraryLocalAudioContentIdCapability,
          ], lib),
        ],
        routes: <InterconnectRoute<Object?>>[
          _route(
            const InterconnectPath.subtree('/api/library/localaudio'),
            (InterconnectRequest r) =>
                _handleLibraryLocalAudio(r.raw, r.upperMethod, r.path),
          ),
        ],
      ),
      _HostModule(
        'libraryAudiobooks',
        routes: <InterconnectRoute<Object?>>[
          _route(
            const InterconnectPath.subtree('/api/library/audiobooks'),
            (InterconnectRequest r) =>
                _handleLibraryAudiobooks(r.raw, r.upperMethod, r.path),
          ),
        ],
      ),
      _HostModule(
        'libraryVideos',
        capabilities: <InterconnectCapability>[
          _live('videos', lib),
          // 流媒体书注册（`PUT /api/library/videos/<id>/streamentry`，拍板台 Z2OhxAjKVv）。
          _live(
            kLiveLibraryStreamVideosCapability,
            () => _libraryService is StreamVideoSyncHost,
          ),
          // 视频删除（`DELETE /api/library/videos/<id>`）。有位但 false → 不叫用户去升级对端。
          _live(
            kLiveLibraryVideoDeletionCapability,
            () => _libraryService is VideoDeletionHost,
          ),
          // 弱网实时转码：随用户开关与本机 ffmpeg 可用性实时变化；最终真相仍是 `/streamurl` 的 `transcoded`。
          _live('videoTranscode', () => lib() && _videoTranscodeEnabled),
          // 「设为这一集的默认字幕」（`X-Fushi-Subtitle-Default: 1`）。老 host 无此字段 → client 不上传
          // （BUG-2728）。`videoSubtitleDefaultEpisode` 是同一端点带 `?episode=N`：老 host 无此字段 →
          // client 对第 N 集不上传。
          _liveAll(const <String>[
            'videoSubtitleDefault',
            'videoSubtitleDefaultEpisode',
          ], () => _libraryService is VideoSubtitleDefaultHost),
          // `DELETE .../subtitle?which=` 与 `POST .../subtitle/backfill`。
          _live(
            'videoSubtitleClear',
            () => _libraryService is VideoSubtitleClearHost,
          ),
          // 列出一集的全部外挂字幕 + 按名下载（反馈 -CaVsioFhG）。
          _live(
            kVideoSidecarSubtitlesCapability,
            () => _libraryService is VideoSidecarSubtitleListHost,
          ),
          // 外挂音轨（`externalAudioTracks` + `.../sidecaraudio`，M9OEh1PeYH）。
          _live(
            kVideoSidecarAudioCapability,
            () => _libraryService is VideoSidecarAudioListHost,
          ),
          // 互联远端片段导出（`GET .../clipvideo`，反馈 6nBmSBj_2W）。
          _live(
            kVideoClipExportCapability,
            () => _libraryService is VideoClipExportHost,
          ),
          // `clipaudio?discTitle=`：按（盘, title）裁音频；角度成员路径、DVD title、DVD 角度三项同一实现。
          _liveAll(const <String>[
            kVideoClipAudioDiscTitleCapability,
            kVideoClipAudioDiscTitleAngleCapability,
            kVideoClipAudioDiscTitleDvdCapability,
            kVideoClipAudioDiscTitleDvdAngleCapability,
          ], () => _libraryService is VideoDiscTitleAudioHost),
          _live(
            'videoSubtitleBackfill',
            () => lib() && videoSubtitleBackfill != null,
          ),
          // 图形字幕整轨回传（`GET .../graphicsubtitle?embeddedStreamIndex=`）。
          _live(
            'videoGraphicSubtitleTrack',
            () => lib() && graphicSubtitleTrackExporter != null,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          // 视频流 / HLS / 蓝光码流 / 外挂音轨：media_kit 拿裸 URL 播放，门是 URL 里的短时流 token。
          _gated(
            const InterconnectPath.where(
              '/api/library/videos',
              _isVideoStreamPath,
            ),
            InterconnectGate.ticket<_VideoStreamToken>(
              '视频流 token',
              _admitVideoStream,
              available: lib,
            ),
            (InterconnectRequest r, InterconnectTicket<_VideoStreamToken> t) =>
                _serveVideoStream(r.raw, r.path, t.grant),
            methods: _kGet,
          ),
          // 取流路径只有 GET：别的方法不落进下面的子树 handler。
          _otherMethods(
            const InterconnectPath.where(
              '/api/library/videos',
              _isVideoStreamPath,
            ),
          ),
          _gated(
            const InterconnectPath.subtree('/api/library/videos'),
            InterconnectGate.credential(),
            (InterconnectRequest r, InterconnectCaller caller) =>
                _handleLibraryVideos(r.raw, r.upperMethod, r.path, caller),
          ),
        ],
      ),
      // 远端原盘的只读盘目录（整盘下载 + 流式原盘菜单）。
      _HostModule(
        'libraryDiscShare',
        capabilities: <InterconnectCapability>[
          _live(
            kDiscShareCapability,
            () => _libraryService is VideoDiscShareHost,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          // libbluray / libdvdnav 在 libmpv 里直接取文件，带不了 Authorization；门是路径里的会话 token
          // （按空闲过期；签发凭据被吊销即作废）。只有 GET：别的方法由表回 405。
          _gated(
            const InterconnectPath.under(kDiscShareRoutePrefix),
            InterconnectGate.ticket<DiscShareAccess>(
              '原盘会话 token',
              (InterconnectRequest r) => admitDiscShareRequest(
                _discShares,
                r.path,
                issuerValid: _issuerStillValid,
              ),
              available: () => _libraryService is VideoDiscShareHost,
            ),
            (InterconnectRequest r, InterconnectTicket<DiscShareAccess> t) =>
                serveDiscShareRequest(t.grant, r.raw),
            methods: _kGet,
          ),
        ],
      ),
      // 互联漫画源（按页在线阅读）。老 host 无此字段 → client 把这一行标成「对端版本过低」。
      _HostModule(
        'libraryManga',
        capabilities: <InterconnectCapability>[
          _live('manga', () => _libraryService is MangaLibraryHost),
        ],
        routes: <InterconnectRoute<Object?>>[
          _route(
            const InterconnectPath.under('/api/library/manga/'),
            (InterconnectRequest r) =>
                _handleLibraryManga(r.raw, r.upperMethod, r.path),
          ),
        ],
      ),
      // 视频刮削元数据同步 / 远程刮削 / 代刮回写，以及 TMDB 备选排序（`/metadata/episode-group*`）。
      _HostModule(
        'libraryVideoMetadata',
        capabilities: <InterconnectCapability>[
          _live('videoMetadata', () => _libraryService is VideoMetadataHost),
          _live(
            'videoMetadataOrdering',
            () => _libraryService is VideoMetadataOrderingHost,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _route(
            const InterconnectPath.subtree('/api/library/metadata'),
            (InterconnectRequest r) =>
                _handleLibraryVideoMetadata(r.raw, r.upperMethod, r.path),
          ),
        ],
      ),
      _HostModule(
        'libraryTags',
        capabilities: <InterconnectCapability>[
          _live('tags', () => _libraryService is TagSyncHost),
        ],
        routes: <InterconnectRoute<Object?>>[
          _route(
            const InterconnectPath.exact('/api/library/tags'),
            (InterconnectRequest r) => _handleLibraryTags(r.raw, r.upperMethod),
          ),
        ],
      ),
      _HostModule(
        'libraryMediaLinks',
        capabilities: <InterconnectCapability>[
          _live('mediaLinks', () => _libraryService is MediaLinkSyncHost),
        ],
        routes: <InterconnectRoute<Object?>>[
          _route(
            const InterconnectPath.exact('/api/library/media-links'),
            (InterconnectRequest r) =>
                _handleLibraryMediaLinks(r.raw, r.upperMethod),
          ),
        ],
      ),
      // 在线源条目清单（拍板台 mY5VWg1nD-）。
      _HostModule(
        'libraryOnlineItems',
        capabilities: <InterconnectCapability>[
          _live(
            kLiveLibraryOnlineItemsCapability,
            () => _libraryService is OnlineLibrarySyncHost,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _route(
            const InterconnectPath.exact(kOnlineLibraryItemsPath),
            (InterconnectRequest r) =>
                _handleLibraryOnlineItems(r.raw, r.upperMethod),
          ),
        ],
      ),
      // 删除墓碑列举。老 host 无此位 → client 遇 404 时提示升级对端；有位但 false → 不叫用户去升级。
      _HostModule(
        'tombstones',
        capabilities: <InterconnectCapability>[
          _live(
            kLiveLibraryDeletionTombstonesCapability,
            () => _libraryService is DeletionTombstoneHost,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _route(
            const InterconnectPath.exact('/api/tombstones'),
            (InterconnectRequest r) => _handleTombstones(r.raw, r.upperMethod),
          ),
        ],
      ),
      // 聚合清单 / 活动 / 收藏集（没有自己的能力位：随 `liveLibrary` 一起存在）。
      _HostModule(
        'libraryState',
        routes: <InterconnectRoute<Object?>>[
          _route(
            const InterconnectPath.exact('/api/library/aggregate'),
            (InterconnectRequest r) =>
                _handleLibraryAggregate(r.raw, r.upperMethod, r.path),
          ),
          _route(
            const InterconnectPath.exact('/api/library/activity'),
            (InterconnectRequest r) =>
                _handleLibraryActivity(r.raw, r.upperMethod),
          ),
          _route(
            const InterconnectPath.exact('/api/library/collections'),
            (InterconnectRequest r) =>
                _handleLibraryCollections(r.raw, r.upperMethod, r.path),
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
          _liveGate('serviceConfig', serviceConfigGate),
        ],
        routes: <InterconnectRoute<Object?>>[
          _gated(
            const InterconnectPath.exact('/api/interconnect/service-config'),
            serviceConfigGate,
            (InterconnectRequest r, InterconnectPairedCaller _) =>
                _handleInterconnectServiceConfig(),
            methods: _kGet,
          ),
        ],
      ),
      // 互联「来源共享」（服务器来源 + 插件包）：必须 TLS +「我的设备」；host 开关由 handler 判。
      _HostModule(
        'sourceShare',
        capabilities: <InterconnectCapability>[
          _liveGate(kInterconnectSourceShareFeature, sourceShareGate),
        ],
        routes: <InterconnectRoute<Object?>>[
          _gated(
            const InterconnectPath.exact(kInterconnectSourceSharePath),
            sourceShareGate,
            (InterconnectRequest r, InterconnectOwnerCaller _) =>
                _handleSourceShareCatalog(),
            methods: _kGet,
          ),
          _gated(
            const InterconnectPath.exact(kInterconnectSourceSharePackagePath),
            sourceShareGate,
            (InterconnectRequest r, InterconnectOwnerCaller _) =>
                _handleSourceSharePackage(r.raw),
            methods: _kGet,
          ),
        ],
      ),
      // 互联「插件中继」（替没有插件运行时的「我的设备」代跑插件）：同来源共享，必须 TLS +「我的设备」。
      _HostModule(
        'pluginRelay',
        capabilities: <InterconnectCapability>[
          _liveGate(kInterconnectPluginRelayFeature, pluginRelayGate),
        ],
        routes: <InterconnectRoute<Object?>>[
          _gated(
            const InterconnectPath.exact(kInterconnectPluginRelayPath),
            pluginRelayGate,
            (InterconnectRequest r, InterconnectOwnerCaller _) =>
                _handlePluginRelayCatalog(),
            methods: _kGet,
          ),
          _gated(
            const InterconnectPath.exact(kInterconnectPluginRelayInvokePath),
            pluginRelayGate,
            (InterconnectRequest r, InterconnectOwnerCaller _) =>
                _handlePluginRelayInvoke(r.raw),
            methods: _kPost,
          ),
          _gated(
            const InterconnectPath.exact(kInterconnectPluginRelayCoversPath),
            pluginRelayGate,
            (InterconnectRequest r, InterconnectOwnerCaller _) =>
                _handlePluginRelayCovers(r.raw),
            methods: _kPost,
          ),
          _gated(
            const InterconnectPath.exact(kInterconnectPluginRelayMediaPath),
            pluginRelayGate,
            (InterconnectRequest r, InterconnectOwnerCaller caller) =>
                _handlePluginRelayMedia(r.raw, caller),
            methods: _kPost,
          ),
          // 插件中继的媒体流：播放器拿裸 URL 取流；门是路径里的流票，校验时现查签发凭据仍是已配对的
          // 「我的设备」。
          _gated(
            const InterconnectPath.where(
              kInterconnectPluginRelayPath,
              _isPluginRelayStreamPath,
            ),
            InterconnectGate.ticket<InterconnectPluginRelayMediaTarget>(
              '插件中继流票',
              _admitPluginRelayStream,
              available: () => pluginRelayHost != null,
              tlsRequired: true,
            ),
            (
              InterconnectRequest r,
              InterconnectTicket<InterconnectPluginRelayMediaTarget> t,
            ) => _servePluginRelayStream(r.raw, t.grant),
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
          _liveGate('profileTransfer', profileGate),
        ],
        routes: <InterconnectRoute<Object?>>[
          _gated(
            const InterconnectPath.exact(kInterconnectProfilePath),
            profileGate,
            (InterconnectRequest r, InterconnectPairedCaller _) =>
                _handleInterconnectProfile(r.raw, r.upperMethod),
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
          _route(
            const InterconnectPath.exact('/api/capabilities'),
            (InterconnectRequest r) => _capabilitiesRoute(r.raw),
            methods: _kGet,
          ),
          _route(
            const InterconnectPath.exact('/api/host/addresses'),
            (InterconnectRequest r) => _handleHostAddresses(),
            methods: _kGet,
          ),
        ],
      ),
      _HostModule(
        'videoRemote',
        capabilities: <InterconnectCapability>[
          InterconnectCapability.gate(
            'videoRemoteControlV1',
            videoRemoteGate,
            encode: _trueOrAbsent,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _gated(
            const InterconnectPath.under('/api/video-remote/'),
            videoRemoteGate,
            (InterconnectRequest r, InterconnectPairedCaller caller) =>
                _handleVideoRemote(r.raw, r.path, caller),
            methods: _kPost,
          ),
        ],
      ),
      // 「跟随已配对设备自动登录 Fushi 账户」：必须 TLS +「我的设备」；host 开关由 handler 判。
      _HostModule(
        'leaderboardLink',
        capabilities: <InterconnectCapability>[
          InterconnectCapability.gate(
            kInterconnectLeaderboardLinkCapability,
            leaderboardLinkGate,
            encode: _trueOrAbsent,
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _gated(
            const InterconnectPath.exact(kInterconnectLeaderboardLinkPath),
            leaderboardLinkGate,
            (InterconnectRequest r, InterconnectOwnerCaller _) =>
                _handleInterconnectLeaderboardLink(r.raw),
            methods: _kPost,
          ),
        ],
      ),
      // 远程复习库：已配对设备不下载卡组，直接在本机的复习库上复习。两代能力名同有同无（V2 是真端点，
      // V1 只是拒绝桩）：一项声明、provider 只取一次。
      _HostModule(
        'srsRemoteStore',
        capabilities: <InterconnectCapability>[
          InterconnectCapability.keys(const <String>[
            kSrsRemoteStoreCapabilityV2,
            kSrsRemoteStoreCapability,
          ], () => _trueOrAbsent(srsRemoteStoreProvider?.call() != null)),
        ],
        routes: <InterconnectRoute<Object?>>[
          for (final String prefix in const <String>[
            kSrsRemoteStoreV2PathPrefix,
            kSrsRemoteStorePathPrefix,
          ])
            _route(
              InterconnectPath.under(prefix),
              (InterconnectRequest r) =>
                  _handleSrsRemoteStore(r.raw, r.upperMethod, r.path),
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
          _route(const InterconnectPath.exact(kScreenOcrPath), (
            InterconnectRequest r,
          ) async {
            final ScreenOcrHost? screenOcr = _screenOcr;
            if (screenOcr == null) {
              return shelf.Response.notFound('Screen OCR off');
            }
            return screenOcr.handle(r.raw);
          }),
        ],
      ),
      _HostModule(
        'aiRelay',
        capabilities: <InterconnectCapability>[
          InterconnectCapability(
            kAiRelayCapability,
            () => _trueOrAbsent(_aiRelayAdvertised),
          ),
        ],
        routes: <InterconnectRoute<Object?>>[
          _route(const InterconnectPath.under(kAiRelayPathPrefix), (
            InterconnectRequest r,
          ) async {
            final AiRelayHostService? relay = _aiRelay;
            if (relay == null) return shelf.Response.notFound('AI relay off');
            return handleAiRelayRequest(
              relay,
              r.raw,
              r.upperMethod,
              r.path,
              enabled: readInterconnectAiRelayEnabled(_prefs),
            );
          }),
        ],
      ),
    ];
  }

  /// 复习同步快速通道（设计 §6.3）：令牌变了立刻回，没变挂到下一次写入或超时。`own`：这段推进全是提问的
  /// 这台设备自己写 head 引起的（BUG-4382，见 [SrsChangePoll.ownOnly]）。
  Future<shelf.Response> _handleSrsChanges(shelf.Request request) async {
    final SrsChangePoll poll = await srsChanges.poll(
      int.tryParse(request.url.queryParameters['after'] ?? ''),
      reader: _pairedIdentity(request.headers['authorization']),
    );
    return jsonResponse(<String, dynamic>{
      'token': poll.token,
      'own': poll.ownOnly,
    });
  }

  /// 复习同步 v2 的参与状态（BUG-4320）：客户端一轮跑完问 host 自己加入了没有。
  shelf.Response _handleSrsSyncStatus() {
    final bool Function()? joined = srsSync2Joined;
    if (joined == null) {
      return shelf.Response.notFound('SRS sync status not reported');
    }
    return jsonResponse(<String, dynamic>{'joined': joined()});
  }

  Future<shelf.Response> _handleSrsRemoteStore(
    shelf.Request request,
    String method,
    String reqPath,
  ) async {
    final SrsRemoteStoreService? review = srsRemoteStoreProvider?.call();
    if (review == null) {
      // V2 端点回机读码：新客户端据「404 而没有机读码」判断对端是不认 V2 的旧主机，复习关着不能混进去。
      return reqPath.startsWith(kSrsRemoteStoreV2PathPrefix)
          ? shelf.Response(
              503,
              body: jsonEncode(<String, dynamic>{
                'error': SrsRemoteStoreError.unavailable,
              }),
              headers: const <String, String>{
                'Content-Type': 'application/json',
              },
            )
          : shelf.Response.notFound('SRS review off');
    }
    return handleSrsRemoteStoreRequest(review, request, method, reqPath);
  }

  shelf.Response _handleExtensionStatus() => jsonResponse(<String, dynamic>{
    'app': 'fushi',
    'ready': true,
    'port': port,
    // BUG-4394：能力位——扩展见到它才把词典图片 URL 的 token 换成派生 key。
    'dictionaryMediaKey': kDictionaryMediaKeyScheme,
  });
}
