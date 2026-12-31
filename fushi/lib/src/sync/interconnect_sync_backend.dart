import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_core/sha256_digest.dart';
import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi_engine/media/video/dandanplay_file_key.dart'
    show DandanplayFileKey;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart'
    show VideoMetadataWork;
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart'
    show VideoMetadataLookup;
import 'package:fushi_engine/media/video/metadata/video_metadata_wire.dart';
import 'package:fushi_engine/media/video/stream_video_sync.dart';
import 'package:fushi_engine/media/video/subtitle/speech_subtitle_detection.dart'
    show isSpeechSubtitleFile;
import 'package:fushi_engine/sync/kinds/host_capability.dart';
import 'package:fushi_engine/sync/library_item_address.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart'
    show CanonicalJsonManifest;
import 'package:fushi_engine/sync/kinds/sync_kind.dart'
    show SyncKindId, syncLiveEndpointPath;
import 'package:fushi_engine/sync/aggregate_push_receipt.dart';
import 'package:fushi_engine/sync/audiobook_partial_package.dart';
import 'package:fushi_engine/sync/body_delta.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart'
    show
        AggregateRemoteDelta,
        AggregateRemoteEndpointMissing,
        AggregateRemoteNotModified,
        AggregateRemoteRead,
        AggregateRemoteSnapshot;
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart';
import 'package:fushi_engine/sync/video_metadata_manifest.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/sync_audiobook_playback.dart';
import 'package:fushi_engine/sync/peer_delete_operation.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/register/register_sync_kernel.dart'
    show LivePushStatus;
import 'package:fushi_engine/media/video/bluray/bluray_angle.dart'
    show parseBlurayAnglePath;
import 'package:fushi_engine/media/video/dvd/dvd_angle.dart'
    show parseDvdTitleAnglePath;
import 'package:fushi_engine/media/video/dvd/dvd_title_path.dart'
    show isDvdTitlePath;
import 'package:fushi_engine/sync/interconnect_denial.dart';
import 'package:fushi_engine/sync/interconnect_service_config.dart';
import 'package:fushi_engine/sync/interconnect_source_share.dart';
import 'package:fushi/src/sync/interconnect_source_share_sync.dart'
    show SourceShareRemote;
import 'package:fushi_engine/sync/interconnect_p2p.dart'
    show parseInterconnectP2pUrl;
import 'package:fushi_engine/sync/interconnect_profile_transfer.dart';
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:fushi_engine/sync/host_update/host_update_protocol.dart';
import 'package:fushi/src/sync/interconnect_host_channel.dart';
import 'package:fushi/src/sync/interconnect_package_download.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi/src/sync/remote_cover_fetcher.dart';
import 'package:fushi/src/sync/remote_disc_share.dart';
import 'package:fushi_engine/media/video/disc/disc_share_manifest.dart'
    show DiscShareFile;
import 'package:fushi/src/sync/remote_library_source.dart';
import 'package:fushi/src/sync/interconnect_video_quality.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_engine/utils/misc/resumable_downloader.dart';
import 'package:fushi_engine/sync/srs_change_feed.dart'
    show SrsChangePoll, kSrsSyncStatusPath;
import 'package:fushi_cli/fushi_cli.dart'
    show InterconnectRemoteDebugOps, RemoteDebugOps;
import 'package:fushi_engine/sync/remote_debug/remote_debug_inbox.dart'
    show RemoteDebugPushBatch;
import 'package:fushi_engine/sync/remote_debug/remote_debug_protocol.dart'
    show RemoteDebugLogPage;
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart';
import 'package:fushi/src/sync/sync_utils.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/net/app_native_proxy.dart';
import 'package:fushi/src/sync/webdav_ops.dart';
import 'package:http/http.dart' as http;

part 'interconnect_sync_backend/host_services.part.dart';
part 'interconnect_sync_backend/books.part.dart';
part 'interconnect_sync_backend/manifests.part.dart';
part 'interconnect_sync_backend/video_metadata.part.dart';
part 'interconnect_sync_backend/audio.part.dart';
part 'interconnect_sync_backend/videos.part.dart';
part 'interconnect_sync_backend/live_push.part.dart';
part 'interconnect_sync_backend/remote_debug.part.dart';

// 各种类 live 端点的路径：唯一来源是同步种类登记表（`kinds/sync_kind.dart`），host 的路由
// 分派读的是同一张表。这里不写路径字面量（`sync_remote_channel_guard_test.dart`）。
final String _serviceConfigPath = syncLiveEndpointPath(
  SyncKindId.serviceConfig,
);
final String _aggregatePath = syncLiveEndpointPath(SyncKindId.aggregate);
final String _videoMetadataPath = syncLiveEndpointPath(
  SyncKindId.videoMetadata,
);
final String _tombstonesPath = syncLiveEndpointPath(
  SyncKindId.deletionTombstones,
);

/// 测试缝（[InterconnectSyncBackend.withProbe]）：单条地址 [url] 带凭据 [token] 答不答
/// 会话探测。true = 答（207）；false = 连不上（传输失败，通道换下一条地址）；抛
/// [SyncAuthError] = 凭据被拒（401）。它只替换会话探测请求（`PROPFIND /`、`Depth: 0`）
/// 落到网络上的那一跳（[_ProbeSeamClient]）：选路、组内换地址、钉扎闸、凭据按候选
/// 取（BUG-1550）、退避都走生产代码。
typedef FushiProbe = Future<bool> Function(String url, String token);

/// [FushiProbe] 接到通道最底下一跳的 client：只接会话探测请求，别的请求原样交给
/// 通道自己的 client。
final class _ProbeSeamClient extends http.BaseClient {
  _ProbeSeamClient(this._real, this._probe, this._address, this._token);

  final http.Client _real;
  final FushiProbe _probe;
  final FushiClientUrl _address;
  final String _token;

  bool _isSessionProbe(http.BaseRequest request) =>
      request.method == 'PROPFIND' &&
      request.headers['Depth'] == '0' &&
      request.url ==
          interconnectRequestUri(_address.url, '/', const <String, String>{});

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (!_isSessionProbe(request)) return _real.send(request);
    final bool answered;
    try {
      answered = await _probe(_address.url, _token);
    } on SyncAuthError {
      return http.StreamedResponse(
        const Stream<List<int>>.empty(),
        401,
        request: request,
      );
    }
    if (!answered) {
      throw http.ClientException('probe seam: unreachable', request.url);
    }
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode('<d:multistatus xmlns:d="DAV:"/>')),
      207,
      request: request,
    );
  }

  /// [_real] 归通道所有，这里不关。
  @override
  void close() {}
}

/// BUG-2717：互联小请求超时的诊断消息——带方法与路径，便于从日志判断是哪个端点在
/// host 侧卡住。只取 [Uri.path]：query 里可能有参数，不进日志。
@visibleForTesting
String interconnectRequestTimeoutMessage(
  String method,
  Uri uri,
  Duration limit,
) => 'interconnect request timed out after $limit: $method ${uri.path}';

/// Sync backend for connecting to another Fushi instance's embedded server.
///
/// Uses the WebDAV protocol (same as [WebDavSyncBackend]) but stores
/// credentials in dedicated keys to avoid collision with the user's
/// standalone WebDAV config.
/// 对端 host 没有视频刮削元数据端点（老版本）；UI 据此提示「对端不支持远程刮削」。
class RemoteVideoMetadataUnsupported implements Exception {
  const RemoteVideoMetadataUnsupported();

  @override
  String toString() => 'RemoteVideoMetadataUnsupported';
}

/// 对端 host 没有片段原料端点（`clipvideo`，老版本）；UI 据此提示「对端版本过低，
/// 不支持片段导出」，不当成导出失败。
class RemoteVideoClipUnsupported implements Exception {
  const RemoteVideoClipUnsupported();

  @override
  String toString() => 'RemoteVideoClipUnsupported';
}

/// [InterconnectSyncBackend.putRemoteVideoSubtitleAsDefault] 的结果。
enum RemoteSubtitleDefaultUpload {
  /// host 已按新语义落盘并设为这一集的默认字幕（旧 sidecar 已备份让位）。
  applied,

  /// host 不支持「设为默认」（老 host / 库服务未实现）：**没有上传**，字幕只在本机。
  hostUnsupported,
}

/// [InterconnectSyncBackend.getRemoteServiceConfig] 的结果。
sealed class RemoteServiceConfigPull {
  const RemoteServiceConfigPull();
}

/// 拉到了 host 的服务配置快照。
final class RemoteServiceConfigReceived extends RemoteServiceConfigPull {
  const RemoteServiceConfigReceived(this.snapshot);

  final InterconnectServiceConfigSnapshot snapshot;
}

/// 明文会话：host 只在 pinned HTTPS 上给服务配置（API key 不降级到明文，BUG-1311），
/// 请求没有发出。本地已知、与对端版本无关。
final class RemoteServiceConfigPlaintextSession
    extends RemoteServiceConfigPull {
  const RemoteServiceConfigPlaintextSession();
}

/// host 回 404：老 host 没有该端点，或 host 关掉了该能力（由能力位区分）。
final class RemoteServiceConfigEndpointMissing extends RemoteServiceConfigPull {
  const RemoteServiceConfigEndpointMissing();
}

/// 互联同步后端的会话层：选哪台 host、退避、host scope pin、请求漏斗（唯一出口是
/// `InterconnectHostChannel`）、资产层。各域端点是 `interconnect_sync_backend/`
/// 下的 mixin，只调这里的 [_request] / [_send]。
///
/// 它是 [SyncRemote]（鉴权 + 资产层），**不是**文件箱 [SyncBackend]：互联 host 的数据库
/// 是单份权威，书 / 进度 / 统计都走各自的 live 端点，这里没有「每本书一个文件夹 + 三件套
/// 文件」那套操作可调（类型上就不存在，`SyncManager` 之类的文件箱代码收不到它）。
abstract class _InterconnectSession extends SyncRemote
    implements RemoteLibrarySource {
  _InterconnectSession({
    FushiProbe? probe,
    InterconnectRowFilter? candidateFilter,
  }) : _probe = probe,
       _candidateFilter = candidateFilter;

  /// 配对列表每次落盘（[SyncRepository.fushiClientUrlsRevision]，含后台地址学习补上
  /// hostId）都按最近一次 [_loadConfig] 的仓库重读配置：会话身份（[_activeHostIdentity]
  /// / [_scopeIdentity]）由 [_loadConfig] 按新账本重算，不停在选路那一刻。单例与进程
  /// 同寿，从不摘掉；一次性实例（[InterconnectSyncBackend.scopedToHost]）不挂。
  void _followPairingWrites() {
    void listener() {
      final SyncRepository? repo = _learnRepo;
      if (repo == null) return;
      unawaited(_reloadAfterPairingWrite(repo));
    }

    _pairingWriteListener = listener;
    SyncRepository.fushiClientUrlsRevision.addListener(listener);
  }

  /// 配对写入后重读配置；读失败不沿用旧账本上的会话身份：作废会话、记下「配置待重读」
  /// （[_pairingReloadFailed]），下一次选路（[_resolveSession]）先重读，再读不到就让选路
  /// 本身失败，不拿旧身份继续按 host 记账。
  Future<void> _reloadAfterPairingWrite(SyncRepository repo) async {
    try {
      await _loadConfig(repo);
    } on Exception catch (e, stack) {
      _pairingReloadFailed = true;
      _sessionResolved = false;
      _resolveFlight = null;
      sessionIdentityRevision.value++;
      ErrorLogService.instance.log(
        'InterconnectSyncBackend.reloadAfterPairingWrite',
        e,
        stack,
      );
    }
  }

  /// 配对写入后的重读失败过（[_reloadAfterPairingWrite]），会话身份已作废；下一次
  /// [_loadConfig] 成功时清掉。
  bool _pairingReloadFailed = false;

  /// [_followPairingWrites] 挂上的监听者（没挂 = null）。
  VoidCallback? _pairingWriteListener;

  /// 测试收尾：摘掉 `withProbe(followPairingWrites: true)` 挂上的监听者。
  @visibleForTesting
  void stopFollowingPairingWrites() {
    final VoidCallback? listener = _pairingWriteListener;
    if (listener == null) return;
    SyncRepository.fushiClientUrlsRevision.removeListener(listener);
    _pairingWriteListener = null;
  }

  /// BUG-1567：小型请求（清单 / 进度 / 断点 / streamurl / 封面 / 服务配置 / 删除等
  /// 非流式端点）的整体超时，分别封顶「发出请求到收到响应头」（[_sendBounded]）与
  /// 「读取响应体」（[_readBodyBounded]）两个阶段。此前只有 videos / activity 清单有
  /// 封顶（旧 listTimeout），其余端点在 host 接受 TCP 连接后停摆时 future 永久悬挂
  /// ——远端库页无限转圈，且挂死的请求还占住 [RemoteLibraryCache] 的 in-flight 槽。
  ///
  /// 15s 沿用旧 listTimeout 的量级（探测已由 2s 的 [probeTimeout] 把关，正常请求给宽
  /// 松余量）。整体超时同时覆盖底层 socket connect（整体 ≤ 连接阶段），无需再单调
  /// WebDavOps 的 connectionTimeout。**不适用**于大文件传输：下载走
  /// [ResumableDownloader] 的 firstByte/stall 超时；流式上传（epub / 视频 / 词典包
  /// PUT）body 发送时长与文件大小成正比、host 侧收尾（词典导入等）可能分钟级，
  /// 固定值封顶会砍断合法慢传输，维持原语义。
  ///
  /// 实例可变仅供测试注入短超时（生产代码不得改写）。
  @visibleForTesting
  Duration requestTimeout = const Duration(seconds: 15);

  /// 视频刮削元数据端点专用超时（审查 PR#1431 #1）：7a 的 scrape 是 host 同步跑完
  /// 整条刮削链（联网取详情 + 分季分集 + 下图 + sidecar，且排在 host 手动队列后面
  /// 接棒），candidates 是 MAL→TMDB 双形态各搜一轮，全库 GET 是几百部作品逐表装载
  /// ——都不是 15s 量级。仍然封顶，只是量级对齐 host 侧真实耗时。
  @visibleForTesting
  Duration metadataRequestTimeout = const Duration(minutes: 5);

  // ── 请求漏斗 ───────────────────────────────────────────────────────────────
  //
  // 本后端的每一个请求都经这里交给 [InterconnectHostChannel]：选路、per-peer 凭据、
  // 钉扎、整段超时、换地址只在通道里有一份。这里只做两件事——把端点代码描述的请求
  // 交出去，把通道的失败分型翻回同步层的异常契约（上层的重试 / 中止整轮 / 鉴权流
  // 都按这些类型判）。

  /// 描述一次请求。[target] 是路径（可带查询串）或以会话基址开头的完整 URL
  /// （资产层的 id、host 回填的封面与流地址都是后者）：只取它的路径与
  /// 查询，发往哪条地址由通道选。
  _HostRequest _request(String method, String target) =>
      _HostRequest(method, target);

  /// 发出 [req]，在 [timeout]（缺省 [requestTimeout]）内拿到整份应答（BUG-1567：
  /// host 接受连接后停摆不再让调用方永久悬挂）。
  Future<_HostReply> _send(_HostRequest req, {Duration? timeout}) =>
      _dispatch(req, timeout ?? requestTimeout);

  /// 流式上传专用：不设整段期限（请求体发送时长与文件大小成正比，host 收尾可能
  /// 分钟级）。
  Future<_HostReply> _sendUnbounded(_HostRequest req) => _dispatch(req, null);

  Future<_HostReply> _dispatch(_HostRequest req, Duration? limit) async {
    if (req.method == 'DELETE') {
      final Object? pin = Zone.current[_pinZoneKey];
      if (pin is InterconnectHostPin) checkHostPin(pin);
      final PeerDeleteOperation? operation = PeerDeleteOperation.current;
      if (operation != null) {
        req.setHeader(PeerDeleteOperation.header, operation.wire);
      }
    }
    final InterconnectHostChannel channel = _requireChannel();
    try {
      return _HostReply(
        await channel.send(
          req.method,
          req.uri.path,
          query: req.uri.queryParameters,
          body: req.body,
          headers: req.plainHeaders,
          timeout: limit,
          idempotent: req.idempotent,
        ),
        context: '${req.method} ${req.uri.path}',
      );
    } on InterconnectChannelException catch (e, stack) {
      // 能到达的地址全部 401：把那条 401 原样交回端点代码，由它按各自的契约判
      // （多数走 [_checkStatus] 落成「配对凭据被拒」，配置搬运 / 主机更新先读
      // host 给的拒绝码）。
      final InterconnectChannelResponse? rejection = e.rejection;
      if (rejection != null) {
        return _HostReply(rejection, context: '${req.method} ${req.uri.path}');
      }
      _throwChannelFailure(e, stack, req.method, req.uri, limit);
    }
  }

  /// 流式 GET [uri]（只取路径与查询），响应头到了就返回。[abort] 完成时中止在途的
  /// 建连 / 等响应头；响应体的取消由调用方取消订阅完成。
  Future<ResumableDownloadResponse> _openStreamGet(
    Uri uri,
    Map<String, String> headers, {
    Duration? firstByteTimeout,
    Future<void>? abort,
  }) async {
    final InterconnectHostChannel channel = _requireChannel();
    try {
      final InterconnectChannelStream res = await channel.open(
        'GET',
        uri.path,
        query: uri.queryParameters,
        headers: headers,
        firstByteTimeout: firstByteTimeout,
        abort: abort,
      );
      return ResumableDownloadResponse(
        statusCode: res.statusCode,
        headers: res.headers,
        stream: res.stream,
      );
    } on InterconnectChannelException catch (e, stack) {
      _throwChannelFailure(e, stack, 'GET', uri, firstByteTimeout);
    }
  }

  InterconnectHostChannel _requireChannel() {
    final InterconnectHostChannel? channel = _channel;
    if (channel == null) {
      throw SyncAuthError(
        'Fushi server credentials not configured',
        kind: SyncAuthFailureKind.pairingNotConfigured,
      );
    }
    return channel;
  }

  /// 通道的失败分型 → 同步层的异常契约。连接类失败同时把会话置脏
  /// （BUG-1693 / XVEF3huDTF：下一次操作重探全部候选，可能换到另一台 host）。
  Never _throwChannelFailure(
    InterconnectChannelException e,
    StackTrace stack,
    String method,
    Uri uri,
    Duration? limit,
  ) {
    switch (e.kind) {
      case InterconnectChannelFailure.authRejected:
        // BUG-2377：互联的凭据是配对 token，不是登录会话。
        throw SyncAuthError(
          'Authentication failed',
          kind: SyncAuthFailureKind.pairingRejected,
        );
      case InterconnectChannelFailure.notPaired:
        // 会话绑定的那份配对（凭据 / 指纹）已不在配置里：取消配对或重新配对了。
        // 置脏，下一次 [restoreAuth] 按新配置重来。
        _sessionResolved = false;
        throw SyncAuthError(
          'Fushi server pairing changed',
          kind: SyncAuthFailureKind.pairingRejected,
        );
      case InterconnectChannelFailure.cancelled:
        throw SyncBackendError(
          'interconnect session closed: $method ${uri.path}',
          isRetryable: true,
        );
      case InterconnectChannelFailure.certificateMismatch:
        _sessionResolved = false;
        final Object? cause = e.cause;
        if (cause is TlsException) Error.throwWithStackTrace(cause, stack);
        throw HandshakeException(
          'interconnect certificate mismatch: $method ${uri.path}',
        );
      case InterconnectChannelFailure.unreachable:
        _sessionResolved = false;
        final Object? cause = e.cause;
        if (cause is TimeoutException) {
          // BUG-2717：超时消息带方法与路径（不带 query，令牌与参数不进日志）。
          throw TimeoutException(
            interconnectRequestTimeoutMessage(
              method,
              uri,
              limit ?? cause.duration ?? Duration.zero,
            ),
            limit ?? cause.duration,
          );
        }
        if (cause is SocketException ||
            cause is TlsException ||
            cause is HttpException) {
          Error.throwWithStackTrace(cause!, stack);
        }
        if (cause is http.ClientException) {
          throw HttpException(cause.message, uri: cause.uri);
        }
        throw SocketException(
          'No reachable address for interconnect host: $method ${uri.path}',
        );
    }
  }

  /// HTTP 状态码 → 同步层异常（[checkSyncHttpStatus]，401 = 配对凭据被拒）。
  void _checkStatus(
    int statusCode,
    String context, {
    SyncErrorBody? serverReason,
  }) => checkSyncHttpStatus(
    statusCode,
    context,
    serverReason: serverReason,
    unauthorizedKind: SyncAuthFailureKind.pairingRejected,
  );

  /// 校验应答状态码，并在 `>= 400` 时把服务端响应体里的失败原因透传到异常消息
  /// （避免客户端只看到裸 `HTTP 500` 而丢掉 host 返回的 `Import failed: ...`）。
  void _checkReply(_HostReply res, String context) => _checkStatus(
    res.statusCode,
    context,
    serverReason: res.statusCode >= 400 ? res.errorBody : null,
  );

  /// 资产层的 WebDAV 动词，同样经 [_send]。
  late final _InterconnectDav _dav = _InterconnectDav(this);

  /// 测试缝：代替「问通道」的逐地址探测。null（生产）→ 会话选路逐台 host 问
  /// [InterconnectHostChannel]。
  final FushiProbe? _probe;

  /// 已启用之外再筛一道候选（[InterconnectSyncBackend.scopedToHost]）；null = 全部
  /// 已启用地址都是候选（单例）。
  final InterconnectRowFilter? _candidateFilter;
  List<FushiClientUrl> _candidates = const <FushiClientUrl>[];

  /// 最近一次 [_loadConfig] 读到的全部配对地址（含未启用）：本会话所有身份判定（会话
  /// 身份、基线作用域、[scopedToHost] 的筛选）都从这一本账出。
  HostIdentityBook<FushiClientUrl> _book = HostIdentityBook<FushiClientUrl>(
    const <FushiClientUrl>[],
  );
  bool _sessionResolved = false;

  // ── 选路失败退避 ────────────────────────────────────────────────────────────
  //
  // 已选地址一掉线（[_throwChannelFailure] 把会话置脏）或重试前 [clearCache]，
  // 会话就被打回未选路；此前下一次请求（同步的每本书、复习长轮询、各页的 live 读）
  // 都无条件重跑 [_resolveSession]：对端整台离线时，每个请求都把全部候选地址重探
  // 一遍（https 候选各一次钉扎 TLS 握手），频率只取决于调用方发请求有多勤——
  // client 侧「一直在同步」，host 刚恢复时还被这些探测持续拖慢。
  //
  // 现在全部候选都探不到（[SyncPeerUnreachableError]）记一次失败，按
  // [resolveBackoffInitial] 起翻倍、[resolveBackoffMax] 封顶退避；退避期内
  // [_ensureResolved] 直接抛同一种 [SyncPeerUnreachableError]（调用方的处理不变），
  // 不发任何探测。出现「对端可能回来了」的证据就清零（[resetResolveBackoff]）：选路
  // 成功、配置身份变了、登出 / 显式认证、别的互联请求经这台 host 的地址拿到了应答
  // （[addInterconnectReachabilityObserver]）、系统网络变化 / 回到前台、用户手动同步。

  /// 连续选路失败（全部候选都探不到）的次数；0 = 不在退避。
  int _resolveFailures = 0;

  /// 退避到期的单调时刻（[monotonicNow] 的读数）；null = 不在退避。
  Duration? _resolveRetryAt;

  /// 每次 [resetResolveBackoff] 加一：在途那轮选路若跨过了一次清零（配置变了 /
  /// 网络变了），它的失败不再记进新一轮的退避。
  int _resolveBackoffEpoch = 0;

  /// 是否已挂上可达性观察者（只在退避期间挂，清零即撤，一次性会话不泄漏）。
  bool _observingReachability = false;

  static final Stopwatch _monotonicClock = Stopwatch()..start();

  /// 退避计时用的单调时钟（不受系统改时间影响）。实例可变仅供测试注入。
  @visibleForTesting
  Duration Function() monotonicNow = () => _monotonicClock.elapsed;

  /// 当前退避剩余时长；不在退避（或已到期）返回 null。
  @visibleForTesting
  Duration? get resolveBackoffRemaining {
    final Duration? retryAt = _resolveRetryAt;
    if (retryAt == null) return null;
    final Duration remaining = retryAt - monotonicNow();
    return remaining > Duration.zero ? remaining : null;
  }

  /// 此刻在选路失败退避期内：下一次请求不会探测、直接按对端离线失败。复习进 tab 据此不去补经 host 那一路的缺口
  /// （`srsSyncOnTabEntry`，BUG-5603）：host 离线是常态，补也补不上，只是白跑一轮。
  bool get resolveBackedOff => resolveBackoffRemaining != null;

  /// 清零选路退避：下一次请求立即重新探测候选地址。手动「立即同步」、网络变化等
  /// 「对端可能已经回来了」的入口调它。
  void resetResolveBackoff() {
    _resolveBackoffEpoch++;
    _resolveFailures = 0;
    _resolveRetryAt = null;
    if (_observingReachability) {
      _observingReachability = false;
      removeInterconnectReachabilityObserver(_onPeerReachability);
    }
  }

  void _noteResolveFailure() {
    _resolveFailures++;
    _resolveRetryAt =
        monotonicNow() +
        InterconnectSyncBackend.resolveBackoffFor(_resolveFailures);
    if (!_observingReachability) {
      _observingReachability = true;
      addInterconnectReachabilityObserver(_onPeerReachability);
    }
  }

  /// 别的互联请求（能力探测、远程复习、代下载…）经本会话某条候选地址拿到了应答：
  /// 对端活着，退避作废。
  void _onPeerReachability(FushiClientUrl candidate, bool reached) {
    if (!reached || _resolveRetryAt == null) return;
    final HostIdentity? host = _book.identityOf(candidate);
    final String persisted = interconnectPersistedUrl(candidate.url);
    final bool ours = _candidates.any(
      (FushiClientUrl u) =>
          (host != null && _book.identityOf(u) == host) ||
          interconnectPersistedUrl(u.url) == persisted,
    );
    if (ours) resetResolveBackoff();
  }

  /// 上一次 [_loadConfig] 读到的配置身份（见 [_sessionSignature]）。BUG-1183：用它
  /// 判断 `restoreAuth` 是否真需要作废已解析的地址。null = 还没读过配置。
  String? _configSignature;

  /// 远端清单缓存里的来源身份（BUG-1202）：互联对端 live 库。
  ///
  /// 不随「当前是哪一台对端」变化——本类是单例，换对端由
  /// [sessionIdentityRevision] 驱动 `invalidateAll()`，那是唯一权威判据。这个 id
  /// 只回答「这份清单是问互联要的，不是问云盘要的」。
  @override
  String get remoteLibrarySourceId => kInterconnectRemoteLibrarySourceId;

  /// 对端身份（地址集合 / 钉扎指纹 / 令牌）真的变了时自增。
  ///
  /// BUG-1180：远端**清单缓存**必须跟着作废，否则换对端后 TTL 内还会拿上一台 host 的
  /// 清单渲染（点下载还会向新 host 要一个它根本没有的条目）。
  ///
  /// 为什么挂在这里而不是各个「改配置」的 UI 调用点——改对端的入口有四处
  /// （设置页 `_persistUrls` / `_saveToken`、局域网配对的两处 token 落库），而
  /// [_sessionSignature] 的比对已经是**唯一**权威的「对端身份变了」判据，且
  /// [restoreAuth] 是所有远端读取的必经前置。挂在这里 = 四个入口加任何将来新增的
  /// 入口全部自动覆盖，不依赖每个调用点记得手动失效（这正是本 bug 的成因）。
  final ValueNotifier<int> sessionIdentityRevision = ValueNotifier<int>(0);

  /// 本端成功删掉 host 库里的条目（书 / 有声书 / 本地音频 / 视频）后自增。
  ///
  /// `remoteLibraryCacheProvider` 订阅它作废互联来源的远端清单缓存：删除之前取的
  /// 清单还带着那个条目，TTL 内继续用就会把刚删的东西当远端占位卡显示出来；更要紧的是
  /// 远端占位卡的删除墓碑过滤（`pendingRemoteDeletionKeys`）在墓碑送达后就不再藏这个
  /// 键，它依赖「送达之后拿到的清单一定是删除之后取的」——同步推送与 UI 直删都走这几个
  /// 方法，挂在这里一处覆盖。
  final ValueNotifier<int> remoteLibraryMutationRevision = ValueNotifier<int>(
    0,
  );

  /// 会话绑定的那台 host 的请求通道（暂定 / 已解析共用同一个构造点 [_bindSession]）。
  InterconnectHostChannel? _channel;

  /// 会话落在的那条地址（规范化后的基址）。资产层的 id、交给 native 播放器
  /// 的流地址都以它为前缀；API 请求实际走哪条地址由 [_channel] 逐次选。
  String? _baseUrl;

  // TODO-961 M1: 当前选中地址的钉扎指纹（https 走 pinned client；http=null）。
  String? _activeFingerprint;

  /// BUG-1550：会话绑定的那份配对凭据，用于判断「换了一台对端 = 要重新绑定」。
  String? _activeToken;

  /// 本会话上已确认存在的同步根（资产命名空间的父目录）；换会话 / [clearCache] 时清掉。
  String? _rootFolderId;

  /// Test seam: force address resolution without performing a folder op.
  @visibleForTesting
  Future<void> ensureResolved() => _ensureResolved();

  /// 会话此刻是否已选定 host（选路已完成、没被掉线置脏）。为真时 [liveHostScope]
  /// 立即返回、不探测。给不能为此等一轮选路的只读调用方（库页卡片读位置基线，
  /// BUG-4436）：离线时宁可拿不到作用域，也不能让列表等探测超时。
  bool get sessionResolved => _sessionResolved;

  /// Test seam: the base URL the session has settled on.
  @visibleForTesting
  String? get activeBaseUrl => _baseUrl;

  /// 当前会话已选定的 host 地址（未解析 = null）。书架「彻底删除」二次确认据此
  /// 对上配对记录里的 host 展示名（反馈 nvlhtczbro）。
  String? get resolvedHostBaseUrl => _baseUrl;

  /// 当前会话已选定的 host 的身份（[HostIdentity.key]，与 [connectedHostIdentity] 同
  /// 一个值）；未解析 = null。不发请求。
  String? get resolvedHostIdentity =>
      _baseUrl == null ? null : _activeHostIdentity;

  /// BUG-891：当前选中 host 的 TOFU 钉扎证书 SHA-256 指纹（`aa:bb:..`），供制卡把它
  /// 下发给 ffmpeg 的 `-tls_pin_sha256` 以按指纹接受自签流。http 主机 / 未解析 = null。
  String? get activeFingerprintSha256 => _activeFingerprint;

  /// 已选定的那台 host 的身份（[_ensureResolved] 写）。
  String? _activeHostIdentity;

  /// [_ensureResolved] 选中的那个候选（地址 + 指纹 + 自带凭据）。只在
  /// [_sessionResolved] 为真时有意义：[probeHostReachability] 用它原地复核已选地址，
  /// 而不是把会话置脏重跑全候选选路。
  FushiClientUrl? _activeCandidate;

  /// 当前会话所连 host 的稳定身份：配对时记下的 hostId（同一台 host 的局域网 / 公网 / P2P
  /// 地址共用它）；老条目没有 hostId 时退到所连地址。复习（SRS）同步按它区分同步目录
  /// （`fushi/lib/src/srs/srs_directory_key.dart`）。
  Future<String> connectedHostIdentity() async {
    await _ensureResolved();
    return _activeHostIdentity!;
  }

  // ── 基线作用域（BUG-4434）──────────────────────────────────────────────────

  /// 会话所连 host 的身份（[HostIdentity.of]）：选中候选的 hostId；老条目（无
  /// hostId）认得出是哪台带 hostId 的 host 时取那台的，认不出时按它实际使用的配对
  /// 凭据归一台（URL 不是 host 身份，见取舍 T6；凭据是签发它的那台 host 才认的随机值）。
  /// 基线作用域、会话身份（[connectedHostIdentity]）都是它。
  HostIdentity? _scopeIdentity;

  /// [_scopeIdentity] 每变一次（含首次解析）自增。[InterconnectHostPin] 记下取 pin 时
  /// 的值：同一作用域来回切换（a → b → a）也认得出中途换过 host。
  int _hostScopeSerial = 0;

  /// 先 [_ensureResolved]，再给出当前会话的基线作用域与旧无后缀基线的领养决定。
  /// 已启用候选按 [HostIdentity.of] 归到 host：只有一个身份（单 host，含只有老条目的
  /// 单 host）→ 旧行搬给它（move）；多个 → 旧行来源不可考，删（discard）。同一台 host
  /// 学到 / 认领到 hostId 之前写在凭据作用域槽里的基线，配对列表加载 / 写入时已由键
  /// 归并（`host_keyed_state.dart`）并进 hostId 槽，这里不再管。不发额外请求（只读内存
  /// 里的候选与已解析会话）。测试替身可覆写。
  Future<InterconnectHostScope> liveHostScope() async {
    await _ensureResolved();
    final HostIdentity? current = _scopeIdentity;
    final Set<HostIdentity> hosts = <HostIdentity>{
      for (final FushiClientUrl c in _candidates)
        if (_book.identityOf(c) case final HostIdentity id) id,
    };
    return InterconnectHostScope(
      pin: InterconnectHostPin(identity: current, serial: _hostScopeSerial),
      adoption: hosts.length <= 1
          ? LegacyBaselineAdoption.move
          : LegacyBaselineAdoption.discard,
    );
  }

  /// 同步核对 [pin] 仍是当前会话的作用域（hostId 相同且期间没换过 host），否则抛
  /// [InterconnectHostChangedException]。live 读写在 `_ensureResolved` 之后、发请求
  /// 之前调它，两步之间没有 `await`，核对与发出用的是同一个连接句柄。测试替身可覆写。
  void checkHostPin(InterconnectHostPin pin) {
    if (pin.serial != _hostScopeSerial || pin.identity != _scopeIdentity) {
      throw InterconnectHostChangedException(
        expected: pin,
        actual: _scopeIdentity,
      );
    }
  }

  /// [checkHostPin] 的「先确认会话仍落在某台 host 上」版：会话被掉线置脏时先按
  /// 选路重新解析（可能落到另一台 host），再核对 [pin]。会话已解析时不发任何请求。
  /// 给不发网络请求、却要知道钉住的 host 还在不在的调用方（held 中的实时上报，评审
  /// compat-3）。测试替身可覆写。
  Future<void> verifyHostPin(InterconnectHostPin pin) async {
    await _ensureResolved();
    checkHostPin(pin);
  }

  /// 测试入口：模拟会话故障切换到 [hostId] 所在的 host（null = 无作用域）。
  /// 作用域不变时与真实选路一致，不算换 host。
  @visibleForTesting
  void debugSwitchHostScope(String? hostId) {
    final HostIdentity? next = hostId == null
        ? null
        : HostIdentity.hostId(hostId);
    if (_hostScopeSerial != 0 && next == _scopeIdentity) return;
    _scopeIdentity = next;
    _hostScopeSerial++;
  }

  /// 本次 live 调用钉住的 host（经 [_pinned] 放进 zone）。[_resolvedForLive] 在
  /// `_ensureResolved` 之后核对它；不在 [_pinned] 里的调用（既有 `remote*` /
  /// `putRemote*` 的其它调用方）不核对，行为不变。
  static final Object _pinZoneKey = Object();

  /// 在钉住 [pin] 的 zone 里跑 [body]：其中经过的每一次 host 读写（含兼容层的
  /// GET / PUT）都各自核对 pin。pin 为 null = 不钉。
  Future<T> _pinned<T>(InterconnectHostPin? pin, Future<T> Function() body) =>
      pin == null
      ? body()
      : runZoned(body, zoneValues: <Object?, Object?>{_pinZoneKey: pin});

  /// `_ensureResolved` + 本 zone 钉住的 host 的核对（见 [_pinned]）。核对与随后的
  /// 发请求（[_send]）之间不得有 `await`。
  Future<void> _resolvedForLive() async {
    await _ensureResolved();
    final Object? pin = Zone.current[_pinZoneKey];
    if (pin is InterconnectHostPin) checkHostPin(pin);
  }

  /// host 根 origin（folder 路径是 `${_apiBase}/$kSyncRootFolderName/`，
  /// 故 /api 端点在 `${_apiBase}/api/...`）。
  String get _apiBase => _baseUrl!;

  // ── Auth ──────────────────────────────────────────────────────────

  @override
  Future<bool> get isAuthenticated async => _baseUrl != null;

  @override
  Future<String?> get currentEmail async => 'hibiki';

  /// [_loadConfig] 的发起序号与已落地序号：并发的两次读取（restoreAuth 与写入广播）
  /// 只让后发起的那次生效，先发起的晚到时不拿旧账本盖新账本。
  int _loadSerial = 0;
  int _appliedLoadSerial = 0;

  Future<void> _loadConfig(SyncRepository repo) async {
    final int serial = ++_loadSerial;
    final HostIdentityBook<FushiClientUrl> book = await repo
        .getHostIdentityBook();
    if (serial < _appliedLoadSerial) return;
    _appliedLoadSerial = serial;
    _pairingReloadFailed = false;
    final InterconnectRowFilter? filter = _candidateFilter;
    final List<FushiClientUrl> candidates = book.rows
        .where(
          (FushiClientUrl u) =>
              u.enabled && (filter == null || filter(u, book)),
        )
        .toList();
    // BUG-1183：这里原本无条件 `_sessionResolved = false`，而 [restoreAuth] 又是每个
    // 消费方（书架 / 视频页 / 首页 dashboard）取 client 的必经之路，且本类是**单例**。
    // 净效果：每切一次页面就把已经探明可达的地址作废一次，下一次网络操作要重跑
    // [_resolveSession] 的逐台探测（https 候选还要各做一次带指纹钉扎的 TLS 握手），
    // 三个页面之间还互相踩。
    //
    // 会话该不该重来，取决于**配置是否真的变了**——地址集合、启用状态、钉扎指纹、
    // 令牌。没变就保留已解析地址；变了才作废。地址失联的换路由径由 [clearCache]
    // 负责（SyncManager 重试前调用），与本处正交、不受影响。
    final String signature = _sessionSignature(candidates);
    if (signature != _configSignature) {
      _configSignature = signature;
      _sessionResolved = false;
      _resolveFlight = null;
      // 换了配置（重新配对 / 改地址）：旧配置的失败说明不了新配置。
      resetResolveBackoff();
      // BUG-1180：身份变了 = 远端清单缓存里的东西属于**上一个**对端，必须作废。
      // 监听者同步收到通知，所以本次 restoreAuth 返回时缓存已经是空的，紧随其后的
      // 那次 read() 必然重新向新对端取数。
      sessionIdentityRevision.value++;
    }
    _candidates = candidates;
    _book = book;
    _learnRepo = repo;
    // 会话没作废（启用地址 / 指纹 / 凭据都没变）时，已选候选的**身份**仍可能变了：
    // 后台地址学习给它补上了 hostId、另一行的 hostId 让它被认领、凭据作用域的规范键随
    // 老地址增删而变。配对写口已在同一事务里把旧键名下的状态并进新键（批 3 B5），会话
    // 身份必须跟着换到新键，否则此后按 host 记账的写入（词典目录、来源账本、复习目录）
    // 继续落在旧键上，成为孤儿。
    final FushiClientUrl? active = _activeCandidate;
    if (_sessionResolved && active != null) {
      for (final FushiClientUrl c in candidates) {
        if (c.url == active.url) {
          _adoptActiveCandidate(c);
          break;
        }
      }
    }
  }

  /// 会话落在 [chosen] 上：按当前账本定它的身份（[HostIdentity.of]，唯一口径——会话
  /// 身份、词典目录 / 查词过滤、基线作用域同出一处），身份变了（含首次）自增
  /// [_hostScopeSerial]，在途的钉住调用经 [checkHostPin] 放弃（BUG-4434）。同一台 host
  /// 的地址之间切换（同 hostId，或同一份配对凭据的老条目）不算变。[chosen] 必有凭据，
  /// 身份必非 null。
  void _adoptActiveCandidate(FushiClientUrl chosen) {
    final HostIdentity scopeId = _book.identityOf(chosen)!;
    _activeHostIdentity = scopeId.key;
    _activeCandidate = chosen;
    if (_hostScopeSerial == 0 || scopeId != _scopeIdentity) {
      _scopeIdentity = scopeId;
      _hostScopeSerial++;
    }
  }

  /// 选路成功后用来学习 host 地址集的仓库（最近一次 [_loadConfig] 的那个）。
  SyncRepository? _learnRepo;

  /// 通道读配对配置的来源：[_loadConfig] 读到的那份快照，不为每个请求读库。配置变了
  /// 由 [_loadConfig] 的签名比对让会话重来，快照随之换新。
  late final _SessionPairing _pairing = _SessionPairing(this);

  /// 会话身份指纹：只包含影响「该连哪个地址、用什么凭据」的字段。`deviceName`
  /// 是纯展示名，改它不该触发全候选重探测，故不进签名。
  ///
  /// BUG-1550：每候选自带的 token 也进签名——重新配对某一台只改那几行的凭据，
  /// 不入签名就检测不到「对端身份变了」，已解析会话会带着旧凭据继续用。
  static String _sessionSignature(List<FushiClientUrl> candidates) {
    // 换行做分隔符：URL 与指纹里都不可能出现裸换行，不会拼出歧义签名。
    final StringBuffer buffer = StringBuffer();
    for (final FushiClientUrl candidate in candidates) {
      buffer
        ..write('\n')
        ..write(candidate.url)
        ..write('\n')
        ..write(candidate.fingerprintSha256 ?? '')
        ..write('\n')
        ..write(candidate.token ?? '');
    }
    return buffer.toString();
  }

  /// [host] 这台 host 可用的会话绑定，按尝试顺序：每份凭据一条；同一份凭据下配对
  /// 记过不止一张证书（重新配对换了证书、旧地址行还在）时每张一条。绑定的指纹是会话
  /// 的钉扎：通道只发往与它相符的 https 地址，明文只放行 P2P 转发口。
  List<InterconnectHostBinding> _bindingsOf(InterconnectHostRef host) {
    final Map<String, List<String>> pinsByToken = <String, List<String>>{};
    for (final FushiClientUrl u in _candidates) {
      if (!host.matches(u, _book)) continue;
      final String? token = interconnectTokenFor(u);
      if (token == null) continue;
      final List<String> pins = pinsByToken.putIfAbsent(
        token,
        () => <String>[],
      );
      final String? fp = u.fingerprintSha256;
      if (fp != null &&
          fp.isNotEmpty &&
          !pins.any((String known) => fingerprintEquals(known, fp))) {
        pins.add(fp);
      }
    }
    return <InterconnectHostBinding>[
      for (final MapEntry<String, List<String>> e in pinsByToken.entries)
        if (e.value.isEmpty)
          (token: e.key, fingerprint: null)
        else
          for (final String fp in e.value) (token: e.key, fingerprint: fp),
    ];
  }

  /// [row] 这条地址所属的那份会话绑定（[_bindingsOf] 里的同一个值，暂定绑定与解析后
  /// 的绑定因此可比：落在同一台 host、同一份凭据与证书上就是同一条通道）。
  InterconnectHostBinding _bindingFor(FushiClientUrl row, String token) {
    final String? fp = row.fingerprintSha256;
    final bool pinned = fp != null && fp.isNotEmpty;
    for (final InterconnectHostBinding b in _bindingsOf(
      InterconnectHostRef.ofRow(row),
    )) {
      if (b.token != token) continue;
      if (!pinned || fingerprintEquals(b.fingerprint ?? '', fp)) return b;
    }
    return (token: token, fingerprint: pinned ? fp : null);
  }

  bool _channelIs(
    InterconnectHostChannel? channel,
    InterconnectHostRef host,
    InterconnectHostBinding binding,
  ) =>
      channel != null &&
      !channel.isClosed &&
      _sameHost(channel.host, host) &&
      channel.binding?.token == binding.token &&
      channel.binding?.fingerprint == binding.fingerprint;

  /// [a] 与 [b] 是否定位到同一台 host：[InterconnectHostRef] 只是定位（hostId 或一条
  /// 锚点地址），同一台 host 的两条老地址各自的定位不相等，身份按当前账本现算
  /// （[InterconnectHostRef.resolve]，[HostIdentity.of] 唯一口径）。
  bool _sameHost(InterconnectHostRef a, InterconnectHostRef b) {
    if (a == b) return true;
    final HostIdentity? id = a.resolve(_book);
    return id != null && id == b.resolve(_book);
  }

  InterconnectHostChannel _newChannel(
    InterconnectHostRef host,
    InterconnectHostBinding binding,
  ) {
    final FushiProbe? seam = _probe;
    return InterconnectHostChannel(
      repo: _pairing,
      host: host,
      binding: binding,
      debugTransport: seam == null
          ? null
          : (http.Client real, FushiClientUrl address, String token) =>
                _ProbeSeamClient(real, seam, address, token),
    );
  }

  /// 把会话暂定在第一条格式合法、带得出凭据的候选上，让 [isAuthenticated] 反映
  /// 「已配置」。真正可达的地址由 [_ensureResolved] 在第一次网络操作时选定。
  ///
  /// 暂定绑定落在会话现有的那台 host、那份绑定上时通道原样保留（[_bindSession]）：
  /// [restoreAuth] 是每个消费方取 client 的必经路，会话被掉线置脏后它每次都会走到
  /// 这里，不能因此砍掉同一条通道上在途的上传 / 下载。
  void _bindProvisionalSession() {
    for (final FushiClientUrl candidate in _candidates) {
      // BUG-1550：凭据按候选取（行内凭据），没有就跳过这一条。
      final String? token = interconnectTokenFor(candidate);
      if (token == null) continue;
      final String baseUrl;
      if (parseInterconnectP2pUrl(candidate.url) != null) {
        // 只剩隧道地址的 host 同样算「已配置」。暂定地址只用来占位（不拿它拨号），
        // 记持久的 `p2p://`；转发口由 [_ensureResolved] 选路时才开。
        baseUrl = candidate.url;
      } else {
        try {
          baseUrl = WebDavOps.normalizeUrl(candidate.url);
        } on SyncBackendError {
          continue; // malformed URL — keep looking for a usable handle
        }
      }
      _bindSession(
        InterconnectHostRef.ofRow(candidate),
        _bindingFor(candidate, token),
        baseUrl: baseUrl,
        addressFingerprint: candidate.fingerprintSha256,
      );
      return;
    }
    _unbindSession();
    _activeToken = null;
  }

  /// 会话绑定的**唯一**落点（暂定与解析后共用）：通道绑在 [host] 上，凭据 / 指纹必须
  /// 与 [binding] 一致（吊销 / 重新配对让会话失效，绝不换到另一个媒体库）。
  ///
  /// 「换绑定」与「关会话」是两件事：host 与绑定都没变时现有通道原样复用（只更新
  /// 落在哪条地址）；确实换了通道时旧通道**退役**（[InterconnectHostChannel.retire]：
  /// 在途请求与已交出的流跑完再关）。硬关只留给登出与一次性会话的销毁
  /// （[_closeSession]）。连接类失败由 [_throwChannelFailure] 把会话置脏，暂定与解析
  /// 后的绑定同一份行为（XVEF3huDTF）。
  void _bindSession(
    InterconnectHostRef host,
    InterconnectHostBinding binding, {
    required String baseUrl,
    required String? addressFingerprint,
    InterconnectHostChannel? channel,
  }) {
    final InterconnectHostChannel? current = _channel;
    if (channel != null) {
      if (!identical(channel, current)) {
        current?.retire();
        _channel = channel;
      }
    } else if (!_channelIs(current, host, binding)) {
      current?.retire();
      _channel = _newChannel(host, binding);
    }
    _baseUrl = baseUrl;
    _activeFingerprint = addressFingerprint;
    _activeToken = binding.token;
  }

  /// 会话不再绑在任何 host 上（配置里已没有可用的配对）：旧通道退役，在途的跑完。
  void _unbindSession() {
    _channel?.retire();
    _channel = null;
    _baseUrl = null;
  }

  /// 硬关会话：在途请求以 cancelled 收尾。只给登出与一次性会话的销毁。
  void _closeSession() {
    _channel?.close();
    _channel = null;
    _baseUrl = null;
  }

  /// 在途的那一轮选路（[_ensureResolved] 单飞）。配置身份变了（[_loadConfig]）、
  /// 登出、关闭一次性会话时丢掉它，之后的调用方按新配置另起一轮。
  Future<void>? _resolveFlight;

  /// 会话没选路时，并发调用方共享同一轮选路（单飞）。
  ///
  /// 起播并行取流与开播位置（路线图 #3722 m3 gap-remote-4）后，两条请求会同时撞上
  /// 「还没选路」：各跑一轮 [_resolveSession] 不只是探测做两遍——两轮选中的候选
  /// 若不同（组内排序随谁先答而变），后完成的那轮会换掉前一轮刚绑定的通道（[_bindSession]），
  /// 在途请求落到另一台 host 的凭据上。
  /// 一轮结束（成功或失败）就清掉，下一次调用按 [_sessionResolved] 重新判断。
  ///
  /// 选路退避期内（见 [resolveBackoffInitial]）不探测，直接抛
  /// [SyncPeerUnreachableError]。
  Future<void> _ensureResolved() {
    if (_sessionResolved) return Future<void>.value();
    final Future<void>? inFlight = _resolveFlight;
    if (inFlight != null) return inFlight;
    if (resolveBackoffRemaining != null) {
      return Future<void>.error(SyncPeerUnreachableError());
    }
    late final Future<void> flight;
    flight = _resolveSession().whenComplete(() {
      if (identical(_resolveFlight, flight)) _resolveFlight = null;
    });
    _resolveFlight = flight;
    return flight;
  }

  /// 选定会话落在哪台 host、哪条地址上。只经 [_ensureResolved] 调用（单飞）。
  ///
  /// 会话层只回答「哪台 host」：逐台（按配对清单的组序）问那台 host 的通道一次带凭据
  /// 的轻量请求（[_probeChannel]），「哪条地址能发 / 证书对不对 / 凭据认不认」全由
  /// 通道那一份选路与钉扎闸判定——会话判可达的地址一定是通道肯发的地址，退避也按
  /// 通道的结局累计。全部 host 都不答：出现过凭据被拒就抛 [SyncAuthError]，否则
  /// [SyncPeerUnreachableError]（记一次选路失败）。
  Future<void> _resolveSession() async {
    if (_sessionResolved) return;
    final SyncRepository? staleRepo = _pairingReloadFailed ? _learnRepo : null;
    if (staleRepo != null) await _loadConfig(staleRepo);
    if (!_hasAnyCredential) {
      throw SyncAuthError(
        'Fushi server credentials not configured',
        kind: SyncAuthFailureKind.pairingNotConfigured,
      );
    }
    final int epoch = _resolveBackoffEpoch;
    final ({
      FushiClientUrl via,
      InterconnectHostRef host,
      InterconnectHostBinding binding,
      InterconnectHostChannel channel,
    })
    hit;
    try {
      hit = await _resolveViaChannels();
    } on SyncPeerUnreachableError {
      if (epoch == _resolveBackoffEpoch) _noteResolveFailure();
      rethrow;
    }
    resetResolveBackoff();
    _settleSession(
      hit.via,
      host: hit.host,
      binding: hit.binding,
      channel: hit.channel,
    );
    _sessionResolved = true;
    final SyncRepository? repo = _learnRepo;
    if (repo != null) {
      InterconnectAddressLearner(repo).refreshInBackground(hit.via);
    }
  }

  /// 会话落在 [via] 这条地址上（[channel] 是这台 [host]、这份 [binding] 的通道，刚经它
  /// 答过话）。选路（[_resolveSession]）与原地复核（[_probeActive]）共用：通道在同一台
  /// host 的地址之间换路是它自己的事，但会话记的「已选地址」（[resolvedHostBaseUrl]、
  /// 资产层基址、native 播放器的钉扎登记）必须跟着通道实际走的那条，不能停在已经
  /// 答不上的旧地址。
  void _settleSession(
    FushiClientUrl via, {
    required InterconnectHostRef host,
    required InterconnectHostBinding binding,
    required InterconnectHostChannel channel,
  }) {
    final String normalized = WebDavOps.normalizeUrl(via.url);
    final InterconnectHostChannel? before = _channel;
    final String? baseBefore = _baseUrl;
    _bindSession(
      host,
      binding,
      baseUrl: normalized,
      addressFingerprint: via.fingerprintSha256,
      channel: channel,
    );
    // 资产层的 id 嵌着落盘那一刻的基址：换了通道或换了地址，同步根缓存作废。
    if (!identical(before, _channel) || baseBefore != normalized) {
      _rootFolderId = null;
    }
    _registerPinnedNativeOrigin(normalized, via.fingerprintSha256);
    _adoptActiveCandidate(via);
  }

  /// 选路：逐台 host、逐份绑定问通道。答话的那条通道直接成为会话通道
  /// （不另建）；会话现有的通道落在同一台 host、同一份绑定上时就问它本身，在途请求
  /// 不受影响。
  Future<
    ({
      FushiClientUrl via,
      InterconnectHostRef host,
      InterconnectHostBinding binding,
      InterconnectHostChannel channel,
    })
  >
  _resolveViaChannels() async {
    SyncAuthError? authError;
    // 逐台 host 问一次：同一台 host 的多条地址（同 hostId、被认领的老地址、同一份凭据
    // 的老条目）由那台的通道在组内换路，这里不按地址行各问一遍（[HostIdentity.of]
    // 唯一口径，[interconnectPeerRepresentatives]）。
    for (final FushiClientUrl candidate in interconnectPeerRepresentatives(
      _book,
      _candidates,
    )) {
      final InterconnectHostRef host = InterconnectHostRef.ofRow(candidate);
      for (final InterconnectHostBinding binding in _bindingsOf(host)) {
        final InterconnectHostChannel? current = _channel;
        final bool reuse = _channelIs(current, host, binding);
        final InterconnectHostChannel channel = reuse
            ? current!
            : _newChannel(host, binding);
        bool adopted = false;
        try {
          final FushiClientUrl? via = await _probeChannel(channel);
          if (via != null) {
            adopted = true;
            return (via: via, host: host, binding: binding, channel: channel);
          }
        } on SyncAuthError catch (e) {
          // BUG-1550：这台拒了我的凭据，不株连其余 host；全部试完才报。
          authError = e;
        } finally {
          if (!reuse && !adopted) channel.close();
        }
      }
    }
    if (authError != null) throw authError;
    // BUG-1693：类型化，错误文案层给出「配对设备无法连接」的可操作提示。
    throw SyncPeerUnreachableError();
  }

  /// 问一次 [channel] 的 host：带凭据的 `PROPFIND /`（`Depth: 0`，最老的 host 也有）。
  /// 答了 → 实际走的那条地址；连不上 / 证书不符 / 配对已不在 / host 报错 → null
  /// （记一行日志，区分「host 在跑但报错」与「连不上」，HBK-AUDIT-166）；凭据被拒
  /// （401）与 host 按策略拒绝（403，带 host 原文，BUG-1323）→ [SyncAuthError]。
  Future<FushiClientUrl?> _probeChannel(InterconnectHostChannel channel) async {
    final InterconnectChannelResponse res;
    try {
      res = await channel.send(
        'PROPFIND',
        '/',
        headers: const <String, String>{'Depth': '0'},
        body: InterconnectRequestBody.bytes(
          utf8.encode(WebDavOps.propfindBody),
          contentType: 'application/xml; charset=utf-8',
        ),
        timeout: InterconnectSyncBackend.sessionProbeTimeout,
        idempotent: true,
      );
    } on InterconnectChannelException catch (e) {
      switch (e.kind) {
        case InterconnectChannelFailure.authRejected:
          // BUG-2377：互联的凭据是配对 token，不是登录会话。
          throw SyncAuthError(
            'Authentication failed',
            kind: SyncAuthFailureKind.pairingRejected,
          );
        case InterconnectChannelFailure.cancelled:
          throw SyncBackendError(
            'interconnect session closed: PROPFIND /',
            isRetryable: true,
          );
        case InterconnectChannelFailure.notPaired:
        case InterconnectChannelFailure.unreachable:
        case InterconnectChannelFailure.certificateMismatch:
          debugPrint('[fushi-client] probe failed for ${channel.host}: $e');
          return null;
      }
    }
    if (res.statusCode == 403) {
      _checkStatus(403, 'PROPFIND /', serverReason: _HostReply(res).errorBody);
    }
    if (res.statusCode >= 400) {
      debugPrint(
        '[fushi-client] probe failed for ${channel.host}: '
        'Server returned ${res.statusCode}',
      );
      return null;
    }
    return res.via;
  }

  /// 原地复核会话已选的那台 host（[probeHostReachability]）：问会话通道。答得上 →
  /// true，会话的已选地址跟到通道这次实际走的那条（[_settleSession]；地址没变则什么都
  /// 不动）；凭据被拒 → [SyncAuthError]。
  Future<bool> _probeActive() async {
    final InterconnectHostChannel? channel = _channel;
    if (channel == null) return false;
    try {
      final FushiClientUrl? via = await _probeChannel(channel);
      if (via == null) return false;
      final InterconnectHostBinding? binding = channel.binding;
      if (binding != null &&
          identical(_channel, channel) &&
          _sessionResolved &&
          WebDavOps.normalizeUrl(via.url) != _baseUrl) {
        _settleSession(
          via,
          host: channel.host,
          binding: binding,
          channel: channel,
        );
      }
      return true;
    } on SyncAuthError {
      rethrow;
    } on SyncBackendError {
      return false;
    }
  }

  /// BUG-2455：https host 的 TOFU 指纹登记给 app 内置中继，让 native 播放器
  /// （libmpv / ffmpeg）取这台 host 的视频流时由 Dart 侧钉扎 TLS，而不是各平台
  /// libmpv 自己去判自签证书（curl 后端默认校验 → 一律打不开）。明文 http host
  /// 每次解析都登记（幂等覆盖）：重新配对换了证书时指纹跟着刷新。解析成明文
  /// http 的 host 则**撤销**同一 (host, port) 的登记（host 关了 TLS 后重新配对，
  /// 端口不变）——残留旧指纹会让中继把明文请求硬升 https 去握手明文端口。
  static void _registerPinnedNativeOrigin(
    String baseUrl,
    String? fingerprintSha256,
  ) {
    final Uri base = Uri.parse(baseUrl);
    if (!base.isScheme('https') ||
        fingerprintSha256 == null ||
        fingerprintSha256.isEmpty) {
      unregisterPinnedNativeOrigin(host: base.host, port: base.port);
      return;
    }
    registerPinnedNativeOrigin(
      host: base.host,
      port: base.port,
      fingerprintSha256: fingerprintSha256,
    );
  }

  /// BUG-1550：是否至少有一个已启用候选拿得出凭据（行内凭据）。
  bool get _hasAnyCredential =>
      _candidates.any((FushiClientUrl u) => interconnectTokenFor(u) != null);

  @override
  Future<void> authenticate({required SyncRepository repo}) async {
    // 用户显式登录 / 测试连接：当场探测，不受选路退避约束。
    resetResolveBackoff();
    await _loadConfig(repo);
    if (_candidates.isEmpty || !_hasAnyCredential) {
      throw SyncAuthError(
        'Fushi server credentials not configured',
        kind: SyncAuthFailureKind.pairingNotConfigured,
      );
    }
    // Probes + selects a reachable address (or throws), confirming the token
    // is accepted by the server.
    await _ensureResolved();
  }

  @override
  Future<void> signOut({required SyncRepository repo}) async {
    _closeSession();
    _candidates = const <FushiClientUrl>[];
    _book = HostIdentityBook<FushiClientUrl>(const <FushiClientUrl>[]);
    _sessionResolved = false;
    _resolveFlight = null;
    _activeCandidate = null;
    resetResolveBackoff();
    // 登出后配置身份归零，下次 restoreAuth 必然重探测（BUG-1183）。
    _configSignature = null;
    await repo.updateFushiClientUrls(
      (List<FushiClientUrl> _) => const <FushiClientUrl>[],
    );
  }

  @override
  Future<bool> restoreAuth(SyncRepository repo) async {
    await _loadConfig(repo);
    if (_candidates.isEmpty || !_hasAnyCredential) {
      _unbindSession();
      _sessionResolved = false;
      _resolveFlight = null;
      return false;
    }
    // BUG-1559：已经探明可达的会话不得被重建成「候选[0]」。
    //
    // [_loadConfig] 已经拿配置签名判完「会话该不该重来」（BUG-1183）：配置真变了
    // 就会把 [_sessionResolved] 置 false。可旧实现不管那个判决，无条件跑
    // [_bindProvisionalSession]，把 [_channel] / [_activeFingerprint] / [_activeToken] 打回第一个
    // 格式合法的候选——而 [_sessionResolved] 仍是 true，[_ensureResolved] 直接 return。
    // 净效果：切一次页面，会话就从「探明可达的那台」静默地滑回候选[0]（常常
    // 是一条当前不可达的旧地址），且因为已标「已解析」而**永不重探**，往后每一次
    // 请求都打到错地址。故会话已解析且句柄还在时，原封不动地保留它。
    if (_sessionResolved && _baseUrl != null) return true;
    _bindProvisionalSession();
    return _baseUrl != null;
  }

  @override
  Future<void> refreshAuth() async {}

  /// 关掉连接句柄。只给 [InterconnectSyncBackend.scopedToHost] 的一次性实例用——
  /// 单例与进程同寿，从不调它。
  void closeScopedSession() {
    assert(
      _candidateFilter != null,
      'closeScopedSession is only for scopedToHost instances',
    );
    _closeSession();
    _sessionResolved = false;
    _resolveFlight = null;
    _activeCandidate = null;
    // 撤掉退避期间挂的可达性观察者：一次性实例用完即弃，不能留在全局表里。
    resetResolveBackoff();
  }

  // ── Folder operations ─────────────────────────────────────────────

  @override
  Future<String> findOrCreateRootFolder() async {
    await _ensureResolved();
    final String? known = _rootFolderId;
    if (known != null) return known;

    final path = '${_baseUrl!}/$kSyncRootFolderName/';
    await _dav.ensureCollection(path);
    _rootFolderId = path;
    return path;
  }

  /// 对端 host 的 `liveLibrary` 能力快照（功能入口的显隐、发请求前的把关都读它）。
  /// 老 host（没有能力端点，404 / 405）= [HostCapabilities.legacyHost]，每一位都未声明。
  /// 网络 / 鉴权失败照常抛给调用方记错误；应答体不是 JSON → [FormatException]。
  ///
  /// 能力只有这一个读取点，读的是 [InterconnectHostChannel.capabilities] 那一份进程级
  /// 缓存（BUG-5603）：每次都问 host，但带 `If-None-Match` 重验，能力表没变时 host 回
  /// 304 空体。不设有效期——同一地址上的 host 可能被换成老版本 / 改了设置；同一轮同步
  /// 里的复用由编排器按轮持有（`peer_gaps.part.dart`）。
  ///
  /// 能力位一律经 [HostCapabilities] 按 [HostCapability] 读，不在调用点写键名字面量。
  Future<HostCapabilities> hostCapabilities() async {
    await _ensureResolved();
    final InterconnectChannelResponse res;
    try {
      res = await _requireChannel().capabilities(timeout: requestTimeout);
    } on InterconnectChannelException catch (e, stack) {
      _throwChannelFailure(
        e,
        stack,
        'GET',
        Uri(path: '/api/capabilities'),
        requestTimeout,
      );
    }
    if (res.statusCode == 404 || res.statusCode == 405) {
      return HostCapabilities.legacyHost;
    }
    _checkStatus(res.statusCode, 'GET /api/capabilities');
    return _readRemoteJson(
      res.text,
      'GET /api/capabilities',
      HostCapabilities.fromDocument,
    );
  }

  /// 按用户起的名字寻址的条目（书名、音频库显示名）在当前 host 上的地址段。
  ///
  /// 名字能当一个路径段就用它本身，不问 host。不能的（含斜杠等）要不透明标识，发之前确认
  /// host 认识：老 host 会把标识当成书名收下，对它只能照旧发 `%2F`，由它拒收。
  ///
  /// 在 `_ensureResolved` / `_resolvedForLive` 之前取：取完之后到发出请求之间不再有等待，
  /// 问的和发的是同一台 host。
  Future<String> _titleSegment(String title) async =>
      !LibraryItemAddress.isPlain(title) &&
          (await hostCapabilities()).has(HostCapability.opaqueItemAddress)
      ? LibraryItemAddress.encodeOpaque(title)
      : LibraryItemAddress.plainSegment(title);

  // ── 字节传输 ──────────────────────────────────────────────────────

  @override
  Future<void> putAsset(
    String namespaceId,
    String name,
    File file, {
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    final String fileName = name;
    final path = '$namespaceId${Uri.encodeComponent(fileName)}';
    final length = await file.length();
    final _HostRequest req = _request('PUT', path);
    req.setHeader('Content-Type', WebDavOps.guessContentType(fileName));
    req.setHeader('Content-Length', '$length');
    int bytesUploaded = 0;
    req.addStream(
      file.openRead().map((chunk) {
        bytesUploaded += chunk.length;
        onProgress?.call(
          length > 0 ? bytesUploaded / length : 0,
          bytesUploaded,
        );
        return chunk;
      }),
    );
    final _HostReply res = await _sendUnbounded(req);
    _checkStatus(res.statusCode, 'PUT $path');
  }

  @override
  Future<void> getAsset(
    String assetId,
    File destination, {
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    await downloadContentFile(
      fileId: assetId,
      destination: destination,
      onProgress: onProgress,
    );
  }

  /// 把 host 上 [fileId]（绝对 URL：资产、书 / 词典 / 有声书包、视频片段）落到
  /// [destination]，带断点续传与整体校验。各域端点与 [getAsset] 共用这一条下载路径。
  ///
  /// [cancelSignal] 完成 = 中止传输并抛 [RemoteDownloadCancelled]（`.part` 留着）。
  Future<void> downloadContentFile({
    required String fileId,
    required File destination,
    SyncTransferProgress? onProgress,
    Future<void>? cancelSignal,
  }) async {
    // Range 续传（视频 TODO-819 同款范式推广到库包下载：epub/词典/有声书/本地
    // 音频）。host 包端点带 ETag + If-Range（导出缓存保证字节稳定，滑动 TTL）；
    // 验证器经 `.part.etag` 侧车持久化，续传时以 If-Range 携带——host 字节换代
    // 则收 200 全量重写，绝不拼错字节。旧 host 无 Range 支持时同样收 200 → 丢弃
    // 旧 part 从 0，零兼容破坏。拼完按响应声明的总长 + Repr-Digest 整体校验。
    //
    // Sn4fYseBt4：收包循环放后台 isolate——在 UI isolate 上收，阅读器 / 歌词模式
    // 一占满帧预算，socket 读就被推迟，吞吐掉七成以上（见
    // interconnect_package_download.dart 文件头）。isolate 里建不了通道，它在会话
    // 已选定的那条地址上直连（[InterconnectRoute]，通道的数据面）。
    void progress(int received, int? total) {
      if (total != null && total > 0) {
        onProgress?.call(received / total, received);
      }
    }

    final String? base = _baseUrl;
    final String? fp = _activeFingerprint;
    final String? token = _activeToken;
    final bool pinned = fp != null && fp.isNotEmpty;
    bool cancelled = false;
    if (cancelSignal != null) {
      unawaited(cancelSignal.then((_) => cancelled = true));
    }
    try {
      if (base != null &&
          token != null &&
          (pinned || InterconnectSyncBackend.debugIsolateUnpinnedDownloads)) {
        await runPinnedPackageDownloadInIsolate(
          PinnedPackageDownloadSpec(
            url: fileId,
            destinationPath: destination.path,
            baseUrl: base,
            token: token,
            pinnedFingerprint: pinned ? fp : null,
            connectionTimeout: requestTimeout,
            // 打包型包端点首字节（=打包耗时 + 整包摘要）给足余量；流内空闲超
            // downloadStallTimeout 即中断，保 part 从断点接着拉。
            firstByteTimeout: InterconnectSyncBackend.packageFirstByteTimeout,
            stallTimeout: InterconnectSyncBackend.downloadStallTimeout,
          ),
          onProgress: progress,
          cancelSignal: cancelSignal,
        );
        return;
      }
      await downloadWithResumeSidecar(
        url: fileId,
        destination: destination,
        firstByteTimeout: InterconnectSyncBackend.packageFirstByteTimeout,
        stallTimeout: InterconnectSyncBackend.downloadStallTimeout,
        verifyResponseIntegrity: true,
        open: (Uri uri, Map<String, String> headers) => _openPackageGet(
          uri,
          headers,
          context: fileId,
          cancelSignal: cancelSignal,
        ),
        onProgress: progress,
      );
    } catch (e) {
      // 取消打断的是连接，不是连不上：不报会话失效。
      if (cancelled) throw const RemoteDownloadCancelled();
      // 后台 isolate 的直连与响应体读取阶段的断流都不经 [_throwChannelFailure]：
      // 连接类失败在这里补报，让会话置脏换路（BUG-1693）。
      if (e is SocketException ||
          e is HandshakeException ||
          e is TimeoutException ||
          e is HttpException) {
        _sessionResolved = false;
      }
      rethrow;
    }
  }

  /// 包端点的一次 GET（带 Range / If-Range 等 [headers]）。保留原错误契约：
  /// 401/403 → [SyncAuthError]、404 → 可重试 [SyncBackendError]（上层认证/重试流依赖
  /// 这些类型）。416 放行给 [ResumableDownloader]——那是它「丢弃旧 part 从 0 重来」
  /// 的合法信号。
  Future<ResumableDownloadResponse> _openPackageGet(
    Uri uri,
    Map<String, String> headers, {
    required String context,
    Future<void>? cancelSignal,
  }) async {
    final ResumableDownloadResponse res = await _openStreamGet(
      uri,
      headers,
      abort: cancelSignal,
    );
    if (res.statusCode >= 400 && res.statusCode != 416) {
      res.stream.listen(null).cancel().ignore();
      _checkStatus(res.statusCode, 'GET $context');
    }
    if (cancelSignal == null) return res;
    return ResumableDownloadResponse(
      statusCode: res.statusCode,
      headers: res.headers,
      stream: _VideoEndpoints._cancellableBody(res.stream, cancelSignal),
    );
  }

  /// 丢掉已解析的会话：下一次操作重新选址。调用方在可重试的失败后调它，已选地址刚掉线
  /// 时重试才能换到下一条（HBK-AUDIT-157）。同步根是嵌着基址的绝对 URL，一并作废。
  @override
  void clearCache() {
    _rootFolderId = null;
    _sessionResolved = false;
  }

  // ── SyncAssetStore ────────────────────────────────────────────────

  @override
  Future<String> ensureNamespace(String name) async {
    await _ensureResolved();
    final root = '${_baseUrl!}/$kSyncRootFolderName/';
    final path = '$root${Uri.encodeComponent(name)}/';
    await _dav.ensureCollection(path);
    return path;
  }

  @override
  Future<String> ensureFolder(String parentId, String name) async {
    await _ensureResolved();
    final path = '$parentId${Uri.encodeComponent(name)}/';
    await _dav.ensureCollection(path);
    return path;
  }

  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) async {
    await _ensureResolved();
    final entries = await _dav.propfindChildren(namespaceId);
    return entries
        .where((e) => e.href != namespaceId)
        .map(
          (e) => AssetEntry(
            id: e.href,
            name: _stripTrailingSlash(e.displayName),
            isFolder: e.isCollection,
            modifiedAt: e.modifiedAt,
          ),
        )
        .toList();
  }

  @override
  Future<AssetEntry?> findAsset(String namespaceId, String name) async {
    await _ensureResolved();
    final path = '$namespaceId${Uri.encodeComponent(name)}';
    if (!await _dav.headFile(path)) return null;
    return AssetEntry(id: path, name: name);
  }

  /// 资产层的 JSON 读取原语（[SyncAssetStore.getJsonAsset]）：解码后的文档只交给
  /// `SyncAssetJson.readJsonAsset` 的解析回调（fushi_lints `fushi_remote_json_parse`）。
  @override
  Future<Object?> getJsonAsset(String assetId) async {
    await _ensureResolved();
    return _decodeRemoteJson(
      utf8.decode(
        await _dav.downloadBytes(
          assetId,
          maxBytes: WebDavOps.maxJsonDownloadSize,
          conditional: true,
        ),
      ),
      'GET ${Uri.tryParse(assetId)?.path ?? assetId}',
    );
  }

  @override
  Future<void> putJsonAsset(
    String namespaceId,
    String name,
    Object? json,
  ) async {
    await _ensureResolved();
    await _dav.uploadJson(namespaceId, name, json);
  }

  @override
  Future<Uint8List?> getBytesAsset(String assetId) async {
    await _ensureResolved();
    return _dav.downloadBytes(assetId, maxBytes: kSyncBytesAssetMaxBytes);
  }

  @override
  Future<void> putBytesAsset(
    String namespaceId,
    String name,
    Uint8List bytes,
  ) async {
    await _ensureResolved();
    await _dav.uploadBytes(
      namespaceId,
      name,
      bytes,
      'application/octet-stream',
    );
  }

  @override
  Future<void> deleteAsset(String id, {bool isFolder = false}) async {
    await _ensureResolved();
    // 服务端 _handleDelete 对目录 recursive 删、对文件单删；同一原语。
    // WebDavOps.deleteFile 已把服务端 404/已删除当作成功（幂等）；其它错误
    // （网络/权限/协议）必须自然抛出，否则 UI 会把真实失败误报为「已删除」。
    await _dav.deleteFile(id);
  }

  // ── Test connection ───────────────────────────────────────────────

  /// 互联「列清单」端点的共同骨架：解析会话 → GET → 逐条 fromJson（TODO-2120）。
  ///
  /// 经条件请求复用上一次的解析结果（[_getConditional]），每次交出一份新列表。
  ///
  /// 五个域此前各抄一份 12 行的同构代码。**降级必须逐域按现状显式传入**，
  /// 不能图省事统一给所有域打开：
  /// - [degradeOn404]：只有 videos / activity 这类**后加的**端点才降级——老 host 没有
  ///   它们，降级成空表是为了「不因老 server 缺端点让整页占位卡消失或转圈」。词典 /
  ///   书 / 本地音频 / 有声书是最老的端点，假定必然存在；给它们也加降级，会把「host
  ///   把库服务关了（404 `not_available`，旧版 host 是文本 `Library service off`）」从可见错误变成静默空列表——那是真实的
  ///   行为回归，不是「更健壮」。
  /// - 超时（BUG-1567）：所有域统一走 [requestTimeout] 封顶。此前只有 videos /
  ///   activity 有（旧 listTimeout），其余域在 host 停摆时永久转圈。
  Future<List<T>> _listRemote<T>(
    String path,
    T Function(Map<String, Object?> json) parse, {
    bool degradeOn404 = false,
  }) async {
    await _resolvedForLive();
    return <T>[
      ...?await _getConditional<List<T>>(
        path,
        (_HostReply res) => res.decodeList(
          (List<Object?> arr) => <T>[
            for (final Object? e in arr)
              parse((e as Map).cast<String, Object?>()),
          ],
        ),
        absentOn: degradeOn404 ? const <int>{404} : const <int>{},
      ),
    ];
  }

  // ── 条件 GET ───────────────────────────────────────────────────────

  /// 条件 GET 的上一次结果，键是路由（一条路由只有一种解析）。只在内存里，与本实例同寿。
  ///
  /// 一格里的 ETag 与结果出自同一次 200，互相配得上；并发的几次请求谁后写都对。
  final Map<String, _ConditionalSlot> _conditionalSlots =
      <String, _ConditionalSlot>{};

  static const int _conditionalSlotsMax = 48;

  /// 当前会话的配对身份：配置签名（地址集 / 启用 / 指纹 / 令牌，见
  /// [_sessionSignature]）+ 选中的 host 身份与凭据。任一变了（取消配对、重新配对、
  /// 换了一台 host），旧 ETag 不再带出去。同一台 host 的地址之间切换不算变。
  String get _conditionalScope =>
      '${_configSignature ?? ''}\n${_activeHostIdentity ?? ''}\n'
      '${_activeToken ?? ''}\n${_activeFingerprint ?? ''}';

  /// GET host 的 [route]，内容没变时复用上一次 [parse] 的结果（不下载、不解析）。
  /// 调用方先解析会话。
  ///
  /// - 手上有同一配对身份下带 ETag 的结果：带 `If-None-Match` 去问，304 就原样交回那个
  ///   对象，所以 [T] 必须是不可变的，或由调用方拷一份再交出去。
  /// - 内容变了但 host 还记得手上那份：只回变了的部分（`body_delta.dart`），在留着的正文上
  ///   改出整份再 [parse]；改出来的对不上 ETag 就不带条件重来一次。只有大正文留原文。
  /// - 老 host（200 不带 ETag）：不缓存，每次整份下载解析。
  /// - [absentOn] 里的状态码（老 host 无端点）→ null；连不上 / 超时 / 其它非 2xx / 解析
  ///   失败：清掉这一格再抛，下一次整份重来。
  /// - 每次都真的问一次 host、不合并并发请求：刚写过 host 的调用方要看到写后的内容。
  /// - [onReply]：200 与 304 都会拿到应答（读响应头）。
  /// - [keep]：结果留不留到下一次（缺省留）。
  Future<T?> _getConditional<T extends Object>(
    String route,
    T Function(_HostReply res) parse, {
    Set<int> absentOn = const <int>{},
    void Function(_HostReply res)? onReply,
    bool Function(T value)? keep,
    String? url,
  }) async {
    final String scope = _conditionalScope;
    final _ConditionalSlot? cached = switch (_conditionalSlots.remove(route)) {
      final _ConditionalSlot slot when slot.scope == scope && slot.value is T =>
        slot,
      _ => null,
    };
    final _HostRequest req = _request('GET', url ?? '$_apiBase$route');
    if (cached != null) {
      req.setHeader(HttpHeaders.ifNoneMatchHeader, cached.etag);
    }
    final Uint8List? base = cached?.body;
    req.setHeader(
      kBodyDeltaHeader,
      base == null ? kBodyDeltaNoBase : cached!.etag,
    );
    _HostReply res = await _send(req);
    if (res.statusCode == HttpStatus.notModified && cached != null) {
      onReply?.call(res);
      _conditionalSlots[route] = cached;
      return cached.value as T;
    }
    if (absentOn.contains(res.statusCode)) return null;
    if (res.statusCode < 200 || res.statusCode >= 300) {
      // BUG-1323：错误路径把服务端给的原因带上。含没带条件却回来的 304（host 契约外）：
      // 没有可复用的东西，按失败处理。
      _checkStatus(res.statusCode, 'GET $route', serverReason: res.errorBody);
      throw SyncBackendError('GET $route: unexpected HTTP ${res.statusCode}');
    }
    final String? etag = res.header(HttpHeaders.etagHeader);
    if (res.header(kBodyDeltaHeader) != null) {
      final Uint8List? whole = base == null || etag == null
          ? null
          : await _applyBodyDelta(base, res.bodyBytes, etag);
      if (whole == null) {
        // 这一格已经摘掉，重来就是不带条件的整份。
        return _getConditional<T>(
          route,
          parse,
          absentOn: absentOn,
          onReply: onReply,
          keep: keep,
          url: url,
        );
      }
      res = res.withBody(whole);
    }
    onReply?.call(res);
    final T value = parse(res);
    if (etag != null && etag.isNotEmpty && (keep?.call(value) ?? true)) {
      // 每次用过都重新放到最后，满了丢最久没用的（设备多时的设置快照）。
      if (_conditionalSlots.length >= _conditionalSlotsMax) {
        _conditionalSlots.remove(_conditionalSlots.keys.first);
      }
      _conditionalSlots[route] = _ConditionalSlot(
        scope,
        etag,
        value,
        res.bodyBytes.length >= kBodyDeltaMinBytes ? res.bodyBytes : null,
      );
    }
    return value;
  }

  /// 核对要对整份正文算 SHA-256，放到一次性 isolate 里（正文至少 [kBodyDeltaMinBytes]）。
  static Future<Uint8List?> _applyBodyDelta(
    Uint8List base,
    Uint8List delta,
    String etag,
  ) => runIsolateWithRoots(
    () => BodyDelta.decode(delta)?.apply(base, etag: etag),
    debugName: 'body-delta',
  );

  /// host 是否在 live 位置端点上宣告了带回执的写入契约（[kLiveWriteHeader]），按
  /// [_activeHostIdentity] 缓存：带头的成功响应记 true，不带头的成功响应记 false。
  final Map<String, bool> _liveWriteSupport = <String, bool>{};

  void _noteLiveWriteSupport(_HostReply res) {
    final String? host = _activeHostIdentity;
    if (host == null) return;
    _liveWriteSupport[host] = res.header(kLiveWriteHeader) == '1';
  }

  bool get _liveWriteKnownSupported {
    final String? host = _activeHostIdentity;
    return host != null && _liveWriteSupport[host] == true;
  }

  /// 测试单个互联地址是否可用。[fingerprint] 是该地址 TOFU 钉扎的自签证书 SHA-256
  /// 指纹（https 端点必带，明文 http 为 null）。**必须**随地址一起传入：新版 host 默认
  /// 开 TLS（applyFirstHostingTlsDefault），刚配对的地址就是 https + 自签证书；不带
  /// 指纹的裸 WebDavOps 会在自签 TLS 握手处失败，把「其实能连」的 host 误报成
  /// 连接失败（TODO-1330 / BUG：测试连接对已配对 https host 恒失败）。指纹非空 →
  /// pinned client（仅接受指纹相等的自签证书）；null → 明文 http 老路径不变。
  ///
  /// [url] 是可拨地址：`p2p://` 由调用方先经 [resolveInterconnectTransport] 换成本地
  /// 转发口。经转发口的请求要先等隧道打洞 / 接上中继，期限取会话选路问一台 host 的
  /// 那一档（[InterconnectSyncBackend.sessionProbeTimeout]），不用直连的 2 秒——否则
  /// 真实同步连得上的隧道在这里恒报超时。
  Future<void> testConnection({
    required String url,
    required String token,
    String? fingerprint,
  }) async {
    await testInterconnectRoute(
      InterconnectRoute(
        baseUrl: WebDavOps.normalizeUrl(url),
        token: token,
        fingerprint: fingerprint,
      ),
      timeout: interconnectPersistedUrl(url).startsWith('p2p://')
          ? InterconnectSyncBackend.sessionProbeTimeout
          : InterconnectSyncBackend.probeTimeout,
    );
  }
}

class InterconnectSyncBackend extends _InterconnectSession
    with
        _HostServiceEndpoints,
        _BookEndpoints,
        _ManifestEndpoints,
        _VideoMetadataEndpoints,
        _AudioEndpoints,
        _VideoEndpoints,
        _LivePushEndpoints,
        _RemoteDebugEndpoints
    implements
        RemoteBookClient,
        RemoteVideoClient,
        RemoteVideoGraphicSubtitleTrackFetch,
        RemoteVideoSidecarSubtitleFetch,
        RemoteVideoPlaybackSync,
        RemoteVideoPlaybackRelease,
        RemoteVideoQualityLimit,
        RemoteVideoFingerprintSource,
        RemoteVideoDanmakuKeyFetch,
        RemoteVideoWorkMetadataFetch,
        RemoteDiscShareSource,
        RemoteCoverFetcher,
        SourceShareRemote {
  InterconnectSyncBackend._() : super() {
    _followPairingWrites();
  }
  static final InterconnectSyncBackend instance = InterconnectSyncBackend._();

  /// Test seam: inject a fake reachability probe. [followPairingWrites] 同单例：
  /// 跟随配对列表写入（[_followPairingWrites]）；测试实例默认不挂，免得静态广播上
  /// 留下指向已关库的监听者。
  @visibleForTesting
  InterconnectSyncBackend.withProbe(
    FushiProbe probe, {
    bool followPairingWrites = false,
  }) : super(probe: probe) {
    if (followPairingWrites) _followPairingWrites();
  }

  /// 只连**一台** host 的会话（[hostId] 是 [HostIdentity.key]：配对记下 / 认领到的
  /// hostId，学不到 hostId 的老条目是它的地址伪 id）。
  ///
  /// [instance] 是进程级单例，选路跟着「哪台先答」走（[_ensureResolved]），所以它
  /// 回答不了「把这本词典推到**那台**服务器」。这里与 [InterconnectHostFanout]
  /// 的 `candidateFilter` 同一个办法：候选在 [_loadConfig] 里先按 host 身份筛掉，
  /// 选路 / 钉扎 / 凭据 / 断线换路 / 端点代码一字不改地复用。筛完一个候选都不剩 =
  /// 这台没配对（[restoreAuth] 返回 false）；这台的地址全连不上就抛
  /// [SyncPeerUnreachableError]，**绝不**落到别的 host 上。
  ///
  /// 实例不共享、用完即弃（调用方负责 [dispose]）；它与单例在同一把互联通道锁下
  /// 跑（[syncChannelScopeOf] 按类型给槽位）。
  ///
  /// [probe] 是可达性探测的测试缝（与 [InterconnectSyncBackend.withProbe] 同一个），
  /// 生产调用不传。
  InterconnectSyncBackend.scopedToHost(String hostId, {FushiProbe? probe})
    : super(
        probe: probe,
        candidateFilter:
            (FushiClientUrl candidate, HostIdentityBook<FushiClientUrl> book) =>
                book.identityOf(candidate)?.key == hostId,
      );

  /// How long to wait for a single address probe before treating it as
  /// unreachable and trying the next candidate. Short so LAN-first failover
  /// to WAN is quick when you are away from home.
  static const Duration probeTimeout = Duration(seconds: 2);

  /// 会话选路时问一台 host 的整段期限（选路 → 建连 → 应答，这台 host 的全部地址
  /// 共用）。比单地址的 [probeTimeout] 宽：里面含组内选路与换地址。
  static const Duration sessionProbeTimeout = Duration(seconds: 6);

  /// 下载健壮性（弱网，TODO-819 续）超时：
  /// - [downloadStallTimeout]：数据流两个 chunk 之间的最大空闲。超过即判定连接卡死并
  ///   中断（[ResumableDownloader] 保留 .part 可续传），而不是干等到 OS 级 TCP 超时
  ///   （弱网下可能几分钟像卡死）。给得比常规请求宽松，容忍慢但活着的链路。
  /// - [videoFirstByteTimeout]：视频是稳定磁盘文件、host 无需打包，首字节应很快。
  /// - [packageFirstByteTimeout]：书/有声书/词典包下载——host 要先导出临时包再流式，
  ///   首字节（=打包耗时）可能较慢，给足打包余量，远比视频宽松。
  static const Duration downloadStallTimeout = Duration(seconds: 45);
  static const Duration videoFirstByteTimeout = Duration(seconds: 30);
  static const Duration packageFirstByteTimeout = Duration(minutes: 5);

  /// 第一次选路失败后的退避时长。
  static const Duration resolveBackoffInitial = Duration(seconds: 2);

  /// 退避时长上限。
  static const Duration resolveBackoffMax = Duration(minutes: 2);

  /// 第 [failures] 次连续失败后的退避时长：[resolveBackoffInitial] × 2^(n-1)，
  /// 封顶 [resolveBackoffMax]。
  @visibleForTesting
  static Duration resolveBackoffFor(int failures) {
    if (failures <= 0) return Duration.zero;
    Duration delay = resolveBackoffInitial;
    for (int i = 1; i < failures && delay < resolveBackoffMax; i++) {
      delay *= 2;
    }
    return delay > resolveBackoffMax ? resolveBackoffMax : delay;
  }

  /// 测试缝：让明文 http 会话也走后台 isolate 下载（生产里明文会话留在当前 isolate，
  /// 因为它的 HttpClient 要经应用代理出口，而代理裁决是 UI isolate 的进程级状态）。
  @visibleForTesting
  static bool debugIsolateUnpinnedDownloads = false;

  /// 链路探测结果的有效期。
  ///
  /// 短：同一个基址（DDNS 域名）在家和在外面指的是两条完全不同的链路，样本放久了
  /// 就会拿家里的带宽给外面的起播做决定。过期后下一集起播重测一次（≤ 1.5 秒）。
  static const Duration kLinkSampleTtl = Duration(minutes: 3);
}

String _stripTrailingSlash(String value) =>
    value.endsWith('/') ? value.substring(0, value.length - 1) : value;

/// 推送请求带上本机存在起始时刻（[kPeerPushPresentSinceHeader]）。时刻未知（null）
/// 就不发——host 按「未报」处理，与旧版 client 同一判据，不编造时刻。
void _setPresentSinceHeader(_HostRequest req, int? presentSinceAt) {
  if (presentSinceAt == null) return;
  setInterconnectHeaderIn(
    req.headers,
    kPeerPushPresentSinceHeader,
    '$presentSinceAt',
  );
}

/// 一个互联会话所连 host 的基线作用域（BUG-4434）。
///
/// [identity] 是那台 host 的身份（[HostIdentity.of]）；null 只出现在测试替身（无
/// 作用域，用无后缀维度）。[serial] 是取 pin 时会话的作用域计数，同一作用域中途换走
/// 又换回也认得出来。
class InterconnectHostPin {
  const InterconnectHostPin({required this.identity, required this.serial});

  final HostIdentity? identity;
  final int serial;

  /// 身份是 hostId 时的 hostId；凭据作用域 / 无作用域为 null。
  String? get hostId => switch (identity) {
    HostIdIdentity(:final String hostId) => hostId,
    _ => null,
  };

  /// 基线维度的远端标签；无作用域为 null（用无后缀维度）。
  String? get tag => identity?.baselineTag;

  @override
  bool operator ==(Object other) =>
      other is InterconnectHostPin &&
      other.identity == identity &&
      other.serial == serial;

  @override
  int get hashCode => Object.hash(identity, serial);

  @override
  String toString() => 'InterconnectHostPin($identity#$serial)';
}

/// 旧无后缀基线行的领养决定（BUG-4434，由当前已启用候选算出）。
enum LegacyBaselineAdoption {
  /// 候选只有一个作用域（单 host，含只有老条目的单 host）：旧行全部归它。
  move,

  /// 候选有多个作用域：旧行属于哪台不可考，删掉，不领养。
  discard,

  /// 不动（认不出远端的测试替身 / 后端）。
  keep,
}

/// [InterconnectSyncBackend.liveHostScope] 的结果。
class InterconnectHostScope {
  const InterconnectHostScope({required this.pin, required this.adoption});

  final InterconnectHostPin pin;
  final LegacyBaselineAdoption adoption;
}

/// 会话在钉住之后换了 host（BUG-4434）：用旧 host 的基线对新 host 判定会把另一台
/// host 的值当成「对端单边改动」静默落到本机。抛出点在发请求之前，host 没收到请求。
class InterconnectHostChangedException implements Exception {
  const InterconnectHostChangedException({
    required this.expected,
    required this.actual,
  });

  final InterconnectHostPin expected;
  final HostIdentity? actual;

  @override
  String toString() =>
      'InterconnectHostChangedException: session moved off $expected';
}

/// 一条 live 播放位置：毫秒位置 + host 记下的时间戳。
typedef LivePosition = ({int positionMs, int updatedAtMs});

/// live 位置写入的结局与 host 写后的当前值（读不到时为 null）。
typedef LivePositionPush = ({LivePushStatus status, LivePosition? hostNow});

/// live 书进度写入的结局与 host 写后的当前进度（读不到时为 null）。
typedef LiveBookProgressPush = ({
  LivePushStatus status,
  RemoteBookProgress? hostNow,
});

/// 一次远端播放会话签下的流票（BUG-4461）。[released] 之后再签回来的票收到即释放。
final class _PlaybackTicketSession {
  bool released = false;
  final List<({String base, String ticket})> tickets =
      <({String base, String ticket})>[];
}

/// 一次主机版本应答：答话那台 host 的身份（`InterconnectSyncBackend
/// .connectedHostIdentity` 口径）与它的状态；`status == null` = 这台 host 不提供
/// 远程更新（老 host / 无头服务端 404）。
typedef HostUpdateAnswer = ({String host, HostUpdateStatus? status});

/// 主机版本请求被钉在 [expected] 这台 host 上，而会话此刻连的是 [actual]：请求没有
/// 发出。对调用方等同于「那台 host 现在问不到」（BUG-4457）。
class HostUpdateOtherHost implements Exception {
  const HostUpdateOtherHost({required this.expected, required this.actual});

  final String expected;
  final String actual;

  @override
  String toString() =>
      'HostUpdateOtherHost(expected: $expected, actual: $actual)';
}

/// 会话的配对配置快照（见 [InterconnectSyncBackend._pairing]）。
final class _SessionPairing implements InterconnectPairingSource {
  const _SessionPairing(this._session);

  final _InterconnectSession _session;

  /// 会话在 [_InterconnectSession._loadConfig] 时读到的配对账本（地址行与行内凭据）：
  /// 身份按它现算（[HostIdentity.of]），与会话记账用的是同一份。
  @override
  Future<HostIdentityBook<FushiClientUrl>> getHostIdentityBook() =>
      SynchronousFuture<HostIdentityBook<FushiClientUrl>>(_session._book);
}

/// 一次互联请求的描述（端点代码填，[InterconnectSyncBackend._send] 交给通道）。
final class _HostRequest {
  _HostRequest(this.method, String target) : uri = Uri.parse(target);

  final String method;

  /// 只用它的路径与查询；发往哪条地址由通道选。
  final Uri uri;

  final Map<String, String> headers = <String, String>{};

  /// 请求体已开始写出后传输失败时能否换地址重发；null = 按方法（GET / HEAD 可以）。
  bool? idempotent;

  List<int>? _bytes;
  Stream<List<int>>? _stream;

  void setHeader(String name, String value) => headers[name] = value;

  void add(List<int> bytes) => _bytes = bytes;

  /// 流式请求体。通道最多打开它一次：流一旦开始写出就不再换地址重放。
  void addStream(Stream<List<int>> stream) => _stream = stream;

  String? _take(String name) {
    final String lower = name.toLowerCase();
    for (final String key in headers.keys) {
      if (key.toLowerCase() == lower) return headers[key];
    }
    return null;
  }

  /// 不含 `Content-Type` / `Content-Length` 的请求头（这两个随 [body] 走）。
  Map<String, String> get plainHeaders => <String, String>{
    for (final MapEntry<String, String> e in headers.entries)
      if (e.key.toLowerCase() != 'content-type' &&
          e.key.toLowerCase() != 'content-length')
        e.key: e.value,
  };

  InterconnectRequestBody? get body {
    final String contentType =
        _take('Content-Type') ?? 'application/octet-stream';
    final Stream<List<int>>? stream = _stream;
    if (stream != null) {
      return InterconnectRequestBody.stream(
        () => stream,
        contentLength: int.tryParse(_take('Content-Length') ?? ''),
        contentType: contentType,
      );
    }
    final List<int>? bytes = _bytes;
    if (bytes == null) return null;
    return InterconnectRequestBody.bytes(
      bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
      contentType: contentType,
    );
  }
}

/// 互联 host 回的 JSON 的**唯一**解码点：本库里 `dart:convert` 的解码只许出现在这里，
/// 结果只许直接交给形状边界 [parseRemoteJson]（[_readRemoteJson]）或作为资产层原语
/// [InterconnectSyncBackend.getJsonAsset] 的返回值（消费方经
/// `SyncAssetJson.readJsonAsset` 解析）——fushi_lints `fushi_remote_json_parse` 按已解析
/// 元素钉住。不是 JSON → [FormatException]（带端点）。
Object? _decodeRemoteJson(String text, String context) {
  try {
    return jsonDecode(text);
  } on FormatException catch (e) {
    throw FormatException('$context: response is not JSON (${e.message})');
  }
}

/// 解码 host 应答并交给 [parse]（`fromJson` 一类）。
///
/// 对端数据是不可信输入：版本偏差、反代回的 200 错误页、别的设备写坏的文件都可能
/// 让它不是 JSON 或形状不对。那不是本机的程序错误——解码与取值一律定型成
/// [FormatException]（带端点），由同步错误边界按「这个维度失败」处理，其余维度照常；
/// 绝不能以 `TypeError` / `NoSuchMethodError`（`Error`）的形式冲出整轮同步。
///
/// 机制在类型上：解码结果**只**交给 [parse]，而 [parse] 整段跑在形状边界
/// [parseRemoteJson] 里；[parse] 交出的值不得含原始 JSON（恒等回调会把文档原样带出
/// 边界）或惰性值（取值推迟到边界外），由 fushi_lints `fushi_remote_json_parse` 钉住。
T _readRemoteJson<T>(
  String text,
  String context,
  T Function(Object? json) parse,
) => parseRemoteJson(context, _decodeRemoteJson(text, context), parse);

/// [_readRemoteJson] 的「不是 JSON / 形状不符就当没有」版（回执 / 可选应答体）。
T? _tryReadRemoteJson<T>(String text, T? Function(Object? json) parse) {
  try {
    return _readRemoteJson<T?>(text, 'optional response', parse);
  } on FormatException {
    return null;
  }
}

/// 条件 GET 的一格缓存：配对身份、host 给的 ETag、同一次应答解析出的结果。
final class _ConditionalSlot {
  const _ConditionalSlot(this.scope, this.etag, this.value, this.body);

  final String scope;
  final String etag;
  final Object value;

  /// 大正文的原文，下次内容变了时当增量的基底；小正文不留（null），变了就整份再下。
  final Uint8List? body;
}

/// host 的一份完整应答（任何状态码）。

final class _HostReply {
  _HostReply(this._response, {this.context = 'interconnect response'});

  final InterconnectChannelResponse _response;

  /// 这次请求的 `METHOD path`（不带查询串），进解析失败的错误消息。
  final String context;

  /// 解码并交给 [parse]（`fromJson` 一类）；不是 JSON / 形状不符 → [FormatException]。
  /// 对端数据只在 [parse] 里可见（见 [_readRemoteJson]）。
  T decode<T>(T Function(Object? json) parse) =>
      _readRemoteJson(text, context, parse);

  /// [decode] 的「应答体必须是 JSON 对象」版。
  T decodeObject<T>(T Function(Map<String, dynamic> json) parse) =>
      decode((Object? json) {
        if (json is! Map) {
          throw FormatException('$context: expected a JSON object');
        }
        return parse(Map<String, dynamic>.from(json));
      });

  /// [decode] 的「应答体必须是 JSON 数组」版。
  T decodeList<T>(T Function(List<Object?> json) parse) =>
      decode((Object? json) {
        if (json is! List) {
          throw FormatException('$context: expected a JSON array');
        }
        return parse(json);
      });

  /// 「不是 JSON / 形状不符就当没有」版（回执、可选的拒绝原因）：两种情况都回 null。
  T? tryDecode<T>(T? Function(Object? json) parse) =>
      _tryReadRemoteJson(text, parse);

  /// 同一个应答，正文换成 [body]（由增量还原出来的整份）。
  _HostReply withBody(Uint8List body) => _HostReply(
    InterconnectChannelResponse(
      statusCode: _response.statusCode,
      bodyBytes: body,
      headers: _response.headers,
      via: _response.via,
    ),
    context: context,
  );

  int get statusCode => _response.statusCode;
  String get text => _response.text;
  Uint8List get bodyBytes => _response.bodyBytes;

  /// 响应头 [name]（大小写不敏感）。
  String? header(String name) => _response.header(name);

  /// 错误应答体里 host 给的拒绝原因（BUG-1323）；没有可读的原因 → null。应答体按
  /// UTF-8 宽松解码（[InterconnectChannelResponse.text]），解析是纯字符串处理，没有
  /// 会失败的输入。
  SyncErrorBody? get errorBody {
    final String type = (header('content-type') ?? '').toLowerCase();
    return parseSyncErrorBody(text, declaredHtml: type.startsWith('text/html'));
  }
}

/// 互联资产层用到的 WebDAV 动词，经会话的请求漏斗发出（与 [WebDavOps] 的
/// 同名方法同一份状态码契约；回包解析复用 [WebDavOps.parsePropfindResponse]）。
final class _InterconnectDav implements DavPathOps {
  _InterconnectDav(this._session);

  final _InterconnectSession _session;

  _HostRequest _propfind(String path, String depth) =>
      _session._request('PROPFIND', path)
        ..idempotent = true
        ..setHeader('Depth', depth)
        ..setHeader('Content-Type', 'application/xml; charset=utf-8')
        ..add(utf8.encode(WebDavOps.propfindBody));

  @override
  Future<void> ensureCollection(String path) async {
    final _HostReply check = await _session._send(_propfind(path, '0'));
    if (check.statusCode == 207) return;
    final _HostReply mkcol = await _session._send(
      _session._request('MKCOL', path)..idempotent = true,
    );
    if (mkcol.statusCode >= 400 && mkcol.statusCode != 405) {
      throw SyncBackendError('Failed to create folder: ${mkcol.statusCode}');
    }
  }

  @override
  Future<List<DavEntry>> propfindChildren(String path) =>
      propfindDepth(path, '1');

  /// 语义同 [WebDavOps.propfindDepth]。
  Future<List<DavEntry>> propfindDepth(String path, String depth) async {
    final _HostReply res = await _session._send(_propfind(path, depth));
    if (res.statusCode == 401) {
      throw SyncAuthError(
        'Authentication failed',
        kind: SyncAuthFailureKind.pairingRejected,
      );
    }
    // BUG-1323：403 带上服务端原文。
    if (res.statusCode == 403) {
      _session._checkStatus(403, 'PROPFIND $path', serverReason: res.errorBody);
    }
    if (res.statusCode != 207) {
      throw SyncBackendError(
        'PROPFIND failed: ${res.statusCode}',
        isRetryable: res.statusCode == 404,
      );
    }
    return WebDavOps.parsePropfindResponse(res.text, path);
  }

  @override
  Future<bool> headFile(String path) async {
    final _HostReply res = await _session._send(
      _session._request('HEAD', path),
    );
    return res.statusCode >= 200 && res.statusCode < 300;
  }

  /// [downloadBytes] 的 `conditional` 只留不大于这个字节数的响应体。
  static const int _keptBodyMaxBytes = 1024 * 1024;

  /// GET [fileId] 的整份响应体，超过 [maxBytes] 抛错。[conditional]：每轮都要重读的 JSON
  /// 资产（各设备的设置快照）内容没变就用上一次的字节。
  Future<Uint8List> downloadBytes(
    String fileId, {
    required int maxBytes,
    bool conditional = false,
  }) async {
    final Uint8List body;
    if (conditional) {
      body = (await _session._getConditional<Uint8List>(
        fileId,
        (_HostReply res) => res.bodyBytes,
        keep: (Uint8List bytes) => bytes.length <= _keptBodyMaxBytes,
        url: fileId,
      ))!;
    } else {
      final _HostReply res = await _session._send(
        _session._request('GET', fileId),
      );
      _session._checkStatus(res.statusCode, 'GET $fileId');
      body = res.bodyBytes;
    }
    if (body.length > maxBytes) {
      throw SyncBackendError('GET $fileId failed: response too large');
    }
    return body;
  }

  @override
  Future<void> putBytes(
    String path,
    List<int> bytes,
    String contentType,
  ) async {
    final _HostRequest req = _session._request('PUT', path)
      ..setHeader('Content-Type', contentType)
      ..add(bytes);
    final _HostReply res = await _session._send(req);
    _session._checkStatus(res.statusCode, 'PUT $path');
  }

  Future<void> uploadBytes(
    String folderId,
    String fileName,
    List<int> bytes,
    String contentType,
  ) =>
      putBytes('$folderId${Uri.encodeComponent(fileName)}', bytes, contentType);

  Future<void> uploadJson(String folderId, String fileName, Object? data) =>
      uploadBytes(
        folderId,
        fileName,
        utf8.encode(jsonEncode(data)),
        'application/json',
      );

  /// 服务端 404 / 已删除当作成功（幂等），其余错误抛出。
  Future<void> deleteFile(String path) async {
    final _HostReply res = await _session._send(
      _session._request('DELETE', path),
    );
    if (res.statusCode >= 400 && res.statusCode != 404) {
      throw SyncBackendError('DELETE failed: ${res.statusCode}');
    }
  }
}
