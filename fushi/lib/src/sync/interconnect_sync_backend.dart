import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:fushi_engine/media/video/dandanplay_file_key.dart'
    show DandanplayFileKey;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart'
    show VideoMetadataWork;
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart'
    show VideoMetadataLookup;
import 'package:fushi_engine/media/video/metadata/video_metadata_wire.dart';
import 'package:fushi_engine/media/video/stream_video_sync.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/media_link_sync.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart';
import 'package:fushi_engine/sync/online_library_sync.dart';
import 'package:fushi_engine/sync/tag_sync.dart';
import 'package:fushi_engine/sync/video_metadata_manifest.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi_core/fushi_core.dart' show ProgressOnlyPositionKind;
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/media/video/bluray/bluray_angle.dart'
    show parseBlurayAnglePath;
import 'package:fushi_engine/media/video/dvd/dvd_angle.dart'
    show parseDvdTitleAnglePath;
import 'package:fushi_engine/media/video/dvd/dvd_title_path.dart'
    show isDvdTitlePath;
import 'package:fushi_engine/sync/interconnect_denial.dart';
import 'package:fushi_engine/sync/interconnect_dav_tree_listing.dart';
import 'package:fushi_engine/sync/interconnect_service_config.dart';
import 'package:fushi_engine/sync/interconnect_source_share.dart';
import 'package:fushi/src/sync/interconnect_source_share_sync.dart'
    show SourceShareRemote;
import 'package:fushi_engine/sync/interconnect_profile_transfer.dart';
import 'package:fushi_engine/sync/sync_channel_scope.dart' show syncRemoteTag;
import 'package:fushi_engine/sync/host_update/host_update_protocol.dart';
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
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_backend_file_trio_mixin.dart';
import 'package:fushi/src/sync/sync_remote_listing.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart';
import 'package:fushi/src/sync/sync_utils.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi/src/utils/net/app_native_proxy.dart';
import 'package:fushi_engine/sync/ttu_models.dart';
import 'package:fushi/src/sync/webdav_ops.dart';
import 'package:fushi/src/sync/webdav_path_backend_mixin.dart';

/// Probes whether a single Fushi server URL is reachable with [token].
/// Returns true if reachable, false on connectivity failure/timeout, and
/// throws [SyncAuthError] if the server rejects the token.
typedef FushiProbe = Future<bool> Function(String url, String token);

/// TODO-961 M1: 按顺序探测 [candidates]（跳过 disabled），返回第一个可达的
/// [FushiClientUrl]（而非裸 URL），让调用方能取到该地址的钉扎指纹（https 走 pinned
/// client）。指纹是地址身份的一部分，故必须随选中地址一起流出。
///
/// BUG-1550：每个候选用**自己那份**凭据（[FushiClientUrl.token]，为空回落
/// [fallbackToken]）。因此一个候选的 [SyncAuthError] 不再株连其余候选——它只说明
/// 「这台的 token 过期/被吊销了」，换下一台继续探。全部候选都试完仍无可达者时：
/// 只要出现过鉴权拒绝就抛 [SyncAuthError]（让 UI 说「凭据被拒，请重新配对」），
/// 否则抛可重试的 [SyncBackendError]。
///
/// 升级前的行为（单一全局 token、第一台 401 即整体失败）在**只有一台对端**时逐字
/// 不变：唯一候选 401 → 循环结束 → 抛 SyncAuthError，与旧的立即 rethrow 等效。
Future<FushiClientUrl> resolveReachableFushiCandidate(
  List<FushiClientUrl> candidates,
  String fallbackToken,
  FushiProbe probe,
) async {
  SyncAuthError? authError;
  for (final FushiClientUrl candidate in candidates) {
    if (!candidate.enabled) continue;
    try {
      if (await probeFushiCandidate(candidate, fallbackToken, probe)) {
        reportInterconnectCandidateReached(candidate);
        return candidate;
      }
      // 连不上：它若是选路缓存的胜出地址就作废，别在 TTL 内继续排组首（BUG-4278）。
      reportInterconnectCandidateUnreachable(candidate);
    } on SyncAuthError catch (e) {
      // 这台拒了我的凭据 —— 记下原因，继续问下一台。
      authError = e;
    }
  }
  if (authError != null) throw authError;
  // BUG-1693：类型化，让错误文案层给出「配对设备无法连接（对端可能未运行
  // Fushi）」的可操作提示，而不是裸英文原文上屏。
  throw SyncPeerUnreachableError();
}

/// 探测**一个**候选地址：用它自己那份凭据（[interconnectTokenFor]），https（带指纹）
/// 走 pinned client，明文 http 走可注入的 [probe]。可达 → true；拿不出凭据或连不上 →
/// false；凭据被拒 → 抛 [SyncAuthError]。[resolveReachableFushiCandidate] 的逐候选
/// 步骤与 [InterconnectSyncBackend.probeHostReachability] 复核已选地址共用这一处。
Future<bool> probeFushiCandidate(
  FushiClientUrl candidate,
  String fallbackToken,
  FushiProbe probe,
) async {
  final String? token = interconnectTokenFor(candidate, fallbackToken);
  if (token == null) return false;
  final String? fp = candidate.fingerprintSha256;
  // https 端点（带指纹）的可达性必须用 pinned client 探测——裸 [probe] 会因自签
  // TLS 握手失败把它误判不可达。明文 http（无指纹）仍走可注入的 [probe] 测试缝。
  return (fp != null && fp.isNotEmpty)
      ? _pinnedReachabilityProbe(candidate.url, token, fp)
      : probe(candidate.url, token);
}

/// TODO-961 M1: https 候选地址的固定 pinned 可达性探测（不经可注入的测试缝，因为
/// 它必须真正建立 pinned TLS 连接才有意义）。语义同 [_defaultFushiProbe]：可达 →
/// true，鉴权失败 → 抛 [SyncAuthError]（BUG-1550 起由调用方记下并继续问下一台，
/// 不再株连其余地址），其余失败 → false。
Future<bool> _pinnedReachabilityProbe(
  String url,
  String token,
  String fingerprint,
) async {
  WebDavOps? ops;
  try {
    ops = WebDavOps(
      baseUrl: WebDavOps.normalizeUrl(url),
      username: 'hibiki',
      password: token,
      connectionTimeout: InterconnectSyncBackend.probeTimeout,
      pinnedFingerprint: fingerprint,
      // BUG-2377：互联的凭据是配对 token，不是登录会话。
      unauthorizedKind: SyncAuthFailureKind.pairingRejected,
    );
    await ops.testConnection().timeout(InterconnectSyncBackend.probeTimeout);
    return true;
  } on SyncAuthError {
    rethrow;
  } catch (e) {
    debugPrint('[fushi-client] pinned probe failed for $url: $e');
    return false;
  } finally {
    ops?.close(force: true);
  }
}

/// Default probe: a short-timeout WebDAV connection test. Connectivity
/// failures and timeouts map to `false` (unreachable); a rejected token
/// surfaces as [SyncAuthError] so the resolver can tell "this peer revoked my
/// credential" apart from "this address is down" (BUG-1550: it moves on to the
/// next candidate either way, and only reports auth failure if none worked).
Future<bool> _defaultFushiProbe(String url, String token) async {
  WebDavOps? ops;
  try {
    ops = WebDavOps(
      baseUrl: WebDavOps.normalizeUrl(url),
      username: 'hibiki',
      password: token,
      // Bound the socket connect itself (WebDavOps defaults to 60s); the outer
      // .timeout only bounds the awaited future, not the underlying connect.
      connectionTimeout: InterconnectSyncBackend.probeTimeout,
      // BUG-2377：互联的凭据是配对 token，不是登录会话。
      unauthorizedKind: SyncAuthFailureKind.pairingRejected,
    );
    await ops.testConnection().timeout(InterconnectSyncBackend.probeTimeout);
    return true;
  } on SyncAuthError {
    rethrow;
  } catch (e) {
    // Unreachable, timed out, or the server returned an error — skip this
    // address, but log why so a running-but-erroring server is distinguishable
    // from "down" (HBK-AUDIT-166).
    debugPrint('[fushi-client] probe failed for $url: $e');
    return false;
  } finally {
    // force: abort any connect still in flight when we timed out, so an
    // unreachable address never leaks a socket lingering up to 60s.
    ops?.close(force: true);
  }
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

class InterconnectSyncBackend extends SyncBackend
    with
        SyncFolderCache,
        SyncBackendFileTrioMixin,
        SyncAssetStoreDefaults,
        WebDavPathBackendMixin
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
        RemoteListingCapable,
        SourceShareRemote {
  InterconnectSyncBackend._({FushiProbe? probe})
    : _probe = probe ?? _defaultFushiProbe,
      _candidateFilter = null;
  static final InterconnectSyncBackend instance = InterconnectSyncBackend._();

  /// Test seam: inject a fake reachability probe.
  @visibleForTesting
  InterconnectSyncBackend.withProbe(FushiProbe probe)
    : _probe = probe,
      _candidateFilter = null;

  /// 只连**一台** host 的会话（[hostId] 按 [remoteDictionaryHostIdOf] 口径：配对记下的
  /// hostId，老条目退到地址）。
  ///
  /// [instance] 是进程级单例，选路跟着「哪台先答」走（[_ensureResolved]），所以它
  /// 回答不了「把这本词典推到**那台**服务器」。这里与 [InterconnectPostTransport]
  /// 的 `candidateFilter` 同一个办法：候选在 [_loadConfig] 里先按 host 身份筛掉，
  /// 选路 / 钉扎 / 凭据 / 断线换路 / 端点代码一字不改地复用。筛完一个候选都不剩 =
  /// 这台没配对（[restoreAuth] 返回 false）；这台的地址全连不上就抛
  /// [SyncPeerUnreachableError]，**绝不**落到别的 host 上。
  ///
  /// 实例不共享、用完即弃（调用方负责 [dispose]）；它与单例在同一把互联通道锁下
  /// 跑（[syncChannelScopeOf] 按类型给槽位）。
  InterconnectSyncBackend.scopedToHost(String hostId, {FushiProbe? probe})
    : _probe = probe ?? _defaultFushiProbe,
      _candidateFilter = ((FushiClientUrl candidate) =>
          remoteDictionaryHostIdOf(candidate) == hostId);

  /// How long to wait for a single address probe before treating it as
  /// unreachable and trying the next candidate. Short so LAN-first failover
  /// to WAN is quick when you are away from home.
  static const Duration probeTimeout = Duration(seconds: 2);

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

  /// BUG-1567：把 [req] 发出并在 [requestTimeout] 内等到响应头；超时则中止请求
  /// （释放底层连接）并抛 [TimeoutException]，让挂死 host 降级为可重试失败。
  ///
  /// BUG-2717：超时消息带上方法与路径（不带 query，令牌与参数不进日志）。此前只有
  /// 「interconnect request timed out」，日志里分不清是哪个端点在 host 侧排队。
  Future<HttpClientResponse> _sendBounded(
    HttpClientRequest req, {
    Duration? timeout,
  }) {
    final Duration limit = timeout ?? requestTimeout;
    // XVEF3huDTF：互联端点的连接类失败（含本处超时）同样要让会话置脏换路——
    // 以前只有 [WebDavOps] 自有方法与建连失败会通知，经这里发送的几十个端点
    // 超时后会话仍钉在死地址上。
    final WebDavOps? ops = _ops;
    return req
        .close()
        .timeout(
          limit,
          onTimeout: () {
            req.abort();
            throw TimeoutException(
              interconnectRequestTimeoutMessage(req.method, req.uri, limit),
              limit,
            );
          },
        )
        .catchError((Object e, StackTrace stack) {
          ops?.reportConnectivityFailure(e);
          Error.throwWithStackTrace(e, stack);
        });
  }

  /// BUG-1567：在 [requestTimeout] 内读完 [res] 的 UTF-8 响应体（响应头到了但
  /// body 断流的对称封顶），超时抛 [TimeoutException]。
  Future<String> _readBodyBounded(HttpClientResponse res) {
    final WebDavOps? ops = _ops;
    return res
        .transform(utf8.decoder)
        .join()
        .timeout(requestTimeout)
        .catchError((Object e, StackTrace stack) {
          ops?.reportConnectivityFailure(e);
          Error.throwWithStackTrace(e, stack);
        });
  }

  /// [_readBodyBounded] 的原始字节版：同一超时与连通性上报，但不在本 isolate 做
  /// UTF-8 / JSON 解码——整份快照级的响应体（聚合，HBK-AUDIT-028）交给后台解码。
  Future<Uint8List> _readBodyBytesBounded(HttpClientResponse res) {
    final WebDavOps? ops = _ops;
    return res
        .fold<BytesBuilder>(
          BytesBuilder(copy: false),
          (BytesBuilder b, List<int> chunk) => b..add(chunk),
        )
        .then((BytesBuilder b) => b.takeBytes())
        .timeout(requestTimeout)
        .catchError((Object e, StackTrace stack) {
          ops?.reportConnectivityFailure(e);
          Error.throwWithStackTrace(e, stack);
        });
  }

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

  final FushiProbe _probe;

  /// 已启用之外再筛一道候选（[InterconnectSyncBackend.scopedToHost]）；null = 全部
  /// 已启用地址都是候选（单例）。
  final bool Function(FushiClientUrl candidate)? _candidateFilter;
  List<FushiClientUrl> _candidates = const <FushiClientUrl>[];
  String? _token;
  bool _sessionResolved = false;

  // ── 选路失败退避 ────────────────────────────────────────────────────────────
  //
  // 已选地址一掉线（[_sessionOps] 的 `onConnectivityError`）或重试前 [clearCache]，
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

  /// 第一次选路失败后的退避时长。
  static const Duration resolveBackoffInitial = Duration(seconds: 2);

  /// 退避时长上限。
  static const Duration resolveBackoffMax = Duration(minutes: 2);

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
    _resolveRetryAt = monotonicNow() + resolveBackoffFor(_resolveFailures);
    if (!_observingReachability) {
      _observingReachability = true;
      addInterconnectReachabilityObserver(_onPeerReachability);
    }
  }

  /// 别的互联请求（能力探测、远程复习、代下载…）经本会话某条候选地址拿到了应答：
  /// 对端活着，退避作废。
  void _onPeerReachability(FushiClientUrl candidate, bool reached) {
    if (!reached || _resolveRetryAt == null) return;
    final String? hostId = candidate.hostId;
    final String persisted = interconnectPersistedUrl(candidate.url);
    final bool ours = _candidates.any(
      (FushiClientUrl u) =>
          (hostId != null && hostId.isNotEmpty && u.hostId == hostId) ||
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

  WebDavOps? _ops;
  // TODO-961 M1: 当前选中地址的钉扎指纹（https 走 pinned client；http=null）。
  String? _activeFingerprint;

  /// BUG-1550：当前 [_ops] 里烧进 Basic 头的那份凭据。[WebDavOps] 只留 auth header、
  /// 不回吐口令，故在此镜像一份，用于判断「换了一台对端 = 要重建 ops」。
  String? _activeToken;

  // 文件夹缓存收敛进 [SyncFolderCache] mixin；路径式定位符覆写归一化钩子保持
  // 「缓存的 folderId 必以 `/` 结尾」不变量（BUG-845）。
  @override
  String normalizeFolderId(String id) => ensureFolderIdTrailingSlash(id);

  /// Test seam: force address resolution without performing a folder op.
  @visibleForTesting
  Future<void> ensureResolved() => _ensureResolved();

  /// 会话此刻是否已选定 host（选路已完成、没被掉线置脏）。为真时 [liveHostScope]
  /// 立即返回、不探测。给不能为此等一轮选路的只读调用方（库页卡片读位置基线，
  /// BUG-4436）：离线时宁可拿不到作用域，也不能让列表等探测超时。
  bool get sessionResolved => _sessionResolved;

  /// Test seam: the base URL the session has settled on.
  @visibleForTesting
  String? get activeBaseUrl => _ops?.baseUrl;

  /// 当前会话已选定的 host 地址（未解析 = null）。书架「彻底删除」二次确认据此
  /// 对上配对记录里的 host 展示名（反馈 nvlhtczbro）。
  String? get resolvedHostBaseUrl => _ops?.baseUrl;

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

  /// 会话所连 host 的基线作用域（[interconnectScopeIdentityOf]）：选中候选的
  /// hostId；老条目（无 hostId）认得出是哪台带 hostId 的 host 时取那台的，认不出时
  /// 按它实际使用的配对凭据分槽（URL 不是 host 身份，见取舍 T6；凭据是签发它的那台
  /// host 才认的随机值）。
  InterconnectScopeIdentity? _scopeIdentity;

  /// [_scopeIdentity] 每变一次（含首次解析）自增。[InterconnectHostPin] 记下取 pin 时
  /// 的值：同一作用域来回切换（a → b → a）也认得出中途换过 host。
  int _hostScopeSerial = 0;

  InterconnectScopeIdentity? _scopeIdentityOf(FushiClientUrl candidate) =>
      interconnectScopeIdentityOf(
        candidate,
        _candidates,
        fallbackToken: _token,
      );

  /// 先 [_ensureResolved]，再给出当前会话的基线作用域与旧无后缀基线的领养决定。
  /// 候选按 [interconnectScopeIdentityOf] 归到 host：全部候选只有一个作用域（单 host，
  /// 含只有老条目的单 host）→ 旧行搬给它（move）；多个 → 旧行来源不可考，删（discard）。
  /// 当前作用域是 hostId 时，同一台 host 的候选所用凭据曾经的凭据作用域（老条目学到
  /// hostId 之前写的）也并进来（[InterconnectHostScope.predecessorTags]）。不发额外请求
  /// （只读内存里的候选与已解析会话）。测试替身可覆写。
  Future<InterconnectHostScope> liveHostScope() async {
    await _ensureResolved();
    final InterconnectScopeIdentity? current = _scopeIdentity;
    final Set<InterconnectScopeIdentity> hosts = <InterconnectScopeIdentity>{};
    final Set<String> predecessors = <String>{};
    for (final FushiClientUrl c in _candidates) {
      final InterconnectScopeIdentity? id = _scopeIdentityOf(c);
      if (id == null) continue;
      hosts.add(id);
      if (current?.hostId == null || id != current) continue;
      final String? token = interconnectTokenFor(c, _token);
      if (token != null) {
        predecessors.add(InterconnectScopeIdentity.credential(token).tag);
      }
    }
    return InterconnectHostScope(
      pin: InterconnectHostPin(identity: current, serial: _hostScopeSerial),
      adoption: hosts.length <= 1
          ? LegacyBaselineAdoption.move
          : LegacyBaselineAdoption.discard,
      predecessorTags: predecessors.toList(growable: false),
    );
  }

  /// 同步核对 [pin] 仍是当前会话的作用域（hostId 相同且期间没换过 host），否则抛
  /// [InterconnectHostChangedException]。live 读写在 `_ensureResolved` 之后、发请求
  /// 之前调它，两步之间没有 `await`，核对与发出用的是同一个连接句柄。测试替身可覆写。
  ///
  /// 文件箱（WebDAV 面）调用约定：文件箱请求本身不带 pin，由调用方（`SyncManager`
  /// 经 `progressBaselineStorageFor` 取到的 `hostPin`）在每本书「读完远端进度、判定
  /// 之前」「导入落地之前」「上传之后、写基线之前」各调一次；抛出时这本书不落地、
  /// 不写基线，本轮文件箱进度阶段结束。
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
    final InterconnectScopeIdentity? next = hostId == null
        ? null
        : InterconnectScopeIdentity.host(hostId);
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
  /// `_ops!.buildRequest` 之间不得有 `await`。
  Future<void> _resolvedForLive() async {
    await _ensureResolved();
    final Object? pin = Zone.current[_pinZoneKey];
    if (pin is InterconnectHostPin) checkHostPin(pin);
  }

  /// 钉住 [pin] 读 host 书进度（内容同 [remoteBookProgress]）。
  Future<RemoteBookProgress> getLiveBookProgress(
    String bookKey, {
    InterconnectHostPin? pin,
  }) => _pinned(pin, () => remoteBookProgress(bookKey));

  /// 钉住 [pin] 一次取齐 host 书进度（内容同 [remoteBookProgressSnapshot]）。
  Future<Map<String, RemoteBookProgress>?> getLiveBookProgressSnapshot({
    InterconnectHostPin? pin,
  }) => _pinned(pin, remoteBookProgressSnapshot);

  /// 钉住 [pin] 读 host 上漫画 [bookKey] 的全部章状态（`GET` [kMangaChapterProgressPath]，拍板
  /// design-ic-manga-chapter-progress）。老 host 没有这条路由、或 host 上没有这本漫画 → 404 → null
  /// （调用方静默跳过）。网络 / 鉴权 / 5xx 照常抛。
  Future<Map<String, RemoteMangaChapterState>?> getLiveMangaChapterProgress(
    String bookKey, {
    InterconnectHostPin? pin,
  }) => _pinned(pin, () => _mangaChapterProgressGet(bookKey));

  /// 钉住 [pin] 把本端较新的章 [states] 推给 host（`PUT` [kMangaChapterProgressPath]），host 按章
  /// LWW 合并后回合并后的全部章状态。404 → null（同 [getLiveMangaChapterProgress]）。只在同一本书的
  /// GET 成功之后调，或 host 报了 [kLiveLibraryProgressOnlyMangaChaptersCapability] 之后：老 host
  /// 会把这条路径上的 PUT 当 WebDAV 写文件。
  ///
  /// [createProgressOnly] / [title]：host 书库里没有这部作品时请它建 progress-only 记录（设计稿
  /// 2026-11-28 §7.3），只对合格的在线源书架行发。host 记录数已满时回包带
  /// [kLiveProgressOnlyLimitReachedKey]，见 [MangaChapterProgressPut.progressOnlyLimitReached]。
  Future<MangaChapterProgressPut?> putLiveMangaChapterProgress(
    String bookKey,
    Map<String, RemoteMangaChapterState> states, {
    InterconnectHostPin? pin,
    bool createProgressOnly = false,
    String title = '',
  }) => _pinned(pin, () async {
    final Object? json = await _mangaChapterProgressRequest(
      'PUT',
      bookKey,
      body: <String, Object?>{
        ...encodeMangaChapterStates(states),
        if (createProgressOnly) kLiveCreateProgressOnlyKey: true,
        if (createProgressOnly && title.isNotEmpty)
          kMangaChapterProgressTitleKey: title,
      },
    );
    if (json == null) return null;
    return (
      states: decodeMangaChapterStates(json),
      progressOnlyLimitReached:
          json is Map && json[kLiveProgressOnlyLimitReachedKey] == true,
    );
  });

  Future<Map<String, RemoteMangaChapterState>?> _mangaChapterProgressGet(
    String bookKey,
  ) async {
    final Object? json = await _mangaChapterProgressRequest('GET', bookKey);
    return json == null ? null : decodeMangaChapterStates(json);
  }

  /// 章状态端点的一次请求：404 / 405 → null，其余错误照抛，成功回解码后的 JSON。
  Future<Object?> _mangaChapterProgressRequest(
    String method,
    String bookKey, {
    Map<String, Object?>? body,
  }) async {
    await _resolvedForLive();
    final HttpClientRequest req = await _ops!.buildRequest(
      method,
      '$_apiBase$kMangaChapterProgressPath/${Uri.encodeComponent(bookKey)}',
    );
    if (body != null) {
      req.headers.set('Content-Type', 'application/json; charset=utf-8');
      req.add(utf8.encode(jsonEncode(body)));
    }
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404 || res.statusCode == 405) {
      await res.drain<void>();
      return null;
    }
    if (res.statusCode >= 400) {
      _ops!.checkStatus(
        res.statusCode,
        '$method $kMangaChapterProgressPath',
        serverReason: await readSyncErrorBody(res),
      );
    }
    return jsonDecode(await _readBodyBounded(res));
  }

  /// 钉住 [pin] 读 host 视频播放位置（内容同 [remoteVideoPosition]）。
  Future<LivePosition> getLiveVideoPosition(
    String id, {
    int episodeIndex = 0,
    InterconnectHostPin? pin,
  }) => _pinned(pin, () => remoteVideoPosition(id, episodeIndex: episodeIndex));

  /// 钉住 [pin] 读 host 有声书播放位置（内容同 [remoteAudiobookPosition]）。
  Future<LivePosition> getLiveAudiobookPosition(
    String identity, {
    InterconnectHostPin? pin,
  }) => _pinned(pin, () => remoteAudiobookPosition(identity));

  // ── Auth ──────────────────────────────────────────────────────────

  @override
  Future<bool> get isAuthenticated async => _ops != null;

  @override
  Future<String?> get currentEmail async => 'hibiki';

  Future<void> _loadConfig(SyncRepository repo) async {
    final bool Function(FushiClientUrl candidate)? filter = _candidateFilter;
    final List<FushiClientUrl> candidates = (await repo.getFushiClientUrls())
        .where((FushiClientUrl u) => u.enabled && (filter == null || filter(u)))
        .toList();
    final String? token = await repo.getFushiClientToken();
    // BUG-1183：这里原本无条件 `_sessionResolved = false`，而 [restoreAuth] 又是每个
    // 消费方（书架 / 视频页 / 首页 dashboard）取 client 的必经之路，且本类是**单例**。
    // 净效果：每切一次页面就把已经探明可达的地址作废一次，下一次网络操作要重跑
    // [resolveReachableFushiCandidate] 的全候选串行探测（https 候选还要各做一次带
    // 指纹钉扎的 TLS 握手），三个页面之间还互相踩。
    //
    // 会话该不该重来，取决于**配置是否真的变了**——地址集合、启用状态、钉扎指纹、
    // 令牌。没变就保留已解析地址；变了才作废。地址失联的换路由径由 [clearCache]
    // 负责（SyncManager 重试前调用），与本处正交、不受影响。
    final String signature = _sessionSignature(candidates, token);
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
    _token = token;
    _learnRepo = repo;
  }

  /// 选路成功后用来学习 host 地址集的仓库（最近一次 [_loadConfig] 的那个）。
  SyncRepository? _learnRepo;

  /// 会话身份指纹：只包含影响「该连哪个地址、用什么凭据」的字段。`deviceName`
  /// 是纯展示名，改它不该触发全候选重探测，故不进签名。
  ///
  /// BUG-1550：每候选自带的 token 也进签名——重新配对某一台只改那一行的凭据，
  /// 全局键可能一字未动，不入签名就检测不到「对端身份变了」，已解析会话会带着
  /// 旧凭据继续用。
  static String _sessionSignature(
    List<FushiClientUrl> candidates,
    String? token,
  ) {
    // 换行做分隔符：URL 与指纹里都不可能出现裸换行，不会拼出歧义签名。
    final StringBuffer buffer = StringBuffer(token ?? '');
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

  /// Builds a provisional [WebDavOps] on the first well-formed candidate so
  /// [isAuthenticated] reflects "configured". The actually-reachable address
  /// is chosen later by [_ensureResolved] on the first network operation.
  void _buildProvisionalOps() {
    _ops?.close();
    _ops = null;
    _activeToken = null;
    for (final FushiClientUrl candidate in _candidates) {
      // BUG-1550：凭据按候选取（自带优先、回落全局），两者都空就跳过这一条。
      final String? token = interconnectTokenFor(candidate, _token);
      if (token == null) continue;
      try {
        _ops = _sessionOps(
          baseUrl: WebDavOps.normalizeUrl(candidate.url),
          token: token,
          fingerprint: candidate.fingerprintSha256,
        );
        _activeFingerprint = candidate.fingerprintSha256;
        // 与 [_ensureResolved] 的判据保持同一真相：暂定句柄用的是哪份凭据必须记下，
        // 否则解析阶段会把「凭据没变」误判成「换了一台」而白白 clearCache()。
        _activeToken = token;
        return;
      } on SyncBackendError {
        continue; // malformed URL — keep looking for a usable handle
      }
    }
  }

  /// 会话连接句柄的**唯一**构造点（暂定句柄与解析后的句柄共用）。
  ///
  /// XVEF3huDTF：暂定句柄（[_buildProvisionalOps]，restoreAuth 时建在候选[0]上）
  /// 以前不带 [WebDavOps] 的 `onConnectivityError`；而 [_ensureResolved] 选中的地址
  /// 若恰好就是候选[0]，会原样沿用这个暂定句柄、不再重建。净效果：会话一旦落在
  /// 第一条地址上，它掉线后没有任何东西把会话置脏——同步的每本书、每个请求都继续
  /// 打向死地址、各自等满超时（host 换了 IP 后日志里那条 `errno = 110` 就是它），
  /// 整轮被拖到八九分钟，直到手动 clearCache 才换路。两处必须是同一份配置。
  WebDavOps _sessionOps({
    required String baseUrl,
    required String token,
    required String? fingerprint,
  }) => WebDavOps(
    baseUrl: baseUrl,
    username: 'hibiki',
    password: token,
    pinnedFingerprint: fingerprint,
    // BUG-1693（故障切换）：已解析地址一掉线（拒连/超时/握手失败/断流），
    // 立即把会话置脏——下一次任何操作重探全部候选。
    onConnectivityError: () => _sessionResolved = false,
    // BUG-2377：互联的凭据是配对 token，不是登录会话。
    unauthorizedKind: SyncAuthFailureKind.pairingRejected,
    // XVEF3huDTF：WebDAV 文件箱的小请求（同步每本书的 PROPFIND / 进度 JSON
    // 读写 / DELETE，以及根目录列举）不经 [_sendBounded]，此前只有 60s 的 connect
    // 上限；连接建立后 host 掉线就一直等到 OS 级 TCP 超时（分钟级）。与互联端点
    // 同一封顶。
    requestTimeout: requestTimeout,
  );

  /// 在途的那一轮选路（[_ensureResolved] 单飞）。配置身份变了（[_loadConfig]）、
  /// 登出、关闭一次性会话时丢掉它，之后的调用方按新配置另起一轮。
  Future<void>? _resolveFlight;

  /// 会话没选路时，并发调用方共享同一轮选路（单飞）。
  ///
  /// 起播并行取流与开播位置（路线图 #3722 m3 gap-remote-4）后，两条请求会同时撞上
  /// 「还没选路」：各跑一轮 [_resolveSession] 不只是探测做两遍——两轮选中的候选
  /// 若不同（组内排序随谁先答而变），后完成的那轮会 `_ops?.close()` 掉前一轮刚交给
  /// 调用方的连接句柄，在途请求被拒连、`onConnectivityError` 再把会话置脏。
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

  /// Probes the candidate addresses (in order) and settles the session on the
  /// first reachable one. Switching addresses rebuilds [_ops] and clears the
  /// folder cache, whose paths embed the previous base URL. 只经 [_ensureResolved]
  /// 调用（单飞）。
  Future<void> _resolveSession() async {
    if (_sessionResolved) return;
    if (!_hasAnyCredential) {
      throw SyncAuthError(
        'Fushi server credentials not configured',
        kind: SyncAuthFailureKind.pairingNotConfigured,
      );
    }
    // 同一台 host 的多条地址先组内并发选路，把可达者排到组首；老条目（无 hostId）
    // 原样不探测（docs/specs/2026-09-28-interconnect-remote-reach.md §2）。
    final int epoch = _resolveBackoffEpoch;
    final List<FushiClientUrl> ranked = await rankInterconnectCandidates(
      _candidates,
    );
    final FushiClientUrl chosen;
    try {
      chosen = await resolveReachableFushiCandidate(
        ranked,
        _token ?? '',
        _probe,
      );
    } on SyncPeerUnreachableError {
      if (epoch == _resolveBackoffEpoch) _noteResolveFailure();
      rethrow;
    }
    resetResolveBackoff();
    // BUG-1550：连接用的是**选中那台**的凭据（自带优先），不再是唯一全局 token。
    // resolveReachableFushiCandidate 已保证选中的候选必有可用凭据。
    final String token = interconnectTokenFor(chosen, _token)!;
    final String normalized = WebDavOps.normalizeUrl(chosen.url);
    if (_ops == null ||
        _ops!.baseUrl != normalized ||
        _activeToken != token ||
        _activeFingerprint != chosen.fingerprintSha256) {
      _ops?.close();
      _ops = _sessionOps(
        baseUrl: normalized,
        token: token,
        fingerprint: chosen.fingerprintSha256,
      );
      _activeFingerprint = chosen.fingerprintSha256;
      _activeToken = token;
      clearCache();
    }
    _registerPinnedNativeOrigin(normalized, chosen.fingerprintSha256);
    // 与词典目录 / 查词过滤同一口径（[remoteDictionaryHostIdOf]：空串 hostId 当没有，
    // 退到去掉结尾 `/` 的地址），同步编排的词典阶段拿到的身份才能与目录行对上。
    _activeHostIdentity = remoteDictionaryHostIdOf(chosen);
    _activeCandidate = chosen;
    // 基线作用域（BUG-4434）：选中候选的作用域变了（含首次）才算换 host。同一台
    // host 的地址之间切换（同 hostId，或同一份配对凭据的老条目）不算。
    final InterconnectScopeIdentity? scopeId = _scopeIdentityOf(chosen);
    if (_hostScopeSerial == 0 || scopeId != _scopeIdentity) {
      _scopeIdentity = scopeId;
      _hostScopeSerial++;
    }
    _sessionResolved = true;
    final SyncRepository? repo = _learnRepo;
    if (repo != null) {
      InterconnectAddressLearner(repo).refreshInBackground(chosen);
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

  /// BUG-1550：是否至少有一个已启用候选拿得出凭据（自带 token 或全局回落）。
  /// 取代旧的「全局 token 非空」判据——per-peer token 时代全局键可能为空，而各
  /// 地址行上仍有各自有效的凭据。
  bool get _hasAnyCredential => _candidates.any(
    (FushiClientUrl u) => interconnectTokenFor(u, _token) != null,
  );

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
    _ops?.close();
    _ops = null;
    _candidates = const <FushiClientUrl>[];
    _token = null;
    _sessionResolved = false;
    _resolveFlight = null;
    _activeCandidate = null;
    resetResolveBackoff();
    // 登出后配置身份归零，下次 restoreAuth 必然重探测（BUG-1183）。
    _configSignature = null;
    await repo.updateFushiClientUrls(
      (List<FushiClientUrl> _) => const <FushiClientUrl>[],
    );
    // Also wipe the legacy single-url key, else getFushiClientUrls would
    // migrate it back on the next read.
    // ignore: deprecated_member_use_from_same_package
    await repo.setFushiClientUrl(null);
    await repo.setFushiClientToken(null);
  }

  @override
  Future<bool> restoreAuth(SyncRepository repo) async {
    await _loadConfig(repo);
    if (_candidates.isEmpty || !_hasAnyCredential) {
      _ops?.close();
      _ops = null;
      _sessionResolved = false;
      _resolveFlight = null;
      return false;
    }
    // BUG-1559：已经探明可达的会话不得被重建成「候选[0]」。
    //
    // [_loadConfig] 已经拿配置签名判完「会话该不该重来」（BUG-1183）：配置真变了
    // 就会把 [_sessionResolved] 置 false。可旧实现不管那个判决，无条件跑
    // [_buildProvisionalOps]，把 [_ops] / [_activeFingerprint] / [_activeToken] 打回第一个
    // 格式合法的候选——而 [_sessionResolved] 仍是 true，[_ensureResolved] 直接 return。
    // 净效果：切一次页面，会话就从「探明可达的那台」静默地滑回候选[0]（常常
    // 是一条当前不可达的旧地址），且因为已标「已解析」而**永不重探**，往后每一次
    // 请求都打到错地址。故会话已解析且句柄还在时，原封不动地保留它。
    if (_sessionResolved && _ops != null) return true;
    _buildProvisionalOps();
    return _ops != null;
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
    _ops?.close();
    _ops = null;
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
    if (rootFolderIdCache != null) return rootFolderIdCache!;

    final path = '${_ops!.baseUrl}/$kSyncRootFolderName/';
    await _ops!.ensureCollection(path);
    rootFolderIdCache = path;
    return path;
  }

  // listBooks / ensureBookFolder / listSyncFiles 三件套由 WebDavPathBackendMixin
  // 提供（与 WebDAV 后端逐字共享）。这三处原本就不经 _ensureResolved（沿用原实现，
  // 直接用 _ops!），mixin 里也不加——时序逐点保留。
  @override
  WebDavOps get davOps => _ops!;

  @override
  String get davLogTag => '[fushi-client]';

  /// BUG-3743：书阶段一次拿到整个同步根，不再逐本 PROPFIND（44 本书 = 44 次往返）。
  ///
  /// 只在 host 于 `/api/capabilities` **显式**声明树列举（`webdav.treeListingLevels`
  /// ≥ 2）时才发 `Depth: infinity`：老 host 把 infinity 当 Depth 0、只回根自身，那份
  /// 回包与「空文件箱」长得一模一样，凭回包形状没法区分；误读会让每本书都按「远端
  /// 无进度」判方向。能力每轮现问、不跨轮缓存——同一地址上的 host 可能被换成老版本。
  ///
  /// 拿不到 / 不支持 / 回包形状不对一律返回 null，调用方逐本列举，语义与改动前一致。
  @override
  Future<RemoteListingSnapshot?> snapshotListing(String rootFolderId) async {
    try {
      await _ensureResolved();
      final int levels = interconnectDavTreeListingLevels(
        await _readHostCapabilities(),
      );
      if (levels < 2) return null;
      final List<DavEntry> entries = await _ops!.propfindDepth(
        rootFolderId,
        'infinity',
      );
      return remoteListingFromDavTree(entries, rootFolderId);
    } catch (e) {
      debugPrint('$davLogTag snapshotListing failed, falling back: $e');
      return null;
    }
  }

  /// 对端 host 的 `GET /api/capabilities` 原样解码结果；老 host（无该端点，404 / 405）
  /// 返回 null。网络 / 鉴权失败照常抛给调用方记错误。
  ///
  /// 本方法**每调一次就发一次请求**，不在 backend 上缓存：同一地址上的 host 可能被
  /// 换成老版本 / 服务端，能力要每轮现问。同一轮里的复用由调用方按轮持有（同步编排器
  /// 把一轮的读取挂在该轮的 `SyncRunReport` 上，各维度共用一次读取，见
  /// `peer_gaps.part.dart`）。解析用纯函数：`liveLibraryCapabilityState`（能力位三态，
  /// PDF 书 / 对端缺能力判定，拍板 other-sync-peer-version-errors）、
  /// `interconnectHostReportsLocalAudioContentId`（本地音频内容身份，拍板 pr3481）。
  Future<Object?> readHostCapabilities() async {
    await _ensureResolved();
    return _readHostCapabilities();
  }

  /// `GET /api/capabilities` 的解码结果；老 host（404 / 405）返回 null。网络 / 鉴权
  /// 等其它失败照常抛。
  Future<Object?> _readHostCapabilities() async {
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/capabilities',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404 || res.statusCode == 405) {
      await res.drain<void>();
      return null;
    }
    _ops!.checkStatus(res.statusCode, 'GET /api/capabilities');
    return jsonDecode(await _readBodyBounded(res));
  }

  // ── Metadata sync ─────────────────────────────────────────────────

  // get{Progress,Stats,AudioBook}File 三件套由 SyncBackendFileTrioMixin 提供；
  // 这里只给出互联 client 的下载原语（size-capped GET + jsonDecode，见
  // WebDavOps.downloadJson）。读取不经 _ensureResolved（沿用原实现，直接用 _ops!）。
  @override
  Future<Object?> readJsonById(String fileId) => _ops!.downloadJson(fileId);

  @override
  Future<void> updateProgressFile({
    required String folderId,
    required String? fileId,
    required TtuProgress progress,
  }) async {
    if (fileId != null) await _ops!.deleteFile(fileId);
    final fileName = progressFileName(
      progress.lastBookmarkModified,
      progress.progress,
    );
    await _ops!.uploadJson(folderId, fileName, progress.toJson());
  }

  @override
  Future<void> updateStatsFile({
    required String folderId,
    required String? fileId,
    required List<TtuStatistics> stats,
  }) async {
    if (fileId != null) await _ops!.deleteFile(fileId);
    final fileName = statisticsFileName(stats);
    await _ops!.uploadJson(
      folderId,
      fileName,
      stats.map((s) => s.toJson()).toList(),
    );
  }

  @override
  Future<void> updateAudioBookFile({
    required String folderId,
    required String? fileId,
    required TtuAudioBook audioBook,
  }) async {
    if (fileId != null) await _ops!.deleteFile(fileId);
    final fileName = audioBookFileName(
      audioBook.lastAudioBookModified,
      audioBook.playbackPositionSec,
    );
    await _ops!.uploadJson(folderId, fileName, audioBook.toJson());
  }

  // ── Content file sync ─────────────────────────────────────────────

  @override
  Future<void> uploadContentFile({
    required String folderId,
    required String fileName,
    required File file,
    SyncTransferProgress? onProgress,
  }) async {
    final path = '$folderId${Uri.encodeComponent(fileName)}';
    final length = await file.length();
    final request = await _ops!.buildRequest('PUT', path);
    request.headers.set('Content-Type', WebDavOps.guessContentType(fileName));
    request.headers.set('Content-Length', '$length');
    int bytesUploaded = 0;
    await request.addStream(
      file.openRead().map((chunk) {
        bytesUploaded += chunk.length;
        onProgress?.call(
          length > 0 ? bytesUploaded / length : 0,
          bytesUploaded,
        );
        return chunk;
      }),
    );
    final response = await request.close();
    await response.drain<void>();
    _ops!.checkStatus(response.statusCode, 'PUT $path');
  }

  /// 测试缝：让明文 http 会话也走后台 isolate 下载（生产里明文会话留在当前 isolate，
  /// 因为它的 HttpClient 要经应用代理出口，而代理裁决是 UI isolate 的进程级状态）。
  @visibleForTesting
  static bool debugIsolateUnpinnedDownloads = false;

  @override
  Future<void> downloadContentFile({
    required String fileId,
    required File destination,
    SyncTransferProgress? onProgress,
  }) async {
    // Range 续传（视频 TODO-819 同款范式推广到库包下载：epub/词典/有声书/本地
    // 音频）。host 包端点带 ETag + If-Range（导出缓存保证字节稳定，滑动 TTL）；
    // 验证器经 `.part.etag` 侧车持久化，续传时以 If-Range 携带——host 字节换代
    // 则收 200 全量重写，绝不拼错字节。旧 host 无 Range 支持时同样收 200 → 丢弃
    // 旧 part 从 0，零兼容破坏。拼完按响应声明的总长 + Repr-Digest 整体校验。
    //
    // Sn4fYseBt4：收包循环放后台 isolate——在 UI isolate 上收，阅读器 / 歌词模式
    // 一占满帧预算，socket 读就被推迟，吞吐掉七成以上（见
    // interconnect_package_download.dart 文件头）。
    void progress(int received, int? total) {
      if (total != null && total > 0) {
        onProgress?.call(received / total, received);
      }
    }

    final WebDavOps ops = _ops!;
    final String? fp = _activeFingerprint;
    final String? token = _activeToken;
    final bool pinned = fp != null && fp.isNotEmpty;
    try {
      if (token != null && (pinned || debugIsolateUnpinnedDownloads)) {
        await runPinnedPackageDownloadInIsolate(
          PinnedPackageDownloadSpec(
            url: fileId,
            destinationPath: destination.path,
            baseUrl: ops.baseUrl,
            token: token,
            pinnedFingerprint: pinned ? fp : null,
            connectionTimeout: requestTimeout,
            // 打包型包端点首字节（=打包耗时 + 整包摘要）给足余量；流内空闲超
            // downloadStallTimeout 即中断，保 part 从断点接着拉。
            firstByteTimeout: packageFirstByteTimeout,
            stallTimeout: downloadStallTimeout,
          ),
          onProgress: progress,
        );
        return;
      }
      await downloadWithResumeSidecar(
        url: fileId,
        destination: destination,
        firstByteTimeout: packageFirstByteTimeout,
        stallTimeout: downloadStallTimeout,
        verifyResponseIntegrity: true,
        open: (Uri uri, Map<String, String> headers) =>
            openInterconnectPackageGet(ops, uri, headers, context: fileId),
        onProgress: progress,
      );
    } catch (e) {
      // 后台 isolate 里的句柄没有会话回调：连接类失败在这里补报，让会话置脏换路
      // （BUG-1693）。主 isolate 路径的 ops 自己已报过一次，重复置脏无害。
      ops.reportConnectivityFailure(e);
      rethrow;
    }
  }

  @override
  Future<SyncFileRef?> findContentFile(String folderId, String fileName) async {
    final path = '$folderId${Uri.encodeComponent(fileName)}';
    final exists = await _ops!.headFile(path);
    if (!exists) return null;
    return SyncFileRef(id: path, name: fileName);
  }

  // ── Cache ─────────────────────────────────────────────────────────

  // restoreCache / cachedRootFolderId / cachedFolderIds / cacheBookFolderIds
  // / evictFolderId 收敛进 [SyncFolderCache] mixin；本后端覆写 [normalizeFolderId]
  // 保持尾斜杠规范化（BUG-845，见类顶部）。

  /// 本后端的 folderId 是**绝对 URL**，嵌着落盘那一刻的基址；持久化缓存却只按
  /// 后端类型分区。同一台 host 可经多条地址到达（LAN / IPv6 / 组网 / P2P 本地
  /// 转发口——后者每次运行端口都不同），所以恢复时只收与当前基址同源的条目，其余
  /// 按缓存未命中处理、下一轮按名重新查。否则上次的转发口若已被别的进程占用，
  /// WebDAV 会把 Basic token 发给它（docs/specs/2026-09-28-interconnect-remote-reach.md）。
  @override
  void restoreCache({
    String? rootFolderId,
    Map<String, String>? titleToFolderId,
  }) {
    final String? base = _ops?.baseUrl;
    if (base == null) {
      // 还没有连接句柄：此刻无从判同源。原样恢复是安全的——[_ensureResolved]
      // 首次建句柄时会 clearCache()，这批条目在被用来发请求之前就被清掉。
      super.restoreCache(
        rootFolderId: rootFolderId,
        titleToFolderId: titleToFolderId,
      );
      return;
    }
    final String prefix = base.endsWith('/') ? base : '$base/';
    bool sameOrigin(String id) => id.startsWith(prefix);
    super.restoreCache(
      rootFolderId: (rootFolderId != null && sameOrigin(rootFolderId))
          ? rootFolderId
          : null,
      titleToFolderId: titleToFolderId == null
          ? null
          : <String, String>{
              for (final MapEntry<String, String> e in titleToFolderId.entries)
                if (sameOrigin(e.value)) e.key: e.value,
            },
    );
  }

  @override
  void clearCache() {
    super.clearCache();
    // Re-probe the candidate addresses on the next op. SyncManager calls
    // clearCache() before retrying a retryable failure; if the resolved
    // address just went down, the retry must be free to fail over to the next
    // one (HBK-AUDIT-157). The folder cache is cleared by super.clearCache(), so
    // switching addresses is safe — no stale base-URL-coupled paths survive.
    _sessionResolved = false;
  }

  // ── SyncAssetStore ────────────────────────────────────────────────

  @override
  Future<String> ensureNamespace(String name) async {
    await _ensureResolved();
    final root = '${_ops!.baseUrl}/$kSyncRootFolderName/';
    final path = '$root${Uri.encodeComponent(name)}/';
    await _ops!.ensureCollection(path);
    return path;
  }

  @override
  Future<String> ensureFolder(String parentId, String name) async {
    await _ensureResolved();
    final path = '$parentId${Uri.encodeComponent(name)}/';
    await _ops!.ensureCollection(path);
    return path;
  }

  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) async {
    await _ensureResolved();
    final entries = await _ops!.propfindChildren(namespaceId);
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

  // interconnect must settle on a reachable host before any per-asset op, so the
  // base [putAsset]/[getAsset] defaults await this readiness hook. The path-style
  // findAsset override and the folder-op methods below still call
  // [_ensureResolved] directly (same idempotent gate, unchanged from before).
  @override
  Future<void> ensureAssetReady() => _ensureResolved();

  @override
  Future<AssetEntry?> findAsset(String namespaceId, String name) async {
    await _ensureResolved();
    final path = '$namespaceId${Uri.encodeComponent(name)}';
    if (!await _ops!.headFile(path)) return null;
    return AssetEntry(id: path, name: name);
  }

  @override
  Future<Object?> getJsonAsset(String assetId) async {
    await _ensureResolved();
    return _ops!.downloadJson(assetId);
  }

  @override
  Future<void> putJsonAsset(
    String namespaceId,
    String name,
    Object? json,
  ) async {
    await _ensureResolved();
    await _ops!.uploadJson(namespaceId, name, json);
  }

  @override
  Future<Uint8List?> getBytesAsset(String assetId) async {
    await _ensureResolved();
    return _ops!.downloadBytes(assetId, maxBytes: kSyncBytesAssetMaxBytes);
  }

  @override
  Future<void> putBytesAsset(
    String namespaceId,
    String name,
    Uint8List bytes,
  ) async {
    await _ensureResolved();
    await _ops!.uploadBytes(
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
    await _ops!.deleteFile(id);
  }

  static String _stripTrailingSlash(String value) =>
      value.endsWith('/') ? value.substring(0, value.length - 1) : value;

  // ── Live library (interconnect-only) ──────────────────────────────
  // host 升级为「库感知」后，client 直读对端实时词典，彻底不经 __dictionaries__。
  // 无旧设备，互联恒走 live（无能力探测）；分流由 orchestrator 按后端类型判定。

  /// host 根 origin（folder 路径是 `${_apiBase}/$kSyncRootFolderName/`，
  /// 故 /api 端点在 `${_apiBase}/api/...`）。
  String get _apiBase => _ops!.baseUrl;

  /// 复习同步快速通道（设计 §6.3）：长轮询 host 的 `GET /api/srs/changes?after=<令牌>`，host 那边有新的复习数据
  /// 落地（别的设备写了 head / host 自己发布了）就立刻返回新令牌，否则最多挂 25 s 回原令牌。老 host 没有这个
  /// 端点（404）返回 null，调用方退回只靠定时同步。回答里的 `own`（BUG-4382）：这段推进全是本机自己写 head 引起的；
  /// 老 host 不给就按 false（照常同步）。
  Future<SrsChangePoll?> waitSrsChanges(int? after) async {
    await _ensureResolved();
    final Uri uri = Uri.parse('$_apiBase/api/srs/changes').replace(
      queryParameters: after == null
          ? null
          : <String, String>{'after': '$after'},
    );
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      uri.toString(),
    );
    // host 最多挂 25 s；多给一点余量，别把正常的挂起当超时。
    final HttpClientResponse res = await _sendBounded(
      req,
      timeout: const Duration(seconds: 40),
    );
    if (res.statusCode == 404) {
      await res.drain<void>();
      return null;
    }
    if (res.statusCode >= 400) {
      _ops!.checkStatus(
        res.statusCode,
        'GET /api/srs/changes',
        serverReason: await readSyncErrorBody(res),
      );
    }
    final Object? decoded = jsonDecode(await _readBodyBounded(res));
    if (decoded is! Map) return null;
    final int? token = (decoded['token'] as num?)?.toInt();
    if (token == null) return null;
    return SrsChangePoll(token, ownOnly: decoded['own'] == true);
  }

  /// host 自己是否已加入复习同步 v2（BUG-4320，[kSrsSyncStatusPath]）。host 没确认首次 v2 同步前既不发布自己的
  /// 复习数据、也不并入本机写过去的段：本机这一轮「成功」却收不到任何东西，调度器据此提示而不是说「全部已同步」。
  /// null = host 不报告（无头服务端 / 老 host 没有首次确认这一步，端点 404）。网络 / 鉴权失败照常抛。
  Future<bool?> hostSrsSyncJoined() async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase$kSrsSyncStatusPath',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return null;
    }
    if (res.statusCode >= 400) {
      _ops!.checkStatus(
        res.statusCode,
        'GET $kSrsSyncStatusPath',
        serverReason: await readSyncErrorBody(res),
      );
    }
    final Object? decoded = jsonDecode(await _readBodyBounded(res));
    return decoded is Map ? decoded['joined'] as bool? : null;
  }

  /// Pulls the host-owned service configuration over the pinned HTTPS session.
  /// HTTP/shared-token sessions are rejected by the server rather than silently
  /// downgrading API keys to plaintext transport.
  ///
  /// 拉不到快照的两种原因分开返回（[RemoteServiceConfigPull]）：明文会话是**本地已知**
  /// 的「这条链路上 host 按设计不给」，调用方不该再去问能力表；端点 404 才可能是对端
  /// 版本过旧（或 host 关了该能力），要不要报由调用方按能力位判。
  Future<RemoteServiceConfigPull> getRemoteServiceConfig() async {
    await _ensureResolved();
    // 明文会话上这个端点**必然**是 403（host 侧 `HTTPS required for service
    // config`），因为 API key 不允许降级到明文传输——这是有意的拒绝，不是故障。
    // 而 TLS 默认是关的（`SyncRepository.getServerTlsEnabled()` 默认 false，存量
    // host 一律保持明文），照样发请求只会让每一轮同步都收到一条
    // `SyncAuthError: Authentication failed`，把「同步完成」永久挂上「N 项失败」，
    // 并且把用户引去反复重配 token——而 token 根本没问题（BUG-1311）。
    //
    // 答案本地就已知，别问——连能力表也不必问：host 在 /api/capabilities 上广播的
    // `serviceConfig: _securityContext != null && ...` 在明文链路上同样是 false。
    if (Uri.tryParse(_apiBase)?.scheme != 'https') {
      return const RemoteServiceConfigPlaintextSession();
    }
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/interconnect/service-config',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return const RemoteServiceConfigEndpointMissing();
    }
    if (res.statusCode >= 400) {
      // BUG-1323：host 对这个端点的拒绝是**有理由的**（明文 → `HTTPS required for
      // service config`；未配对 → `Paired-device token required`）。把响应体读出来
      // 当拒绝原因传下去，否则用户只会看到一句与事实不符的「登录已过期」。
      // 只在错误路径读——成功路径下面那行还要拿完整 body 解 JSON。
      _ops!.checkStatus(
        res.statusCode,
        'GET /api/interconnect/service-config',
        serverReason: await readSyncErrorBody(res),
      );
    }
    final String body = await _readBodyBounded(res);
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('Invalid service config response');
    }
    return RemoteServiceConfigReceived(
      InterconnectServiceConfigSnapshot.fromJson(
        decoded.cast<String, Object?>(),
      ),
    );
  }

  /// 互联「来源共享」目录（`interconnect_source_share.dart`）。明文会话、旧 host（404）、
  /// host 关着、本机不是 host 的「我的设备」（403 带短码）一律 null：这些都是「对端此刻不给」，
  /// 不是故障，不进同步失败计数（同 [getRemoteServiceConfig] 的 BUG-1311 理由）。
  @override
  Future<InterconnectSourceShareCatalog?> getRemoteSourceShareCatalog() async {
    await _ensureResolved();
    if (Uri.tryParse(_apiBase)?.scheme != 'https') return null;
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase$kInterconnectSourceSharePath',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return null;
    }
    if (res.statusCode == 403) {
      final SyncErrorBody? body = await readSyncErrorBody(res);
      // 「不是我的设备」是端点表的判门拒绝；「关着」是 handler 的业务拒绝（`{"error":"disabled"}`）。
      if (body?.denial == InterconnectDenial.notOwnerDevice ||
          (body?.reason ?? '').contains('disabled')) {
        return null;
      }
      _ops!.checkStatus(
        res.statusCode,
        'GET $kInterconnectSourceSharePath',
        serverReason: body,
      );
    }
    if (res.statusCode >= 400) {
      _ops!.checkStatus(
        res.statusCode,
        'GET $kInterconnectSourceSharePath',
        serverReason: await readSyncErrorBody(res),
      );
    }
    final Object? decoded = jsonDecode(await _readBodyBounded(res));
    if (decoded is! Map) {
      throw const FormatException('Invalid source share response');
    }
    return InterconnectSourceShareCatalog.fromJson(
      decoded.cast<String, Object?>(),
    );
  }

  /// 来源共享里的一个插件包（zip 字节，上限 [kInterconnectSourceSharePackageMaxBytes]）。
  @override
  Future<Uint8List> getRemoteSourceSharePackage(String kind, String id) async {
    await _ensureResolved();
    final Uri uri = Uri.parse(
      '$_apiBase$kInterconnectSourceSharePackagePath',
    ).replace(queryParameters: <String, String>{'kind': kind, 'id': id});
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      uri.toString(),
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode >= 400) {
      _ops!.checkStatus(
        res.statusCode,
        'GET $kInterconnectSourceSharePackagePath',
        serverReason: await readSyncErrorBody(res),
      );
    }
    final BytesBuilder bytes = BytesBuilder(copy: false);
    await for (final List<int> chunk in res.timeout(requestTimeout)) {
      bytes.add(chunk);
      if (bytes.length > kInterconnectSourceSharePackageMaxBytes) {
        throw const FormatException('Source share package too large');
      }
    }
    return bytes.takeBytes();
  }

  /// BUG-3147：一次性动作（配置上传/下载）的会话入口——先按 [repo] 里**此刻**的配对
  /// 配置重载会话，再发请求。
  ///
  /// 其余消费点（书架 / 视频页 / 首页 / 同步编排）都先 [restoreAuth] 再用本单例，只有
  /// 配置传输两条路漏了：它们拿的是进程里上一次 [_loadConfig] 留下的候选与凭据。重新
  /// 配对只改库、不碰这个单例，所以旧 token 一直被拿去打 host → 401 →「配对凭据被
  /// 拒」；直到某次词典同步之类走编排的操作顺手 [restoreAuth] 了，才「莫名其妙好了」
  /// ——这就是 issue #1997 里「词典同步是配置同步的前置条件」的假象。
  ///
  /// [restoreAuth] 自带配置签名判据（BUG-1183）：配置没变就保留已探明的会话，不会白
  /// 白重探。一台对端都没配置时如实抛「未配对」，不再落到 401 的错误归因上。
  Future<void> _reloadSessionFrom(SyncRepository repo) async {
    if (!await restoreAuth(repo)) {
      throw SyncAuthError(
        'Fushi server credentials not configured',
        kind: SyncAuthFailureKind.pairingNotConfigured,
      );
    }
  }

  /// 拉取 host 当前激活 Profile 的分享 JSON（互联「下载配置」动作）。
  ///
  /// 与 [getRemoteServiceConfig] 同一条安全边界：整份配置只在 pinned HTTPS 会话上传
  /// 输，明文会话上 host 必然 403，所以本地就短路返回 null（同 BUG-1311 的判断：答案
  /// 本地已知，别拿一条注定被拒的请求把每轮同步挂上「N 项失败」）。
  ///
  /// 返回 null 的三种情形归一为「对端不提供此能力」：明文会话 / 老 host 404 /
  /// host 未接线该能力 404。host **开关关着**是 403（不是 404）——那不是「不支持」，
  /// 而是对端明确拒绝，必须如实报给用户，故抛 [InterconnectProfileRejected]。
  ///
  /// BUG-3147：[repo] 必填，进来先 [_reloadSessionFrom]——本类是单例，这个按钮又不经
  /// 任何同步编排，不重载就会拿进程里那份旧会话（重新配对之前的 token / 地址）去打
  /// host，host 回 401，用户看到「配对凭据被拒」，再怎么重新配对都没用。
  Future<String?> getRemoteProfileJson({required SyncRepository repo}) async {
    await _reloadSessionFrom(repo);
    await _ensureResolved();
    if (Uri.tryParse(_apiBase)?.scheme != 'https') return null;
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase$kInterconnectProfilePath',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return null;
    }
    await _checkProfileResponse(res, 'GET $kInterconnectProfilePath');
    return _readBodyBounded(res);
  }

  /// 把本机的 Profile 分享 JSON 推给 host（互联「上传配置」动作）。
  ///
  /// 返回 host 上新建的 Profile 名；host 不提供该能力（老 host / 未接线）返回 null，
  /// 由调用方翻成「对端不支持」。host 开关关着 / 明文会话 / 未配对一律抛
  /// [InterconnectProfileRejected]，携带 host 给的拒绝码。
  ///
  /// [repo] 的用途同 [getRemoteProfileJson]（BUG-3147）。
  Future<String?> putRemoteProfileJson(
    String json, {
    required SyncRepository repo,
  }) async {
    await _reloadSessionFrom(repo);
    await _ensureResolved();
    if (Uri.tryParse(_apiBase)?.scheme != 'https') return null;
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase$kInterconnectProfilePath',
    );
    req.headers.contentType = ContentType(
      'application',
      'json',
      charset: 'utf-8',
    );
    req.add(utf8.encode(json));
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return null;
    }
    await _checkProfileResponse(res, 'PUT $kInterconnectProfilePath');
    final Object? decoded = jsonDecode(await _readBodyBounded(res));
    if (decoded is! Map) {
      throw const FormatException('Invalid profile upload response');
    }
    final Object? name = decoded['name'];
    return name is String ? name : '';
  }

  /// 配置搬运的错误响应：带 `{"error": code}` 的是 host 的明确拒绝 →
  /// [InterconnectProfileRejected]（UI 按码给本地化原因，反馈 G-ebgSnoK8）；其余
  /// （401 配对失效、老 host 的自由文本等）交给统一的 [WebDavOps.checkStatus]。
  Future<void> _checkProfileResponse(
    HttpClientResponse res,
    String label,
  ) async {
    if (res.statusCode < 400) return;
    final SyncErrorBody? body = await readSyncErrorBody(res);
    final InterconnectProfileDenial? denial =
        parseInterconnectProfileDenialBody(body?.reason ?? '');
    if (denial != null) {
      throw InterconnectProfileRejected(denial, statusCode: res.statusCode);
    }
    _ops!.checkStatus(res.statusCode, label, serverReason: body);
  }

  /// 互联「主机版本」：取 host 的 app 版本、可用更新与更新进度（反馈 Pp8XPyve0N）。
  ///
  /// `status` 为 null = host 不提供远程更新（老 host / 无头服务端 404）。host 明确拒绝
  /// （未开开关 / 共享 token / 平台不支持）抛 [HostUpdateRejected]，其余错误照
  /// [WebDavOps.checkStatus] 抛。响应里的 `nonce` 是下一次 [triggerRemoteHostUpdate]
  /// 要带的一次性票据。[refresh] = 让 host 先（节流地）去更新源查一次。
  ///
  /// 与配置搬运不同，这里不要求 https：只读版本号不敏感，触发另有一次性 nonce +
  /// host 开关几道门（明文会话上的 token 本就在同一信任级别；不按来源网络区分）。
  ///
  /// 应答带上答话那台 host 的身份（[connectedHostIdentity] 口径）。本类是单例、会话
  /// 落在「此刻可达的那台」上：已配对多台 host 时，前后两次调用可能问到不同的 host。
  /// [onlyHost] 非 null = 只认这台——会话此刻连的是另一台时抛 [HostUpdateOtherHost]，
  /// 不发请求（BUG-4457：跟踪一轮更新期间被更新的 host 在重启，会话换到另一台，
  /// 它的版本号被当成「已更新到 X」）。
  Future<HostUpdateAnswer> getRemoteHostUpdateStatus({
    required SyncRepository repo,
    bool refresh = false,
    String? onlyHost,
  }) async {
    await _reloadSessionFrom(repo);
    await _ensureResolved();
    final String host = _hostUpdateSessionHost(onlyHost);
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase$kHostUpdatePath${refresh ? '?refresh=1' : ''}',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return (host: host, status: null);
    }
    await _checkHostUpdateResponse(res, 'GET $kHostUpdatePath');
    return (
      host: host,
      status: _parseHostUpdateStatus(await _readBodyBounded(res)),
    );
  }

  /// 会话解析完后取所连 host 的身份；[onlyHost] 非 null 且不是这台时抛
  /// [HostUpdateOtherHost]。必须紧跟 [_ensureResolved]、中间不隔 await：之后建的
  /// 请求用的就是这一刻的 [_ops]。
  String _hostUpdateSessionHost(String? onlyHost) {
    final String host = _activeHostIdentity!;
    if (onlyHost != null && onlyHost != host) {
      throw HostUpdateOtherHost(expected: onlyHost, actual: host);
    }
    return host;
  }

  /// 让 host 开始更新自己（反馈 Pp8XPyve0N）。[nonce] 取自刚拿到的
  /// [getRemoteHostUpdateStatus] 响应，单次有效。[onlyHost] 同
  /// [getRemoteHostUpdateStatus]：用户确认的是那台 host 的更新，会话换到了另一台就
  /// 不发请求。
  Future<HostUpdateStatus> triggerRemoteHostUpdate({
    required SyncRepository repo,
    required String nonce,
    String? onlyHost,
  }) async {
    await _reloadSessionFrom(repo);
    await _ensureResolved();
    _hostUpdateSessionHost(onlyHost);
    final HttpClientRequest req = await _ops!.buildRequest(
      'POST',
      '$_apiBase$kHostUpdatePath',
    );
    req.headers.contentType = ContentType(
      'application',
      'json',
      charset: 'utf-8',
    );
    req.add(utf8.encode(jsonEncode(<String, String>{'nonce': nonce})));
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      throw const HostUpdateRejected(
        HostUpdateDenial.unsupported,
        statusCode: 404,
      );
    }
    await _checkHostUpdateResponse(res, 'POST $kHostUpdatePath');
    return _parseHostUpdateStatus(await _readBodyBounded(res));
  }

  /// 错误响应：带 `{"error": code}` 的是 host 的明确拒绝 → [HostUpdateRejected]；
  /// 其余（401 配对失效等）交给统一的 [WebDavOps.checkStatus]。
  Future<void> _checkHostUpdateResponse(
    HttpClientResponse res,
    String label,
  ) async {
    if (res.statusCode < 400) return;
    final SyncErrorBody? body = await readSyncErrorBody(res);
    final HostUpdateDenial? denial = parseHostUpdateDenialBody(
      body?.reason ?? '',
    );
    if (denial != null) {
      throw HostUpdateRejected(denial, statusCode: res.statusCode);
    }
    _ops!.checkStatus(res.statusCode, label, serverReason: body);
  }

  HostUpdateStatus _parseHostUpdateStatus(String body) {
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('Invalid host update response');
    }
    return HostUpdateStatus.fromJson(decoded.cast<String, Object?>());
  }

  /// TODO-1235（TODO-961 回归）：把对端封面拉成字节，复用互联其余流量同一条钉扎
  /// 通路——[_ops.buildRequest] 对 https 用 pinned client（证书指纹相等才接受自签），
  /// 对明文 http 用裸 client（老路径字节不变），并补 Basic auth。[coverUrl] 由 host
  /// 依 client 实际请求地址回填（scheme/host 与已解析地址一致），故指纹钉扎匹配。
  /// 非 2xx / 握手失败 / 网络异常抛出，由 [RemoteCoverImage] 转占位图。
  /// 磁盘封面缓存命名空间 = 当前对端的**配对凭据**哈希：换 IP 不变（同一对端、
  /// 封面没变，不重下，BUG-847）；换对端 / 重新配对（token 必换）→ 新命名空间，
  /// 上一台对端的同名条目封面不再串味。未解析会话时回退全局 token。
  @override
  String get coverCacheNamespace {
    final String identity = _activeToken ?? _token ?? '';
    return 'ic${identity.hashCode.toRadixString(16)}';
  }

  @override
  Future<Uint8List> fetchRemoteCover(String coverUrl) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest('GET', coverUrl);
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      await res.drain<void>();
      throw SyncBackendError('GET cover -> ${res.statusCode}');
    }
    // BUG-1567：封面字节读取同样封顶——header 到了但 body 停摆时不再永久悬挂。
    return consolidateHttpClientResponseBytes(res).timeout(requestTimeout);
  }

  /// 列出对端 host 当前实时词典清单（直打 `/api/library/dictionaries`）。
  /// 互联「列清单」端点的共同骨架：解析会话 → GET → 逐条 fromJson（TODO-2120）。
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
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase$path',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (degradeOn404 && res.statusCode == 404) {
      await res.drain<void>();
      return <T>[];
    }
    if (res.statusCode >= 400) {
      // BUG-1323：错误路径把服务端给的原因带上（成功路径下面才读完整 body）。
      _ops!.checkStatus(
        res.statusCode,
        'GET $path',
        serverReason: await readSyncErrorBody(res),
      );
    }
    final String body = await _readBodyBounded(res);
    final List<dynamic> arr = jsonDecode(body) as List<dynamic>;
    return <T>[
      for (final dynamic e in arr) parse((e as Map).cast<String, Object?>()),
    ];
  }

  Future<List<RemoteDictionaryInfo>> listRemoteDictionaries() =>
      _listRemote('/api/library/dictionaries', RemoteDictionaryInfo.fromJson);

  /// 从对端 host 下载名为 [name] 的词典包到 [destination] 文件。
  Future<void> getRemoteDictionary(
    String name,
    File destination, {
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    await downloadContentFile(
      fileId: '$_apiBase/api/library/dictionaries/${Uri.encodeComponent(name)}',
      destination: destination,
      onProgress: onProgress,
    );
  }

  /// 把本地 [file]（.fushidict 包）推送到对端 host，导入名为 [name] 的词典。
  Future<void> putRemoteDictionary(
    String name,
    File file, {
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase/api/library/dictionaries/${Uri.encodeComponent(name)}',
    );
    final int length = await file.length();
    req.headers.set('Content-Type', 'application/octet-stream');
    req.headers.set('Content-Length', '$length');
    int sent = 0;
    await req.addStream(
      file.openRead().map((List<int> chunk) {
        sent += chunk.length;
        onProgress?.call(length > 0 ? sent / length : 0, sent);
        return chunk;
      }),
    );
    final HttpClientResponse res = await req.close();
    await res.drain<void>();
    _ops!.checkStatus(res.statusCode, 'PUT /api/library/dictionaries/$name');
  }

  /// 通知对端 host 删除名为 [name] 的词典。
  Future<void> deleteRemoteDictionary(String name) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'DELETE',
      '$_apiBase/api/library/dictionaries/${Uri.encodeComponent(name)}',
    );
    final HttpClientResponse res = await _sendBounded(req);
    await res.drain<void>();
    _ops!.checkStatus(res.statusCode, 'DELETE /api/library/dictionaries/$name');
  }

  // ── Live books (interconnect-only) ────────────────────────────────
  // 与 live dictionaries 对称：直打 /api/library/books，不经 WebDAV 暂存。

  /// 互联（局域网对端设备）：书架远端分区用「互联 / 对端设备」文案。
  @override
  RemoteBookSourceKind get remoteSourceKind =>
      RemoteBookSourceKind.interconnect;

  /// Keep the book catalogue and any recovery download on the same peer.
  Future<T> withLiveBookSourcePin<T>(
    InterconnectHostPin pin,
    Future<T> Function() body,
  ) => _pinned(pin, body);

  /// 列出对端 host 当前书库清单（直打 `/api/library/books`）。
  @override
  Future<List<RemoteBookInfo>> listRemoteBooks() =>
      _listRemote('/api/library/books', RemoteBookInfo.fromJson);

  /// 从对端 host 下载书名为 [title] 的书包（EPUB / 漫画包 / PDF 原件，内容即真相）
  /// 到 [destination] 文件。
  @override
  Future<void> getRemoteBook(
    String title,
    File destination, {
    void Function(double progress)? onProgress,
  }) async {
    await _resolvedForLive();
    await downloadContentFile(
      fileId: '$_apiBase/api/library/books/${Uri.encodeComponent(title)}',
      destination: destination,
      onProgress: syncTransferFractionOnly(onProgress),
    );
  }

  /// 把本地 [file]（.epub）推送到对端 host，导入书名为 [title] 的书。
  ///
  /// [displayTitle] / [displayTitleAt] 是本机用户给这本书改的名字及其 LWW 毫秒戳
  /// （BUG-1503）。body 是**裸 .epub 字节流**，没有 sidecar 也没有 multipart，所以
  /// 元数据走自定义 header —— 与本类视频推送的 [kVideoTitleHeader] 同一套先例
  /// （header 只收 ASCII，日文书名必须 [Uri.encodeComponent]）。
  ///
  /// additive：没改过名就一个 header 都不发，旧 host 对未知 header 一律静默忽略
  /// （`_serveAssetPackage` 的 PUT 分支从头到尾只读 body），所以对旧 host 零影响、
  /// 不需要任何版本协商。
  ///
  /// [presentSinceAt]：本机开始拥有这本书的时刻（`localAddedAt`），经
  /// [kPeerPushPresentSinceHeader] 交 host 的删除墓碑闸门裁决（反馈 Et3pmRzo0k）；
  /// host 否决时回 409，这里照常经 [WebDavOps.checkStatus] 抛给调用方记错误。
  Future<void> putRemoteBook(
    String title,
    File file, {
    String? displayTitle,
    int displayTitleAt = 0,
    int? presentSinceAt,
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase/api/library/books/${Uri.encodeComponent(title)}',
    );
    final int length = await file.length();
    req.headers.set('Content-Type', 'application/epub+zip');
    req.headers.set('Content-Length', '$length');
    _setPresentSinceHeader(req.headers, presentSinceAt);
    if (displayTitle != null &&
        displayTitle.isNotEmpty &&
        displayTitle != title) {
      setInterconnectHeader(
        req.headers,
        kBookDisplayTitleHeader,
        Uri.encodeComponent(displayTitle),
      );
      if (displayTitleAt > 0) {
        setInterconnectHeader(
          req.headers,
          kBookDisplayTitleAtHeader,
          '$displayTitleAt',
        );
      }
    }
    int sent = 0;
    await req.addStream(
      file.openRead().map((List<int> chunk) {
        sent += chunk.length;
        onProgress?.call(length > 0 ? sent / length : 0, sent);
        return chunk;
      }),
    );
    final HttpClientResponse res = await req.close();
    await res.drain<void>();
    _ops!.checkStatus(res.statusCode, 'PUT /api/library/books/$title');
  }

  // ── 互联漫画源（按页在线阅读）────────────────────────────────────────
  // 与上面的 books 通道**并存不重叠**：那条搬的是整卷 zip（「把这本搬过来」），
  // 这条搬的是页（「我在你那儿翻页」）。作品清单**不新开端点**——漫画本来就在
  // `/api/library/books` 里带 `format=='manga'` + `hasMangaContent` 出现。

  /// 对端漫画 [bookKey] 的页表。
  ///
  /// 老 host（没有 `/api/library/manga/**`）与关掉库服务的 host 都返回 404，这里
  /// 统一抛 [MangaInterconnectUnsupported]，由源页翻译成「对端 Fushi 版本过低」，
  /// 而不是退化成一本没有页的空章节让阅读器对着空白转圈。
  Future<RemoteMangaManifest> remoteMangaManifest(String bookKey) =>
      _fetchMangaManifest(
        '/api/library/manga/${Uri.encodeComponent(bookKey)}/manifest',
      );

  /// 对端章节式在线漫画 [bookKey] 中目录摘要 [chapterDigest] 那一章的页表
  /// （BUG-2474）。老 host / 该章对端没下载 → 404 → [MangaInterconnectUnsupported]
  /// 由调用方按阶段分类。
  Future<RemoteMangaManifest> remoteMangaChapterManifest(
    String bookKey,
    String chapterDigest,
  ) => _fetchMangaManifest(
    '/api/library/manga/${Uri.encodeComponent(bookKey)}'
    '/chapters/$chapterDigest/manifest',
  );

  Future<RemoteMangaManifest> _fetchMangaManifest(String path) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase$path',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      throw const MangaInterconnectUnsupported();
    }
    if (res.statusCode >= 400) {
      _ops!.checkStatus(
        res.statusCode,
        'GET $path',
        serverReason: await readSyncErrorBody(res),
      );
    }
    final String body = await _readBodyBounded(res);
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('Invalid manga manifest response');
    }
    return RemoteMangaManifest.fromJson(decoded.cast<String, Object?>());
  }

  /// 取对端漫画 [bookKey] 第 [index] 页（0 基）的页图字节。
  ///
  /// 走 [requestTimeout] 封顶而不是大文件那套 stall 超时：一页图是几百 KB 量级，
  /// 且阅读器等着它渲染——挂住不如尽早失败让上层重试。
  ///
  /// [expectedKeyDigest]（`remoteMangaPageKeyDigest(RemoteMangaPageInfo.key)`）非
  /// null 时随请求带给 host 核对（HBK-AUDIT-205）：host 此刻这一页已不是它，回 409，
  /// 这里抛 [MangaPageChanged]。
  Future<Uint8List> fetchRemoteMangaPage(
    String bookKey,
    int index, {
    String? expectedKeyDigest,
  }) => _fetchMangaPageBytes(
    '/api/library/manga/${Uri.encodeComponent(bookKey)}/pages/$index',
    expectedKeyDigest,
  );

  /// 章节式在线漫画的页图（BUG-2474），判据同 [fetchRemoteMangaPage]。
  Future<Uint8List> fetchRemoteMangaChapterPage(
    String bookKey,
    String chapterDigest,
    int index, {
    String? expectedKeyDigest,
  }) => _fetchMangaPageBytes(
    '/api/library/manga/${Uri.encodeComponent(bookKey)}'
    '/chapters/$chapterDigest/pages/$index',
    expectedKeyDigest,
  );

  Future<Uint8List> _fetchMangaPageBytes(
    String path,
    String? expectedKeyDigest,
  ) async {
    await _ensureResolved();
    final String query = expectedKeyDigest == null
        ? ''
        : '?$kMangaPageKeyQuery=${Uri.encodeQueryComponent(expectedKeyDigest)}';
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase$path$query',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      throw const MangaInterconnectUnsupported();
    }
    if (res.statusCode == 409) {
      throw MangaPageChanged(
        'GET $path -> 409: ${await readSyncErrorBody(res)}',
      );
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      await res.drain<void>();
      throw SyncBackendError('GET $path -> ${res.statusCode}');
    }
    return consolidateHttpClientResponseBytes(res).timeout(requestTimeout);
  }

  /// 通知对端 host 删除书名为 [title] 的书。
  Future<void> deleteRemoteBook(String title) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'DELETE',
      '$_apiBase/api/library/books/${Uri.encodeComponent(title)}',
    );
    final HttpClientResponse res = await _sendBounded(req);
    await res.drain<void>();
    _ops!.checkStatus(res.statusCode, 'DELETE /api/library/books/$title');
    remoteLibraryMutationRevision.value++;
  }

  /// 已配对 host **此刻**能不能连上（反馈 R8duEiqRuy：远端删除只在对端在线、可达时
  /// 提供，所有者 2026-10-31 拍板）。
  ///
  /// 不信上一次「已解析」的会话：对端可能在会话解析之后才掉线 / 睡眠 / 换网，旧会话
  /// 要等下一次真实请求失败才会被 [WebDavOps.onConnectivityError] 置脏。所以会话已
  /// 解析时先**原地复核**已选地址（与选路同一个逐候选探测 [probeFushiCandidate]，
  /// 真发一次带凭据的请求）：答得上就是可达，会话原封不动——随后那次删除请求打到的
  /// 正是这台 host。
  ///
  /// 复核期间**不**把会话置脏：菜单每打开一次都探一次，置脏会让探测窗口里并发的
  /// 每个请求（正在跑的同步 / 下载的下一个分片）各自重跑一遍全候选选路，选路结果
  /// 一换（同一台 host 的局域网 / 公网地址谁先应答）还会重建连接句柄、清目录缓存。
  /// 只有已选地址确实答不上（或凭据被拒）才置脏，走与所有网络操作相同的选路
  /// （[_ensureResolved]：组内并发 ping、核对 hostId、按候选凭据探测）换到别的地址
  /// 或判离线。
  Future<RemoteSourceReachability> probeHostReachability() async {
    final FushiClientUrl? active = _sessionResolved ? _activeCandidate : null;
    if (active != null) {
      bool alive;
      try {
        alive = await probeFushiCandidate(active, _token ?? '', _probe);
      } on SyncAuthError {
        // 这台拒了已选地址的凭据：交给下面的全候选选路判定（别的地址可能带着
        // 另一份有效凭据；全被拒时它抛 SyncAuthError → credentialRejected）。
        alive = false;
      }
      if (alive) return RemoteSourceReachability.reachable;
      // 复核期间会话可能已被别的操作换到了另一个地址：那份新会话不归这次探测作废。
      if (_sessionResolved && identical(_activeCandidate, active)) {
        _sessionResolved = false;
      }
    }
    try {
      await _ensureResolved();
      return RemoteSourceReachability.reachable;
    } on SyncAuthError {
      return RemoteSourceReachability.credentialRejected;
    } on SyncBackendError {
      // 含 [SyncPeerUnreachableError]：所有候选地址都探不到。
      return RemoteSourceReachability.unreachable;
    }
  }

  /// 读 host 端书 [bookKey] 的阅读进度（TODO-767）。host 返回 404（该书无记录）或
  /// 网络异常时返回 [RemoteBookProgress.empty]，让调用方退回本地 `reader_positions`
  /// （离线 / 旧 host 无端点不致崩溃）。
  @override
  Future<RemoteBookProgress> remoteBookProgress(String bookKey) async {
    await _resolvedForLive();
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/library/books/${Uri.encodeComponent(bookKey)}/progress',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return RemoteBookProgress.empty;
    }
    _ops!.checkStatus(
      res.statusCode,
      'GET /api/library/books/$bookKey/progress',
    );
    _noteLiveWriteSupport(res);
    final String body = await _readBodyBounded(res);
    final Map<String, dynamic> json = jsonDecode(body) as Map<String, dynamic>;
    return RemoteBookProgress.fromJson(json.cast<String, Object?>());
  }

  /// 向 host 上报书 [bookKey] 的本端阅读进度（TODO-767）。host 端取较新时间戳决定
  /// 是否覆盖（落 host 自己的 reader_positions）。
  @override
  Future<void> putRemoteBookProgress(
    String bookKey,
    RemoteBookProgress progress,
  ) async {
    await _resolvedForLive();
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase/api/library/books/${Uri.encodeComponent(bookKey)}/progress',
    );
    req.headers.set('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(jsonEncode(progress.toJson())));
    final HttpClientResponse res = await _sendBounded(req);
    await res.drain<void>();
    _ops!.checkStatus(
      res.statusCode,
      'PUT /api/library/books/$bookKey/progress',
    );
  }

  /// host 全部书的阅读进度一次取齐（`GET` [kBookProgressBatchPath]，反馈
  /// kM-Gb_Xnu-）：bookKey → 进度，没有进度的书不在表里（= [RemoteBookProgress.empty]，
  /// 与逐本 [remoteBookProgress] 同口径）。
  ///
  /// 老 host 没有这个端点（落进 WebDAV 文件分支回 404 / 405）→ 返回 null，调用方
  /// 回落逐本 GET。其它失败（网络、鉴权、5xx）照常抛，不降级成「全都没进度」——那会
  /// 让本轮把每本书都当成 host 无记录来判。
  Future<Map<String, RemoteBookProgress>?> remoteBookProgressSnapshot() async {
    await _resolvedForLive();
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase$kBookProgressBatchPath',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404 || res.statusCode == 405) {
      await res.drain<void>();
      return null;
    }
    if (res.statusCode >= 400) {
      _ops!.checkStatus(
        res.statusCode,
        'GET $kBookProgressBatchPath',
        serverReason: await readSyncErrorBody(res),
      );
    }
    _noteLiveWriteSupport(res);
    final Object? decoded = jsonDecode(await _readBodyBounded(res));
    if (decoded is! Map) {
      throw FormatException(
        'GET $kBookProgressBatchPath: expected a JSON object',
      );
    }
    return <String, RemoteBookProgress>{
      for (final MapEntry<dynamic, dynamic> e in decoded.entries)
        if (e.value is Map)
          e.key.toString(): RemoteBookProgress.fromJson(
            (e.value as Map).cast<String, Object?>(),
          ),
    };
  }

  /// 钉住 [pin] 一次取齐 host 替配对设备记着的 [kind] 断点 progress-only 记录（`GET`
  /// [kProgressOnlyPositionsPath]，设计稿 2026-11-28 progress-only §3.2）：键 → 断点。只在
  /// host 宣告 `liveLibrary.progressOnly` 后调；其它失败（404 / 网络 / 鉴权 / 5xx）照常抛，
  /// 不降级成「全都没进度」。
  Future<Map<String, LivePosition>> getProgressOnlyPositions(
    ProgressOnlyPositionKind kind, {
    InterconnectHostPin? pin,
  }) => _pinned(pin, () async {
    await _resolvedForLive();
    final String label =
        'GET $kProgressOnlyPositionsPath?kind=${kind.wireValue}';
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase$kProgressOnlyPositionsPath?kind=${kind.wireValue}',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode >= 300) {
      _ops!.checkStatus(
        res.statusCode,
        label,
        serverReason: await readSyncErrorBody(res),
      );
    }
    _noteLiveWriteSupport(res);
    final Object? decoded = jsonDecode(await _readBodyBounded(res));
    final Object? positions = decoded is Map
        ? decoded[kProgressOnlyPositionsKey]
        : null;
    if (positions is! Map) {
      throw FormatException(
        '$label: expected {"$kProgressOnlyPositionsKey": {...}}',
      );
    }
    return <String, LivePosition>{
      for (final MapEntry<dynamic, dynamic> e in positions.entries)
        if (e.value is Map)
          e.key.toString(): (
            positionMs: ((e.value as Map)['positionMs'] as num?)?.toInt() ?? 0,
            updatedAtMs:
                ((e.value as Map)['positionUpdatedAtMs'] as num?)?.toInt() ?? 0,
          ),
    };
  });

  // ── 聚合（统计 + 收藏，TODO-1056 phase C）────────────────────────────────────

  /// 拉取 host 端聚合快照的**原始响应体**（UTF-8 JSON 字节，TODO-1056 phase C）。
  /// 老 host 无该端点返回 404 时优雅降级返回 null（调用方跳过聚合步骤，与
  /// [remoteBookProgress] 的 404 降级同纪律）——绝不因老 server 缺端点崩溃。
  ///
  /// HBK-AUDIT-028：本 backend 只搬字节、不解码。整份快照的 UTF-8 / JSON 解码在
  /// [AggregateSyncService.syncOverClient] 里与折叠同一次后台计算完成（对比弹窗走
  /// [AggregateSyncService.readingStatCountsByTitle]），不落在调用方（UI）isolate。
  Future<Uint8List?> getRemoteAggregateBody() async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/library/aggregate',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return null; // 老 host 无聚合端点：降级跳过，不崩。
    }
    _ops!.checkStatus(res.statusCode, 'GET /api/library/aggregate');
    return _readBodyBytesBounded(res);
  }

  /// 向 host 上报（已在 client 端与 host 并集合并的）聚合快照（TODO-1056 phase C）。
  /// host 端用 MAX / 并集 upsert 折叠进自己 DB（幂等）。[body] 是在后台 isolate
  /// 编码好的 UTF-8 JSON 报文体（HBK-AUDIT-028），本 backend 只负责 PUT 搬运。
  Future<void> putRemoteAggregateBody(Uint8List body) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase/api/library/aggregate',
    );
    req.headers.set('Content-Type', 'application/json; charset=utf-8');
    req.contentLength = body.length;
    req.add(body);
    final HttpClientResponse res = await _sendBounded(req);
    await res.drain<void>();
    _ops!.checkStatus(res.statusCode, 'PUT /api/library/aggregate');
  }

  // ── Live collections (interconnect-only) ──────────────────────────
  // 合集双向同步（多端库联合视图 §2.3 任务5.3）：直打 /api/library/collections，
  // 不经 WebDAV 文件箱伪装的 __collections__ 资产（互联资产层是 live 端点适配，语义
  // 不同）。读-合并-写：GET host 清单 → 引擎合并 → 应用本地 → POST 合并后清单。

  /// 三条清单 GET（合集 / 标签 / 作品图谱）的条件请求缓存，键是路由（BUG-5606 审查
  /// 第 8 条）。只在内存里，与本实例同寿。
  final Map<String, _ManifestEtagSlot> _manifestSlots =
      <String, _ManifestEtagSlot>{};

  /// 当前会话的配对身份：配置签名（地址集 / 启用 / 指纹 / 令牌，见
  /// [_sessionSignature]）+ 选中的 host 身份与凭据。任一变了（取消配对、重新配对、
  /// 换了一台 host），旧 ETag 不再带出去。同一台 host 的地址之间切换不算变。
  String get _manifestScope =>
      '${_configSignature ?? ''}\n${_activeHostIdentity ?? ''}\n'
      '${_activeToken ?? ''}\n${_activeFingerprint ?? ''}';

  /// GET 一条清单 [route]，经 ETag 条件请求复用上一次的解析结果。
  ///
  /// - 上一次拿到的是同一配对身份下带 ETag 的 200：带 `If-None-Match` 去问，host
  ///   回 304 就原样返回缓存的那份对象（不下载、不解析）。清单类型的集合字段在
  ///   `fromJson` 里就是不可变的，调用方改不动它，下一次 304 拿到的仍是原样。
  /// - 老 host（200 不带 ETag）：不缓存，每次整份下载解析（同改动前）。
  /// - 404（老 host 无端点）→ null；连不上 / 超时 / 非 200·304 / 解析失败：清掉这条
  ///   缓存再抛，下一次整份重来。
  /// - 同一路由已有请求在飞（同一配对身份）时共用它的结局，不另发。
  Future<T?> _getManifestConditional<T extends Object>(
    String route,
    T Function(Object? json) decode,
  ) async {
    await _ensureResolved();
    final String scope = _manifestScope;
    final _ManifestEtagSlot? existing = _manifestSlots[route];
    final _ManifestEtagSlot? slot = existing != null && existing.scope == scope
        ? existing
        : null;
    final Future<Object?>? inFlight = slot?.flight;
    if (inFlight != null) return await inFlight as T?;
    final _ManifestEtagSlot mine = _ManifestEtagSlot(scope);
    if (slot != null && slot.value is T && slot.etag != null) {
      mine
        ..etag = slot.etag
        ..value = slot.value;
    }
    _manifestSlots[route] = mine;
    final Future<T?> flight = _revalidateManifest<T>(route, mine, decode);
    mine.flight = flight;
    try {
      return await flight;
    } finally {
      mine.flight = null;
      if (mine.value == null && identical(_manifestSlots[route], mine)) {
        _manifestSlots.remove(route);
      }
    }
  }

  Future<T?> _revalidateManifest<T extends Object>(
    String route,
    _ManifestEtagSlot slot,
    T Function(Object? json) decode,
  ) async {
    final String? cachedEtag = slot.etag;
    final Object? cached = slot.value;
    slot
      ..etag = null
      ..value = null;
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase$route',
    );
    if (cachedEtag != null && cached != null) {
      req.headers.set(HttpHeaders.ifNoneMatchHeader, cachedEtag);
    }
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == HttpStatus.notModified &&
        cachedEtag != null &&
        cached is T) {
      await res.drain<void>();
      slot
        ..etag = res.headers.value(HttpHeaders.etagHeader) ?? cachedEtag
        ..value = cached;
      return cached;
    }
    if (res.statusCode == 404) {
      await res.drain<void>();
      return null; // 老 host 无该端点：降级跳过，不崩。
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      // 含没带条件却回来的 304（host 契约外）：没有可复用的东西，按失败处理。
      await res.drain<void>();
      _ops!.checkStatus(res.statusCode, 'GET $route');
      throw SyncBackendError('GET $route: unexpected HTTP ${res.statusCode}');
    }
    final String? etag = res.headers.value(HttpHeaders.etagHeader);
    final T value = decode(jsonDecode(await _readBodyBounded(res)));
    if (etag != null && etag.isNotEmpty) {
      slot
        ..etag = etag
        ..value = value;
    }
    return value;
  }

  /// GET 对端 host 当前合集清单（读）。老 host 无该端点返回 404 时优雅降级返回 null
  /// （调用方跳过整个合集同步步骤，绝不因老 server 缺端点崩溃，与 [getRemoteAggregateBody]
  /// 的 404 降级同纪律）。返回的清单已按 [CollectionManifest.fromJson] 解码；host 带
  /// ETag 时经条件请求复用上一次的结果（[_getManifestConditional]）。
  Future<CollectionManifest?> getRemoteCollectionManifest() =>
      _getManifestConditional<CollectionManifest>(
        '/api/library/collections',
        CollectionManifest.fromJson,
      );

  /// POST 本端合并后清单到对端 host（写），host 并入自己 DB（成员并集 + 墓碑防复活 +
  /// 手动序 LWW）并返回其合并结果。返回体供调用方核对/调试；互联读-合并-写的收敛
  /// 已在 client 端 GET+merge 阶段完成，本方法只负责把结果推给 host 落库。
  Future<CollectionManifest> putRemoteCollectionManifest(
    CollectionManifest manifest,
  ) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'POST',
      '$_apiBase/api/library/collections',
    );
    req.headers.set('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(manifest.canonicalJson()));
    final HttpClientResponse res = await _sendBounded(req);
    _ops!.checkStatus(res.statusCode, 'POST /api/library/collections');
    final String body = await _readBodyBounded(res);
    return CollectionManifest.fromJson(jsonDecode(body));
  }

  // ── Live tags (interconnect-only) ─────────────────────────────────────
  // 互联标签同步（`tag_sync.dart`）：直打 /api/library/tags，同合集清单的读-合并-写。

  /// GET 对端 host 标签清单。老 host 无端点（404）返回 null，调用方跳过标签维度。
  /// 经条件请求复用上一次的结果（[_getManifestConditional]）。
  Future<TagManifest?> getRemoteTagManifest() =>
      _getManifestConditional<TagManifest>(
        '/api/library/tags',
        TagManifest.fromJson,
      );

  /// POST 本机标签清单到 host，host 按 LWW 并入自己 DB 并回并入后的清单。
  Future<TagManifest> putRemoteTagManifest(TagManifest manifest) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'POST',
      '$_apiBase/api/library/tags',
    );
    req.headers.set('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(manifest.canonicalJson()));
    final HttpClientResponse res = await _sendBounded(req);
    _ops!.checkStatus(res.statusCode, 'POST /api/library/tags');
    final String body = await _readBodyBounded(res);
    return TagManifest.fromJson(jsonDecode(body));
  }

  // ── Live media links (interconnect-only) ──────────────────────────────
  // 互联作品图谱同步（`media_link_sync.dart`）：直打 /api/library/media-links。

  /// GET 对端 host 作品图谱清单。老 host 无端点（404）返回 null，调用方跳过。
  /// 经条件请求复用上一次的结果（[_getManifestConditional]）。
  Future<MediaLinkManifest?> getRemoteMediaLinkManifest() =>
      _getManifestConditional<MediaLinkManifest>(
        '/api/library/media-links',
        MediaLinkManifest.fromJson,
      );

  /// POST 本机作品图谱清单到 host，host 按整行 LWW 并入并回并入后的清单。
  Future<MediaLinkManifest> putRemoteMediaLinkManifest(
    MediaLinkManifest manifest,
  ) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'POST',
      '$_apiBase/api/library/media-links',
    );
    req.headers.set('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(manifest.canonicalJson()));
    final HttpClientResponse res = await _sendBounded(req);
    _ops!.checkStatus(res.statusCode, 'POST /api/library/media-links');
    final String body = await _readBodyBounded(res);
    return MediaLinkManifest.fromJson(jsonDecode(body));
  }

  // ── Live online library items (interconnect-only) ──────────────────────
  // 在线源条目清单（`online_library_sync.dart`，拍板台 mY5VWg1nD-）。

  /// GET host 上的各设备在线源条目清单（含 host 自己的）。老 host 无端点（404）
  /// 返回 null，调用方记「对端版本过旧」后跳过。
  Future<List<OnlineLibraryManifest>?> getRemoteOnlineLibraryManifests() async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase$kOnlineLibraryItemsPath',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return null;
    }
    _ops!.checkStatus(res.statusCode, 'GET $kOnlineLibraryItemsPath');
    final Object? decoded = jsonDecode(await _readBodyBounded(res));
    final Object? list = decoded is Map ? decoded['manifests'] : null;
    if (list is! List) {
      throw const FormatException('online library manifests: bad body');
    }
    final List<OnlineLibraryManifest> out = <OnlineLibraryManifest>[];
    for (final Object? raw in list) {
      // 单份坏清单只丢那一份（那台设备下次推送时覆盖），不让整轮作废。
      try {
        out.add(OnlineLibraryManifest.fromJson(raw));
      } on FormatException {
        continue;
      }
    }
    return out;
  }

  /// PUT 本机在线源条目清单到 host。
  Future<void> putRemoteOnlineLibraryManifest(
    OnlineLibraryManifest manifest,
  ) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase$kOnlineLibraryItemsPath',
    );
    req.headers.set('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(manifest.canonicalJson()));
    final HttpClientResponse res = await _sendBounded(req);
    _ops!.checkStatus(res.statusCode, 'PUT $kOnlineLibraryItemsPath');
    await res.drain<void>();
  }

  // ── Live video metadata (interconnect-only, #7) ────────────────────────
  // `docs/specs/2026-09-12-interconnect-scrape-metadata.md`。

  /// 7c：GET host 全部作品刮削元数据（[since] 非 null 只取 updatedAt 更新的）。
  /// 老 host 无端点 404 → null（调用方跳过元数据同步，不崩）。
  Future<List<VideoMetadataWorkEntry>?> getRemoteVideoMetadata({
    int? since,
    String? bookUid,
  }) async {
    await _ensureResolved();
    final String query = Uri(
      queryParameters: <String, String>{
        if (since != null) 'since': '$since',
        if (bookUid != null) 'bookUid': bookUid,
      },
    ).query;
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/library/metadata${query.isEmpty ? '' : '?$query'}',
    );
    final HttpClientResponse res = await _sendBounded(
      req,
      timeout: metadataRequestTimeout,
    );
    if (res.statusCode == 404) {
      await res.drain<void>();
      return null;
    }
    _ops!.checkStatus(res.statusCode, 'GET /api/library/metadata');
    final Object? decoded = jsonDecode(await _readBodyBounded(res));
    final List<VideoMetadataWorkEntry> out = <VideoMetadataWorkEntry>[];
    if (decoded is Map && decoded['works'] is List) {
      for (final Object? raw in decoded['works'] as List<Object?>) {
        try {
          out.add(VideoMetadataWorkEntry.fromJson(raw));
        } on FormatException {
          // 单条坏数据跳过，不让整份清单失效。
        }
      }
    }
    return out;
  }

  /// 7a：让 host 按 [query] 搜候选（host 自己的 provider / 主源 / 资料语言配置）。
  Future<List<VideoMetadataCandidateEntry>>
  searchRemoteVideoMetadataCandidates({
    required VideoMetadataWorkKey key,
    required String query,
  }) async {
    final Object? decoded = await _postMetadataJson(
      '/api/library/metadata/candidates',
      <String, Object?>{'key': key.toJson(), 'query': query},
    );
    return <VideoMetadataCandidateEntry>[
      if (decoded is Map && decoded['candidates'] is List)
        for (final Object? raw in decoded['candidates'] as List<Object?>)
          VideoMetadataCandidateEntry.fromJson(raw),
    ];
  }

  /// 7a：让 host 用 [lookup] 重刮 [key]。200 / 409 都解成 [VideoMetadataWriteResult]。
  Future<VideoMetadataWriteResult> requestRemoteVideoMetadataScrape({
    required VideoMetadataWorkKey key,
    required VideoMetadataLookup lookup,
  }) async {
    final Object? decoded = await _postMetadataJson(
      '/api/library/metadata/scrape',
      <String, Object?>{
        'key': key.toJson(),
        'lookup': encodeVideoMetadataLookup(lookup),
      },
    );
    return VideoMetadataWriteResult.fromJson(decoded);
  }

  /// TMDB 备选排序：host 上 [key] 那部剧的全部 episode groups + 当前选定。
  /// host 报合集对应多个作品（409 ambiguousWork）时返回 null 并把 [VideoMetadataWriteResult]
  /// 交给调用方（走 [requestRemoteVideoMetadataScrape] 同款选作品流程）。
  Future<
    ({
      VideoMetadataEpisodeGroupListing? listing,
      VideoMetadataWriteResult? conflict,
    })
  >
  listRemoteVideoMetadataEpisodeGroups({
    required VideoMetadataWorkKey key,
  }) async {
    final Object? decoded = await _postMetadataJson(
      '/api/library/metadata/episode-groups',
      <String, Object?>{'key': key.toJson()},
    );
    if (decoded is Map && decoded.containsKey('ok')) {
      return (
        listing: null,
        conflict: VideoMetadataWriteResult.fromJson(decoded),
      );
    }
    return (
      listing: VideoMetadataEpisodeGroupListing.fromJson(decoded),
      conflict: null,
    );
  }

  /// TMDB 备选排序：让 host 选定 [groupId]（null = 默认排序）并按它重刮。
  Future<VideoMetadataWriteResult> setRemoteVideoMetadataEpisodeGroup({
    required VideoMetadataWorkKey key,
    required String? groupId,
  }) async {
    final Object? decoded = await _postMetadataJson(
      '/api/library/metadata/episode-group',
      <String, Object?>{'key': key.toJson(), 'groupId': groupId},
    );
    return VideoMetadataWriteResult.fromJson(decoded);
  }

  /// 7b：把本机刮好的 [work] 写回 host。409 identity 冲突也解成结果对象由 UI 决定。
  Future<VideoMetadataWriteResult> putRemoteVideoMetadata({
    required VideoMetadataWorkKey key,
    required VideoMetadataLookup lookup,
    required VideoMetadataWork work,
    bool replaceIdentity = false,
  }) async {
    final Object? decoded =
        await _postMetadataJson('/api/library/metadata', <String, Object?>{
          'key': key.toJson(),
          'lookup': encodeVideoMetadataLookup(lookup),
          'work': encodeVideoMetadataWork(work),
          'replaceIdentity': replaceIdentity,
        }, method: 'PUT');
    return VideoMetadataWriteResult.fromJson(decoded);
  }

  /// 元数据端点共用的 JSON 往返：409 是协议内的可解释拒绝，与 200 一样返回 body；
  /// 其余非 2xx 走 [checkStatus] 抛错。
  Future<Object?> _postMetadataJson(
    String path,
    Map<String, Object?> body, {
    String method = 'POST',
  }) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      method,
      '$_apiBase$path',
    );
    req.headers.set('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(jsonEncode(body)));
    final HttpClientResponse res = await _sendBounded(
      req,
      timeout: metadataRequestTimeout,
    );
    // 老 host 没有元数据端点：归一成一种可识别异常，UI 提示「对端不支持」而不是
    // 一句通用错误（审查 #8：客户端不消费能力位，按 404 现场判定同样零破坏）。
    if (res.statusCode == 404) {
      await res.drain<void>();
      throw const RemoteVideoMetadataUnsupported();
    }
    if (res.statusCode != 409) {
      _ops!.checkStatus(res.statusCode, '$method $path');
    }
    return jsonDecode(await _readBodyBounded(res));
  }

  /// 推送请求带上本机存在起始时刻（[kPeerPushPresentSinceHeader]）。时刻未知（null）
  /// 就不发——host 按「未报」处理，与旧版 client 同一判据，不编造时刻。
  static void _setPresentSinceHeader(HttpHeaders headers, int? presentSinceAt) {
    if (presentSinceAt == null) return;
    setInterconnectHeader(
      headers,
      kPeerPushPresentSinceHeader,
      '$presentSinceAt',
    );
  }

  /// GET 对端 host 当前删除墓碑清单（显式确认式删除传播，host→client 消费方向）。
  /// 老 host 无 `/api/tombstones` 端点返回 404 时优雅降级返回 null（调用方跳过删除墓碑
  /// 消费，绝不因老 server 缺端点崩溃，与 [getRemoteCollectionManifest] 同纪律）。
  /// 返回体是 JSON 数组，逐条 [parseDeletionTombstoneJson] 解码；非法条目安全跳过。
  Future<List<({String mediaType, String itemKey, int deletedAt})>?>
  getRemoteDeletionTombstones() async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/tombstones',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return null; // 老 host 无删除墓碑端点：降级跳过，不崩。
    }
    _ops!.checkStatus(res.statusCode, 'GET /api/tombstones');
    final String body = await _readBodyBounded(res);
    final Object? decoded = jsonDecode(body);
    final List<({String mediaType, String itemKey, int deletedAt})> out =
        <({String mediaType, String itemKey, int deletedAt})>[];
    if (decoded is List) {
      for (final Object? e in decoded) {
        final parsed = parseDeletionTombstoneJson(e);
        if (parsed != null) out.add(parsed);
      }
    }
    return out;
  }

  // ── Live local audio (interconnect-only) ──────────────────────────
  // 与 live books 对称：直打 /api/library/localaudio，不经 WebDAV 暂存。

  /// 列出对端 host 当前本地音频来源清单（直打 `/api/library/localaudio`）。
  Future<List<RemoteLocalAudioInfo>> listRemoteLocalAudio() =>
      _listRemote('/api/library/localaudio', RemoteLocalAudioInfo.fromJson);

  /// 从对端 host 下载 [key] 指向的本地音频库到 [dest] 文件。[key] 用清单条目的
  /// `RemoteLocalAudioInfo.key`：新 host 给了内容身份就是 contentId，旧 host 是
  /// displayName。
  Future<void> getRemoteLocalAudio(
    String key,
    File dest, {
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    await downloadContentFile(
      fileId: '$_apiBase/api/library/localaudio/${Uri.encodeComponent(key)}',
      destination: dest,
      onProgress: onProgress,
    );
  }

  /// 把本地 [file] 推送到对端 host，导入 displayName 为 [displayName] 的本地音频来源。
  Future<void> putRemoteLocalAudio(
    String displayName,
    File file, {
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase/api/library/localaudio/${Uri.encodeComponent(displayName)}',
    );
    final int length = await file.length();
    req.headers.set('Content-Type', 'application/octet-stream');
    req.headers.set('Content-Length', '$length');
    int sent = 0;
    await req.addStream(
      file.openRead().map((List<int> chunk) {
        sent += chunk.length;
        onProgress?.call(length > 0 ? sent / length : 0, sent);
        return chunk;
      }),
    );
    final HttpClientResponse res = await req.close();
    await res.drain<void>();
    _ops!.checkStatus(
      res.statusCode,
      'PUT /api/library/localaudio/$displayName',
    );
  }

  /// 通知对端 host 删除内容身份为 [contentId] 的本地音频来源（HBK-AUDIT-022：
  /// 删除只认内容身份，host 不按显示名删）。
  Future<void> deleteRemoteLocalAudio(String contentId) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'DELETE',
      '$_apiBase/api/library/localaudio/${Uri.encodeComponent(contentId)}',
    );
    final HttpClientResponse res = await _sendBounded(req);
    await res.drain<void>();
    _ops!.checkStatus(
      res.statusCode,
      'DELETE /api/library/localaudio/$contentId',
    );
    remoteLibraryMutationRevision.value++;
  }

  // ── Live audiobooks (interconnect-only) ───────────────────────────
  // 与 live books 对称：直打 /api/library/audiobooks，不经 WebDAV 暂存。

  /// 列出对端 host 当前有声书清单（直打 `/api/library/audiobooks`）。
  Future<List<RemoteAudiobookInfo>> listRemoteAudiobooks() =>
      _listRemote('/api/library/audiobooks', RemoteAudiobookInfo.fromJson);

  /// 从对端 host 下载 bookKey 为 [bookKey] 的有声书到 [dest] 文件。
  ///
  /// [fresh]：用户显式「重新下载」——让 host 作废它 15 分钟导出缓存里的旧包
  /// （`?fresh=1`），否则 host 刚重新转录 / 换了字幕，拿到的仍是改之前打的包。
  /// 旧 host 不认这个参数，照旧回缓存包（最多旧 15 分钟）。
  Future<void> getRemoteAudiobook(
    String bookKey,
    File dest, {
    SyncTransferProgress? onProgress,
    bool fresh = false,
  }) async {
    await _ensureResolved();
    await downloadContentFile(
      fileId:
          '$_apiBase/api/library/audiobooks/${Uri.encodeComponent(bookKey)}'
          '${fresh ? '?fresh=1' : ''}',
      destination: dest,
      onProgress: onProgress,
    );
  }

  /// 只下载有声书 [identity] 的**字幕侧**包（对齐文件 + 字幕 + cue，不含音频）到
  /// [dest]，供「只更新字幕」。旧 host 没有这条端点 → 404 抛 [SyncBackendError]，
  /// 调用方提示用户改走整本重下。
  Future<void> getRemoteAudiobookSubtitles(
    String identity,
    File dest, {
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    await downloadContentFile(
      fileId:
          '$_apiBase/api/library/audiobooks/'
          '${Uri.encodeComponent(identity)}/subtitles',
      destination: dest,
      onProgress: onProgress,
    );
  }

  /// 把本地 [file] 推送到对端 host，导入 bookKey 为 [bookKey] 的有声书。
  /// [presentSinceAt] 同 [putRemoteBook]（删除墓碑闸门，反馈 Et3pmRzo0k）。
  Future<void> putRemoteAudiobook(
    String bookKey,
    File file, {
    int? presentSinceAt,
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase/api/library/audiobooks/${Uri.encodeComponent(bookKey)}',
    );
    final int length = await file.length();
    req.headers.set('Content-Type', 'application/octet-stream');
    req.headers.set('Content-Length', '$length');
    _setPresentSinceHeader(req.headers, presentSinceAt);
    int sent = 0;
    await req.addStream(
      file.openRead().map((List<int> chunk) {
        sent += chunk.length;
        onProgress?.call(length > 0 ? sent / length : 0, sent);
        return chunk;
      }),
    );
    final HttpClientResponse res = await req.close();
    await res.drain<void>();
    _ops!.checkStatus(res.statusCode, 'PUT /api/library/audiobooks/$bookKey');
  }

  /// 通知对端 host 删除 bookKey 为 [bookKey] 的有声书。
  Future<void> deleteRemoteAudiobook(String bookKey) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'DELETE',
      '$_apiBase/api/library/audiobooks/${Uri.encodeComponent(bookKey)}',
    );
    final HttpClientResponse res = await _sendBounded(req);
    await res.drain<void>();
    _ops!.checkStatus(
      res.statusCode,
      'DELETE /api/library/audiobooks/$bookKey',
    );
    remoteLibraryMutationRevision.value++;
  }

  /// 读 host 端有声书 [bookKey] 的播放断点（BUG-471）。host 返回 404（有声书不存在）
  /// 或网络异常时返回 (0, 0)，让调用方退回本地 prefs（离线/旧 host 无端点不致崩溃）。
  Future<({int positionMs, int updatedAtMs})> remoteAudiobookPosition(
    String bookKey,
  ) async {
    await _resolvedForLive();
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/library/audiobooks/${Uri.encodeComponent(bookKey)}/position',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return (positionMs: 0, updatedAtMs: 0);
    }
    _ops!.checkStatus(
      res.statusCode,
      'GET /api/library/audiobooks/$bookKey/position',
    );
    _noteLiveWriteSupport(res);
    final String body = await _readBodyBounded(res);
    final Map<String, dynamic> json = jsonDecode(body) as Map<String, dynamic>;
    return (
      positionMs: (json['positionMs'] as num?)?.toInt() ?? 0,
      updatedAtMs: (json['positionUpdatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }

  /// 向 host 上报有声书 [bookKey] 的本端播放断点（BUG-471）。host 端取较新时间戳决定
  /// 是否覆盖。旧 peer 无此端点经 checkStatus 抛错由调用方逐项容错降级。
  Future<void> putRemoteAudiobookPosition(
    String bookKey,
    int positionMs,
    int updatedAtMs,
  ) async {
    await _resolvedForLive();
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase/api/library/audiobooks/${Uri.encodeComponent(bookKey)}/position',
    );
    req.headers.set('Content-Type', 'application/json; charset=utf-8');
    req.add(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'positionMs': positionMs,
          'positionUpdatedAtMs': updatedAtMs,
        }),
      ),
    );
    final HttpClientResponse res = await _sendBounded(req);
    await res.drain<void>();
    _ops!.checkStatus(
      res.statusCode,
      'PUT /api/library/audiobooks/$bookKey/position',
    );
  }

  /// 读 host 端有声书 [identity] 的调轴（互联完整支持批次）。404（旧 host 无端点 /
  /// 有声书不存在）返回 (0, 0)，与 [remoteAudiobookPosition] 同款降级。
  Future<({int delayMs, int updatedAtMs})> remoteAudiobookDelay(
    String identity,
  ) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/library/audiobooks/${Uri.encodeComponent(identity)}/delay',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return (delayMs: 0, updatedAtMs: 0);
    }
    _ops!.checkStatus(
      res.statusCode,
      'GET /api/library/audiobooks/$identity/delay',
    );
    final String body = await _readBodyBounded(res);
    final Map<String, dynamic> json = jsonDecode(body) as Map<String, dynamic>;
    return (
      delayMs: (json['delayMs'] as num?)?.toInt() ?? 0,
      updatedAtMs: (json['delayUpdatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }

  /// 向 host 上报有声书 [identity] 的调轴。host「严格较新时间戳者胜」；旧 host 无
  /// 端点经 checkStatus 抛错由调用方 best-effort 容错。
  Future<void> putRemoteAudiobookDelay(
    String identity,
    int delayMs,
    int updatedAtMs,
  ) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase/api/library/audiobooks/${Uri.encodeComponent(identity)}/delay',
    );
    req.headers.set('Content-Type', 'application/json; charset=utf-8');
    req.add(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'delayMs': delayMs,
          'delayUpdatedAtMs': updatedAtMs,
        }),
      ),
    );
    final HttpClientResponse res = await _sendBounded(req);
    await res.drain<void>();
    _ops!.checkStatus(
      res.statusCode,
      'PUT /api/library/audiobooks/$identity/delay',
    );
  }

  // ── Remote videos (interconnect-only, read-only) ─────────────────────────
  // 视频只远程观看/可选下载，不参与双向同步。Host 的 /stream 端点使用短时
  // token URL，media_kit 可直接播放，不依赖自定义 HTTP header。

  /// 列出对端 host 当前视频清单（直打 `/api/library/videos`）。老 host 无该端点返回
  /// 404 时优雅降级返回空表（与 [getRemoteAggregateBody] / [getRemoteCollectionManifest]
  /// 的 404 降级同纪律——绝不因老 server 缺端点抛异常让整页占位卡消失/转圈）。请求
  /// 用 [requestTimeout] 封顶，防止 host 接受连接后卡住响应导致视频页无限等待。
  /// 拉取 host 最近活动事件（新首页 Activity 面板互联数据源；display-only）。
  /// 老 host 无此端点（404）降级空列表；坏条目逐条跳过不拖垮整表。
  Future<List<RemoteActivityEvent>> listRemoteActivity({
    int limit = 100,
  }) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/library/activity?limit=$limit',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return const <RemoteActivityEvent>[]; // 老 host 无活动端点：降级空表。
    }
    _ops!.checkStatus(res.statusCode, 'GET /api/library/activity');
    final String body = await _readBodyBounded(res);
    final List<dynamic> arr = jsonDecode(body) as List<dynamic>;
    final List<RemoteActivityEvent> events = <RemoteActivityEvent>[];
    for (final dynamic e in arr) {
      if (e is! Map) continue;
      final RemoteActivityEvent event = RemoteActivityEvent.fromJson(
        e.cast<String, Object?>(),
      );
      // 坏条目（缺核心字段）跳过：混排展示要求类型/标题/时刻齐全。
      if (event.eventType.isEmpty ||
          event.title.isEmpty ||
          event.timestampMs <= 0) {
        continue;
      }
      events.add(event);
    }
    return events;
  }

  @override
  /// 老 host 无视频端点 → 404 降级空表（不崩不转圈）；清单可能很慢，故超时封顶。
  Future<List<RemoteVideoInfo>> listRemoteVideos() => _listRemote(
    '/api/library/videos',
    RemoteVideoInfo.fromJson,
    degradeOn404: true,
  );

  /// 把本地视频 [file] 上传到对端 host，注册成 bookUid 为 [id] 的视频（client→host，
  /// syncVideoFiles 开关驱动的 live push）。[title] 与原始文件名经 URL-encode 走 header
  /// （HTTP header 只收 ASCII，日文标题/文件名必须编码）。流式发送、不整块读进内存
  /// （视频 GB 级），进度经 [onProgress] 上报。[presentSinceAt] 同 [putRemoteBook]
  /// （删除墓碑闸门，反馈 Et3pmRzo0k）。
  Future<void> putRemoteVideo(
    String id,
    File file, {
    required String title,
    int? presentSinceAt,
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase/api/library/videos/${_encodeVideoId(id)}',
    );
    final int length = await file.length();
    final String baseName = file.path.split(RegExp(r'[/\\]')).last;
    req.headers.set('Content-Type', 'application/octet-stream');
    req.headers.set('Content-Length', '$length');
    _setPresentSinceHeader(req.headers, presentSinceAt);
    setInterconnectHeader(
      req.headers,
      kVideoTitleHeader,
      Uri.encodeComponent(title),
    );
    setInterconnectHeader(
      req.headers,
      kVideoFilenameHeader,
      Uri.encodeComponent(baseName),
    );
    int sent = 0;
    await req.addStream(
      file.openRead().map((List<int> chunk) {
        sent += chunk.length;
        onProgress?.call(length > 0 ? sent / length : 0, sent);
        return chunk;
      }),
    );
    final HttpClientResponse res = await req.close();
    await res.drain<void>();
    _ops!.checkStatus(res.statusCode, 'PUT /api/library/videos/$id');
  }

  /// host 是否声明能收流媒体书注册（`liveLibrary.streamVideos`，拍板台 Z2OhxAjKVv）。
  ///
  /// 推之前必须先问：老 host 没有 `.../streamentry` 路由，带后缀的 PUT 会落进它的
  /// 「裸 id 上传视频」分支，把 JSON 请求体当视频文件入库。同一 host 基址只探一次。
  Future<bool> hostAcceptsStreamVideos() async =>
      (await _liveLibraryCapabilities())[kLiveLibraryStreamVideosCapability] ==
      true;

  /// 在对端 host 视频库注册一本流媒体书（只有标题 + URL + 重开规格，不传字节）。
  ///
  /// [presentSinceAt] 是本机开始拥有这一行的时刻，host 的删除墓碑闸门据此判断这份
  /// 是删除之前就有的（409 → [StreamVideoPushResult.vetoed]），还是删后重新加入的。
  /// 其余非 2xx 照常抛。调用方须先确认 [hostAcceptsStreamVideos]。
  Future<StreamVideoPushResult> putRemoteStreamVideo(
    String id,
    StreamVideoRegistration entry, {
    int? presentSinceAt,
  }) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase/api/library/videos/${_encodeVideoId(id)}/'
          '$kStreamVideoEntryPathSuffix',
    );
    req.headers.set('Content-Type', 'application/json; charset=utf-8');
    _setPresentSinceHeader(req.headers, presentSinceAt);
    req.add(utf8.encode(jsonEncode(entry.toJson())));
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 409) {
      await res.drain<void>();
      return StreamVideoPushResult.vetoed;
    }
    _ops!.checkStatus(
      res.statusCode,
      'PUT /api/library/videos/$id/$kStreamVideoEntryPathSuffix',
    );
    final Object? decoded = jsonDecode(await _readBodyBounded(res));
    return decoded is Map && decoded['created'] == true
        ? StreamVideoPushResult.created
        : StreamVideoPushResult.existed;
  }

  /// 通知对端 host 删除 bookUid 为 [id] 的视频（远端视频卡长按删除 / 「从所有设备
  /// 删除」的墓碑推送）。
  ///
  /// 返回 true = host 已删除；false = 该 host 不支持视频删除（旧版本 app 无此端点，
  /// 或 host 库服务未实现 `VideoDeletionHost`，两者都表现为 404/405）。调用方据此
  /// 区分「删成了」与「对端不支持」——后者不该报错给用户、也不该标记墓碑已发布，
  /// 留待 host 升级后下次同步重试。其余失败照常抛（[WebDavOps.checkStatus]），
  /// 与 [putRemoteVideoSubtitle] 的旧 host 降级同款。
  Future<bool> deleteRemoteVideo(String id) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'DELETE',
      '$_apiBase/api/library/videos/${_encodeVideoId(id)}',
    );
    final HttpClientResponse res = await _sendBounded(req);
    await res.drain<void>();
    if (res.statusCode == 404 || res.statusCode == 405) return false;
    _ops!.checkStatus(res.statusCode, 'DELETE /api/library/videos/$id');
    remoteLibraryMutationRevision.value++;
    return true;
  }

  /// 把视频 [id] 的一个外挂字幕 sidecar [file] 推给 host（BUG-964，随
  /// [putRemoteVideo] 的 live push 一起走）。[suffix] 是相对视频 stem 的字幕后缀
  /// （`.srt` / `.ja.srt` …，host 端按自己的视频文件名 stem + suffix 落盘）。
  ///
  /// 返回 true = host 已接收；false = 老 host 无此端点（404/405），调用方据此
  /// 停止本轮后续字幕推送并提示升级 host（与合集端点缺失同纪律）。其余失败
  /// 照常抛（[WebDavOps.checkStatus]）。
  ///
  /// 这条是 live push 的镜像语义：host 按 [suffix] 落盘，**同名旧文件直接被覆盖**。
  /// 用户在远端播放时导入 / 重定时的字幕要走 [putRemoteVideoSubtitleAsDefault]。
  Future<bool> putRemoteVideoSubtitle(
    String id,
    File file, {
    required String suffix,
  }) async {
    final HttpClientResponse res = await _sendVideoSubtitle(
      id,
      file,
      suffix: suffix,
      asDefault: false,
    );
    await res.drain<void>();
    if (res.statusCode == 404 || res.statusCode == 405) return false;
    _ops!.checkStatus(res.statusCode, 'PUT /api/library/videos/$id/subtitle');
    return true;
  }

  /// 把用户在远端播放时导入 / 重定时的字幕 [file] 推给 host，设为视频 [id] 这一集的
  /// 默认字幕：host 按**自己的**学习语言定后缀，压过它的旧 sidecar 改名 `.fushi-bak`
  /// 让位（见 `VideoSubtitleDefaultHost`）。[suffix] 只用来告诉 host 字幕格式。
  ///
  /// BUG-2728：先看 host 的能力位 `liveLibrary.videoSubtitleDefault`
  /// （[hostSupportsVideoSubtitleDefault]），不支持就**不发请求**、返回
  /// [RemoteSubtitleDefaultUpload.hostUnsupported]。老 host 不认
  /// [kSubtitleDefaultHeader]，会走 live push 旧路径按 [suffix] 落盘，
  /// `rename` 直接覆盖 host 上同名的旧字幕、不留备份——宁可只留本机。
  ///
  /// 只有 host 回了实际落盘后缀（响应头 [kSubtitleSuffixHeader]，新语义才有；
  /// 改名前的 host 只回旧名，按 [interconnectHeaderNameCandidates] 回退）才算
  /// [RemoteSubtitleDefaultUpload.applied]。网络 / 其余 HTTP 失败照常抛。
  ///
  /// [episodeIndex] > 0（host 播放列表第 N 集）带 `?episode=N`，host 落到那一集文件
  /// 旁。要 host 声明 `liveLibrary.videoSubtitleDefaultEpisode`：老 host 不认 `episode`，
  /// 会落到第 0 集旁、压掉第 0 集的默认字幕，所以不支持时同样不发请求。
  Future<RemoteSubtitleDefaultUpload> putRemoteVideoSubtitleAsDefault(
    String id,
    File file, {
    required String suffix,
    int episodeIndex = 0,
  }) async {
    final Map<Object?, Object?> live = await _liveLibraryCapabilities();
    if (live['videoSubtitleDefault'] != true ||
        (episodeIndex > 0 && live['videoSubtitleDefaultEpisode'] != true)) {
      return RemoteSubtitleDefaultUpload.hostUnsupported;
    }
    final HttpClientResponse res = await _sendVideoSubtitle(
      id,
      file,
      suffix: suffix,
      asDefault: true,
      episodeIndex: episodeIndex,
    );
    String? placed;
    for (final String name in interconnectHeaderNameCandidates(
      kSubtitleSuffixHeader,
    )) {
      placed = res.headers.value(name);
      if (placed != null && placed.isNotEmpty) break;
    }
    await res.drain<void>();
    // 404/405：没有上传端点；409：新 host 的库服务不支持默认字幕（server 侧第二道门，
    // 已拒绝、未落盘）。
    if (res.statusCode == 404 ||
        res.statusCode == 405 ||
        res.statusCode == 409) {
      return RemoteSubtitleDefaultUpload.hostUnsupported;
    }
    _ops!.checkStatus(res.statusCode, 'PUT /api/library/videos/$id/subtitle');
    return placed == null || placed.isEmpty
        ? RemoteSubtitleDefaultUpload.hostUnsupported
        : RemoteSubtitleDefaultUpload.applied;
  }

  Future<HttpClientResponse> _sendVideoSubtitle(
    String id,
    File file, {
    required String suffix,
    required bool asDefault,
    int episodeIndex = 0,
  }) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase/api/library/videos/${_encodeVideoId(id)}/subtitle'
          '${episodeIndex > 0 ? '?episode=$episodeIndex' : ''}',
    );
    final int length = await file.length();
    req.headers.set('Content-Type', 'application/octet-stream');
    req.headers.set('Content-Length', '$length');
    setInterconnectHeader(
      req.headers,
      kSubtitleSuffixHeader,
      Uri.encodeComponent(suffix),
    );
    if (asDefault) {
      setInterconnectHeader(req.headers, kSubtitleDefaultHeader, '1');
    }
    await req.addStream(file.openRead());
    // 流式上传，不走 _sendBounded（BUG-1567 白名单，见 interconnect_request_timeout_test）。
    return await req.close();
  }

  /// [_liveLibraryCapabilities] 的缓存：按 host 基址分槽（后端是进程级单例，
  /// 换 host / 换链路就重探）。探测失败（网络 / 超时）不入缓存，下次再探。
  String? _subtitleDefaultCapabilityScope;
  Map<Object?, Object?>? _subtitleDefaultCapability;

  /// host 的 `/api/capabilities` 是否声明 `liveLibrary.videoSubtitleDefault == true`。
  /// 老 host 没有该字段（或整个端点 404）→ false。同一 host 基址只探一次。
  Future<bool> hostSupportsVideoSubtitleDefault() async =>
      (await _liveLibraryCapabilities())['videoSubtitleDefault'] == true;

  /// host `/api/capabilities` 的 `liveLibrary` 段（端点 404 / 没有该段 → 空表）。同一
  /// host 基址只探一次。
  Future<Map<Object?, Object?>> _liveLibraryCapabilities() async {
    await _ensureResolved();
    final String scope = _apiBase;
    final Map<Object?, Object?>? cached = _subtitleDefaultCapability;
    if (cached != null && _subtitleDefaultCapabilityScope == scope) {
      return cached;
    }
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/capabilities',
    );
    final HttpClientResponse res = await _sendBounded(req);
    Map<Object?, Object?> live = const <Object?, Object?>{};
    if (res.statusCode == 404 || res.statusCode == 405) {
      await res.drain<void>();
    } else {
      _ops!.checkStatus(res.statusCode, 'GET /api/capabilities');
      final Object? decoded = jsonDecode(await _readBodyBounded(res));
      final Object? section = decoded is Map ? decoded['liveLibrary'] : null;
      if (section is Map) live = Map<Object?, Object?>.of(section);
    }
    _subtitleDefaultCapabilityScope = scope;
    _subtitleDefaultCapability = live;
    return live;
  }

  // ── 画质档（弱网可用）────────────────────────────────────────────────────
  //
  // host 侧按档把视频转码成 HLS（不转码时仍是原文件 Range 直传，逐字节不变）。
  // 档位表与「自动」档判据在 `interconnect_video_quality.dart`。

  /// host 自报的「本机能不能转码」，由上一次 `/streamurl` 的响应带回。
  ///
  /// 老 host 没有这个字段 → 恒 false → 画质档不出现，行为与从前一致。移动端当 host
  /// 时它也是 false（那边没法 exec ffmpeg 子进程）。
  bool _hostTranscodeAvailable = false;

  /// host 是否自报支持转码（由上一次取流带回）。档位菜单据此显示/隐藏。
  bool get hostTranscodeAvailable => _hostTranscodeAvailable;

  @visibleForTesting
  set hostTranscodeAvailableForTesting(bool value) =>
      _hostTranscodeAvailable = value;

  /// 上一次 `/streamurl` 带回的源文件平均码率（bps）；老 host / 转不了码 / 蓝光
  /// 标题 / 探不出时长时为 null。「自动」档拿它和实测链路带宽比。
  int? _sourceBitrate;

  /// 当前这集源文件的平均码率（bps），菜单「原画」行的副标题用；未知为 null。
  int? get sourceBitrate => _sourceBitrate;

  int _qualityPresetIndex = kRemoteVideoQualityAuto;

  /// 「自动」档下当前实际在用的那一档（null = 还没定，按起点判据走；-1 = 原画直传）。
  ///
  /// 与 [_qualityPresetIndex] 分开：用户选的是「自动」这个**策略**，自适应换的是
  /// 策略下的**当前取值**。混成一个字段的话，自动降档会把用户的设置改成一个具体
  /// 档位——设置看起来自己会动，而且再也回不到自动。
  /// 仅在用户选「自动」（[kRemoteVideoQualityAuto]）时有意义。
  int? adaptiveQualityIndex;

  /// [adaptiveQualityIndex] 是对哪条链路上的哪一个源定下的
  /// （`<host 基址>#<视频 id>#<集>`，见 [_adaptiveScopeFor]）。
  ///
  /// 这个后端是**进程级单例**，而自适应档是「这条链路对这个源能跑多少」的观测结果，
  /// 不是用户设置：在外面降到 360p 后回家连局域网、或从 5 Mbps 的番剧换到 40 Mbps
  /// 的原盘，都必须按新的链路 / 新的源重新起步（[remoteVideoStreamUrls] 里的
  /// [_startAutoQuality]），否则会沿用一个与眼前无关的旧档。同一集里的自适应换档
  /// 不改 scope，换档重取流时沿用自适应定下的档。
  String? adaptiveQualityScope;

  /// 最近一次链路探测（按 host 基址），[kLinkSampleTtl] 内复用，省得每集起播都测。
  ({String base, int bitsPerSecond, DateTime at})? _linkSample;

  /// 链路探测结果的有效期。
  ///
  /// 短：同一个基址（DDNS 域名）在家和在外面指的是两条完全不同的链路，样本放久了
  /// 就会拿家里的带宽给外面的起播做决定。过期后下一集起播重测一次（≤ 1.5 秒）。
  static const Duration kLinkSampleTtl = Duration(minutes: 3);

  /// 判「这条连接在局域网里、不用测」的谓词。测试里换掉它，才能让回环上的真
  /// host 走带宽探测这条路。
  @visibleForTesting
  bool Function(String? hostUrl) privateNetworkHostJudge = isPrivateNetworkHost;

  /// 起点之后的兜底：[remoteVideoStreamUrls] 在「自动」档起播时已按链路定好起点；
  /// 还没定（host 转不了码，没有可选的）时退回字面量局域网判据，让自适应有个起点。
  void ensureAdaptiveQualityStart() {
    adaptiveQualityIndex ??= resolveAutoStartIndex();
  }

  @override
  List<MediaServerQualityPreset> get qualityPresets => _hostTranscodeAvailable
      ? kInterconnectQualityPresets
      : const <MediaServerQualityPreset>[];

  /// 互联的「自动」在外网会转码，所以单列「原画」：用户明确要原片就永不转码。
  @override
  bool get offersOriginalQuality => true;

  @override
  int get qualityPresetIndex => _qualityPresetIndex;

  @override
  set qualityPresetIndex(int index) => _qualityPresetIndex = index;

  /// 用户选的是不是「自动」（越界的旧偏好值也按自动处理）。
  bool get _isAutoQuality =>
      _qualityPresetIndex != kRemoteVideoQualityOriginal &&
      (_qualityPresetIndex < 0 ||
          _qualityPresetIndex >= kInterconnectQualityPresets.length);

  /// 当次取流要向 host 报的档。
  ///
  /// 四级：用户选「原画」> 用户显式选的档 > 自适应定下的档 > 起点判据
  /// （[resolveInterconnectAutoPreset]：局域网原画、走公网先压到中档）。
  @visibleForTesting
  MediaServerQualityPreset? effectiveQualityPreset({String? hostUrl}) {
    if (_qualityPresetIndex == kRemoteVideoQualityOriginal) return null;
    if (_qualityPresetIndex >= 0 &&
        _qualityPresetIndex < kInterconnectQualityPresets.length) {
      return kInterconnectQualityPresets[_qualityPresetIndex];
    }
    final int? adaptive = adaptiveQualityIndex;
    if (adaptive != null) {
      if (adaptive < 0) return null; // 自适应判定原画直传。
      if (adaptive < kInterconnectQualityPresets.length) {
        return kInterconnectQualityPresets[adaptive];
      }
    }
    return resolveInterconnectAutoPreset(hostUrl);
  }

  /// 「自动」档的字面量起点下标（-1 = 原画）：只看地址是不是局域网，不测带宽。
  int resolveAutoStartIndex({String? hostUrl}) {
    final MediaServerQualityPreset? preset = resolveInterconnectAutoPreset(
      hostUrl ?? _apiBaseOrNull,
    );
    if (preset == null) return -1;
    return kInterconnectQualityPresets.indexOf(preset);
  }

  /// 已解析的 host 基址（未连上时为 null，起点判据据此退回「当成公网」）。
  String? get _apiBaseOrNull => _ops?.baseUrl;

  String _adaptiveScopeFor(String id, int episodeIndex) =>
      '${_apiBaseOrNull ?? ''}#$id#$episodeIndex';

  /// 向 host 换取可直接播放的视频 stream URL。
  ///
  /// 返回的 [RemoteVideoStreamUrls.streamUrl] 已携带短时 token；播放器不需要
  /// Authorization 头。字幕 URL（若存在）仍是普通受 Basic 鉴权的 API URL，UI
  /// 可先用 [getRemoteVideoSubtitle] 下载到本地后交给现有字幕加载逻辑。
  ///
  /// 画质档以 `maxWidth` / `maxBitrate` 两个 query 参数上报；host 不认（老版本）
  /// 或不肯转（用户关了开关 / 跑不了 ffmpeg）时会照旧回直传 URL，client 无需分支。
  ///
  /// 「自动」档对一个新的源起播时先按链路定起点（[_startAutoQuality]）。
  ///
  /// 每次调用开一个**播放会话**（BUG-4461）：本次签的流票记在会话名下，页面丢掉
  /// 这次播放的流时（[releaseRemoteVideoPlayback]）一并释放。会话在入口**同步**登记，
  /// 不等任何 await——页面在换集 / 换档 / 退出边界上先同步发起释放、再起新的播放，
  /// 两者顺序与调用顺序一致。同一 [id] 的新会话顶替旧会话的登记但不释放旧票：旧会话若是另一个
  /// 仍在播的页面（例如在播放页之上打开同一视频的卡片回看），释放会掐断它的流；没人
  /// 停的旧票按 host 的 TTL 过期，与此前相同。
  @override
  Future<RemoteVideoStreamUrls> remoteVideoStreamUrls(
    String id, {
    int episodeIndex = 0,
  }) async {
    final _PlaybackTicketSession session = _PlaybackTicketSession();
    _playbackSessions[id] = session;
    await _ensureResolved();
    if (_isAutoQuality) {
      final String scope = _adaptiveScopeFor(id, episodeIndex);
      if (adaptiveQualityIndex == null || adaptiveQualityScope != scope) {
        return _startAutoQuality(
          id,
          episodeIndex: episodeIndex,
          scope: scope,
          session: session,
        );
      }
    }
    return _fetchPlaybackStreamUrls(
      session,
      id,
      episodeIndex: episodeIndex,
      preset: effectiveQualityPreset(hostUrl: _apiBase),
    );
  }

  /// 各视频 id 当前的播放会话（BUG-4461）。只在进程内存，不持久化。
  final Map<String, _PlaybackTicketSession> _playbackSessions =
      <String, _PlaybackTicketSession>{};

  /// 页面丢掉这次播放的流（退出 / 换集 / 换档前）：释放这次播放签的流票，host 立刻
  /// 停掉它们排队与在跑的转码（BUG-4461）。老 host 不回 ticket，这里没有可释放的，
  /// 什么也不发。自然播完不走这里（页面仍可回拖 / 重看），见 [RemoteVideoPlaybackRelease]。
  ///
  /// 会话同步摘下并标记为已释放（之后才签回来的票由 [_fetchPlaybackStreamUrls] 收到
  /// 即释放）；各票的 `/streamrelease` 并发发出，不串行排队——调用方本就不等它。
  @override
  Future<void> releaseRemoteVideoPlayback(String id) {
    final _PlaybackTicketSession? session = _playbackSessions.remove(id);
    if (session == null) return Future<void>.value();
    session.released = true;
    final List<({String base, String ticket})> tickets =
        List<({String base, String ticket})>.of(session.tickets);
    session.tickets.clear();
    return Future.wait<void>(<Future<void>>[
      for (final ({String base, String ticket}) t in tickets)
        _releaseVideoTicket(id, t),
    ]);
  }

  /// 向签发 [t] 的那个 host 基址发 `/streamrelease`。尽力清理：失败只记日志，
  /// host 的 TTL 兜底，不影响离开 / 换集。
  Future<void> _releaseVideoTicket(
    String id,
    ({String base, String ticket}) t,
  ) async {
    final WebDavOps? ops = _ops;
    if (ops == null) return;
    try {
      final HttpClientRequest req = await ops.buildRequest(
        'POST',
        '${t.base}/api/library/videos/${_encodeVideoId(id)}/streamrelease'
            '?ticket=${Uri.encodeQueryComponent(t.ticket)}',
      );
      final HttpClientResponse res = await _sendBounded(req);
      await res.drain<void>();
      if (res.statusCode >= 300) {
        debugPrint('[InterconnectVideo] stream release HTTP ${res.statusCode}');
      }
    } on Object catch (e) {
      debugPrint('[InterconnectVideo] stream release failed: $e');
    }
  }

  /// 为播放会话 [session] 取流并记下流票。会话已在途中被停掉时，这张票收到即释放
  /// （调用方的这次载入已作废），URL 照常返回。
  Future<RemoteVideoStreamUrls> _fetchPlaybackStreamUrls(
    _PlaybackTicketSession session,
    String id, {
    int episodeIndex = 0,
    required MediaServerQualityPreset? preset,
  }) async {
    final String base = _apiBase;
    final ({RemoteVideoStreamUrls urls, String? ticket}) result =
        await _fetchVideoStreamTicket(
          id,
          episodeIndex: episodeIndex,
          preset: preset,
        );
    final String? ticket = result.ticket;
    if (ticket != null) {
      final ({String base, String ticket}) entry = (base: base, ticket: ticket);
      if (session.released) {
        await _releaseVideoTicket(id, entry);
      } else {
        session.tickets.add(entry);
      }
    }
    return result.urls;
  }

  /// 「自动」档对 [scope] 这个源的起点（反馈 uaBRMzK_WM：内网应能看 BD 满码率）。
  ///
  /// 旧判据只看地址字面量：经 DDNS 域名、公网 IPv6、端口映射连回家里的 host，
  /// 字面上都不是私网地址，一律被当成公网压到 720p 2 Mbps，自适应上限又只到
  /// 8 Mbps——在家也永远看不到原片。现在：
  /// 1. 字面量局域网 → 原画，不测；
  /// 2. 否则先签一张**原画直传**的票（host 顺带报源码率），用它测一次链路吞吐
  ///    （[_linkBitsPerSecondFor]）；
  /// 3. [resolveInterconnectAutoStartIndex] 按「带宽对源码率」定起点：撑得住原片就
  ///    直接返回这张原画票（不多一次往返），撑不住才按选中的档再签一张转码票。
  ///
  /// host 转不了码时没有可选的：原画票原样返回、不定档（菜单不出现，自适应不跑）。
  Future<RemoteVideoStreamUrls> _startAutoQuality(
    String id, {
    required int episodeIndex,
    required String scope,
    required _PlaybackTicketSession session,
  }) async {
    final String base = _apiBase;
    if (privateNetworkHostJudge(base)) {
      adaptiveQualityIndex = -1;
      adaptiveQualityScope = scope;
      return _fetchPlaybackStreamUrls(
        session,
        id,
        episodeIndex: episodeIndex,
        preset: null,
      );
    }
    // 测链路用的原画票也记进会话：撑得住原片时它就是播放流本身。
    final RemoteVideoStreamUrls original = await _fetchPlaybackStreamUrls(
      session,
      id,
      episodeIndex: episodeIndex,
      preset: null,
    );
    if (!_hostTranscodeAvailable) {
      adaptiveQualityIndex = null;
      adaptiveQualityScope = null;
      return original;
    }
    final int? sourceBitrate = _sourceBitrate;
    // 蓝光标题直传是一张 EDL 段表，没有单一的可测 URL；按未测处理。
    final int? link = original.discTitle != null
        ? null
        : await _linkBitsPerSecondFor(base, original.streamUrl);
    final int start = resolveInterconnectAutoStartIndex(
      privateNetworkHost: false,
      linkBitsPerSecond: link,
      sourceBitrate: sourceBitrate,
    );
    debugPrint(
      '[InterconnectQuality] auto start=$start link=$link '
      'source=$sourceBitrate scope=$scope',
    );
    adaptiveQualityIndex = start;
    adaptiveQualityScope = scope;
    if (start < 0) return original;
    return _fetchPlaybackStreamUrls(
      session,
      id,
      episodeIndex: episodeIndex,
      preset: kInterconnectQualityPresets[start],
    );
  }

  /// [base] 这条链路的吞吐（bps）：[kLinkSampleTtl] 内的样本直接用，否则对
  /// [streamUrl] 测一次。测不成返回 null（调用方退回保守起点）。
  Future<int?> _linkBitsPerSecondFor(String base, String streamUrl) async {
    final ({String base, int bitsPerSecond, DateTime at})? cached = _linkSample;
    if (cached != null &&
        cached.base == base &&
        DateTime.now().difference(cached.at) < kLinkSampleTtl) {
      return cached.bitsPerSecond;
    }
    final int? measured = await _probeLinkBitsPerSecond(streamUrl);
    if (measured != null) {
      _linkSample = (base: base, bitsPerSecond: measured, at: DateTime.now());
    }
    return measured;
  }

  /// 对原画直传地址发一个有界 Range 请求，从首字节起计时读到
  /// [kInterconnectLinkProbeMaxBytes] 或 [kInterconnectLinkProbeWindow] 为止，按
  /// [interconnectLinkBitsPerSecond] 折算吞吐。
  ///
  /// 首个数据块只用来起表、不计入字节：它的传输时间落在计时之外，算进去会把小样本
  /// 的吞吐算高。测量失败（超时 / 非 2xx / 连接断开）是「不知道」而不是错误：记一行
  /// 日志、返回 null，起点退回保守档，播放照常。
  Future<int?> _probeLinkBitsPerSecond(String streamUrl) async {
    final Uri? uri = Uri.tryParse(streamUrl);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return null;
    }
    try {
      final HttpClientRequest req = await _ops!.buildRequest('GET', streamUrl);
      req.headers.set(
        HttpHeaders.rangeHeader,
        'bytes=0-${kInterconnectLinkProbeMaxBytes - 1}',
      );
      final HttpClientResponse res = await _sendBounded(req);
      if (res.statusCode != HttpStatus.ok &&
          res.statusCode != HttpStatus.partialContent) {
        await res.drain<void>();
        debugPrint('[InterconnectQuality] link probe HTTP ${res.statusCode}');
        return null;
      }
      final Stopwatch watch = Stopwatch();
      int bytes = 0;
      int total = 0;
      bool reachedEnd = true;
      await for (final List<int> chunk in res.timeout(
        kInterconnectLinkProbeWindow * 2,
      )) {
        total += chunk.length;
        if (!watch.isRunning) {
          watch.start();
        } else {
          bytes += chunk.length;
        }
        if (total >= kInterconnectLinkProbeMaxBytes ||
            watch.elapsed >= kInterconnectLinkProbeWindow) {
          reachedEnd = false;
          break;
        }
      }
      return interconnectLinkBitsPerSecond(
        bytes: bytes,
        elapsed: watch.elapsed,
        reachedEnd: reachedEnd,
      );
    } on Object catch (e) {
      debugPrint('[InterconnectQuality] link probe failed: $e');
      return null;
    }
  }

  /// 向 host 签发 stream URL；[preset] 为 null = 不报画质档，host 回原文件直传。
  /// 下载入库恒走 null（画质档是**播放**的弱网策略，下载要的是原片，见
  /// [downloadRemoteVideo]）。
  ///
  /// 不记流票（BUG-4461）：下载不是播放会话，播放停止不该作废下载正在用的票。
  Future<RemoteVideoStreamUrls> _fetchVideoStreamUrls(
    String id, {
    int episodeIndex = 0,
    required MediaServerQualityPreset? preset,
  }) async => (await _fetchVideoStreamTicket(
    id,
    episodeIndex: episodeIndex,
    preset: preset,
  )).urls;

  /// [_fetchVideoStreamUrls] 连同 host 回的流票（`ticket`，老 host 不回 → null）。
  Future<({RemoteVideoStreamUrls urls, String? ticket})>
  _fetchVideoStreamTicket(
    String id, {
    int episodeIndex = 0,
    required MediaServerQualityPreset? preset,
  }) async {
    await _ensureResolved();
    final String encodedId = _encodeVideoId(id);
    final Map<String, String> params = <String, String>{
      if (episodeIndex > 0) 'episode': '$episodeIndex',
      if (preset != null) ...<String, String>{
        'maxWidth': '${preset.maxWidth}',
        'maxBitrate': '${preset.maxBitrate}',
      },
    };
    final String query = params.isEmpty
        ? ''
        : '?${params.entries.map((MapEntry<String, String> e) => '${e.key}=${e.value}').join('&')}';
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/library/videos/$encodedId/streamurl$query',
    );
    final HttpClientResponse res = await _sendBounded(req);
    _ops!.checkStatus(res.statusCode, 'GET /api/library/videos/$id/streamurl');
    final String body = await _readBodyBounded(res);
    final Map<String, dynamic> json = jsonDecode(body) as Map<String, dynamic>;
    _hostTranscodeAvailable = json['transcodeAvailable'] == true;
    final Object? bitrate = json['sourceBitrate'];
    _sourceBitrate = bitrate is int && bitrate > 0 ? bitrate : null;
    final Object? ticket = json['ticket'];
    return (
      urls: RemoteVideoStreamUrls.fromJson(json),
      ticket: ticket is String && ticket.isNotEmpty ? ticket : null,
    );
  }

  /// host 对整份原文件算 SHA-256：几 GB 的片子要几秒到几十秒（host 侧按文件状态缓存，
  /// 同一文件只算一次），等响应头不能套普通端点的 [requestTimeout]。
  static const Duration _videoFingerprintTimeout = Duration(minutes: 5);

  /// GET `/api/library/videos/<id>/fingerprint`（拍板台 IFCPPprIpT）。404（老 host
  /// 无此端点）→ null；`wait: false` 时 host 回 [kVideoFingerprintPendingStatus]
  /// （还没算好、已在后台开算，拍板台 left3657）→ null；老 host 不认 `wait=0`，照旧
  /// 算完再答。新 host 担保不了字节（[kVideoFingerprintUnavailableStatus]）或
  /// 回的不是 64 位小写 hex → 抛 [RemoteVideoFingerprintUnavailable]，不把不可担保的
  /// 值写进卡片、也不让回跳当老 host 放行（BUG-4782）。
  @override
  Future<String?> fetchRemoteVideoFingerprint(
    String id, {
    int episodeIndex = 0,
    bool wait = true,
  }) async {
    await _ensureResolved();
    final List<String> params = <String>[
      if (episodeIndex > 0) 'episode=$episodeIndex',
      if (!wait) '$kVideoFingerprintWaitQueryParam=0',
    ];
    final String query = params.isEmpty ? '' : '?${params.join('&')}';
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/library/videos/${_encodeVideoId(id)}/fingerprint$query',
    );
    final HttpClientResponse res = await _sendBounded(
      req,
      timeout: _videoFingerprintTimeout,
    );
    if (res.statusCode == 404 ||
        (!wait && res.statusCode == kVideoFingerprintPendingStatus)) {
      await res.drain<void>();
      return null;
    }
    if (res.statusCode == kVideoFingerprintUnavailableStatus) {
      final Object? reason = _tryDecodeJson(await _readBodyBounded(res));
      throw RemoteVideoFingerprintUnavailable(
        id,
        reason is Map && reason['reason'] is String
            ? reason['reason'] as String
            : 'unknown',
      );
    }
    _ops!.checkStatus(
      res.statusCode,
      'GET /api/library/videos/$id/fingerprint',
    );
    final Object? decoded = _tryDecodeJson(await _readBodyBounded(res));
    final Object? value = decoded is Map ? decoded['fingerprint'] : null;
    if (value is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(value)) {
      return value;
    }
    throw RemoteVideoFingerprintUnavailable(id, 'malformed');
  }

  /// 指纹端点的响应体解析：不是 JSON 时返回 null（由调用方按「担保不了」处理）。
  static Object? _tryDecodeJson(String body) {
    try {
      return jsonDecode(body);
    } on FormatException {
      return null;
    }
  }

  /// media_kit 兼容接口：当前协议走 token URL，因此无需额外 HTTP headers。
  Map<String, String> remoteVideoAuthHeaders() => const <String, String>{};

  /// 下载对端视频外挂字幕到 [dest]。
  @override
  Future<void> getRemoteVideoSubtitle(
    String id,
    File dest, {
    int? embeddedStreamIndex,
    int episodeIndex = 0,
    void Function(double progress)? onProgress,
  }) async {
    await _ensureResolved();
    final Map<String, String> query = <String, String>{
      if (embeddedStreamIndex != null)
        'embeddedStreamIndex': '$embeddedStreamIndex',
      if (episodeIndex > 0) 'episode': '$episodeIndex',
    };
    final Uri uri = Uri.parse(
      '$_apiBase/api/library/videos/${_encodeVideoId(id)}/subtitle',
    ).replace(queryParameters: query.isEmpty ? null : query);
    await downloadContentFile(
      fileId: uri.toString(),
      destination: dest,
      onProgress: syncTransferFractionOnly(onProgress),
    );
  }

  /// 下载 host 上这一集名为 [fileName] 的外挂字幕（`GET .../subtitle?sidecar=`，
  /// 反馈 -CaVsioFhG）。[fileName] 来自 `/streamurl` 的 `sidecarSubtitles`——只有
  /// 下发了这份列表的 host 认得这个参数（老 host 会忽略它回默认字幕，所以调用方
  /// 只对列表里的条目调用）。
  @override
  Future<void> getRemoteVideoSidecarSubtitle(
    String id,
    File dest, {
    required String fileName,
    int episodeIndex = 0,
    void Function(double progress)? onProgress,
  }) async {
    await _ensureResolved();
    final Uri uri =
        Uri.parse(
          '$_apiBase/api/library/videos/${_encodeVideoId(id)}/subtitle',
        ).replace(
          queryParameters: <String, String>{
            kVideoSidecarSubtitleQueryParam: fileName,
            if (episodeIndex > 0) 'episode': '$episodeIndex',
          },
        );
    await downloadContentFile(
      fileId: uri.toString(),
      destination: dest,
      onProgress: syncTransferFractionOnly(onProgress),
    );
  }

  /// 下载 host 抽好的图形字幕整轨（`GET .../graphicsubtitle`）到 [dest]。
  ///
  /// host 要先在本机整片读一遍抽轨（之后命中它的缓存），首字节可能要等几十秒——走
  /// [downloadContentFile] 的打包型首字节余量（[packageFirstByteTimeout]）。老 host 无
  /// 该端点 → 404、没接入抽取 → 404 `not_available`（更早的 host 回 501）、编码不支持 → 415，一律抛错由调用方退回边播边记。
  @override
  Future<void> getRemoteVideoGraphicSubtitleTrack(
    String id,
    File dest, {
    required int embeddedStreamIndex,
    int episodeIndex = 0,
  }) => _downloadGraphicSubtitlePart(
    id,
    dest,
    embeddedStreamIndex: embeddedStreamIndex,
    episodeIndex: episodeIndex,
    header: false,
  );

  /// 同一条轨的轨头（`?part=header`，VobSub 调色板 / DVB 页号等 extradata）。
  @override
  Future<void> getRemoteVideoGraphicSubtitleTrackHeader(
    String id,
    File dest, {
    required int embeddedStreamIndex,
    int episodeIndex = 0,
  }) => _downloadGraphicSubtitlePart(
    id,
    dest,
    embeddedStreamIndex: embeddedStreamIndex,
    episodeIndex: episodeIndex,
    header: true,
  );

  Future<void> _downloadGraphicSubtitlePart(
    String id,
    File dest, {
    required int embeddedStreamIndex,
    required int episodeIndex,
    required bool header,
  }) async {
    await _ensureResolved();
    final Uri uri =
        Uri.parse(
          '$_apiBase/api/library/videos/${_encodeVideoId(id)}/graphicsubtitle',
        ).replace(
          queryParameters: <String, String>{
            'embeddedStreamIndex': '$embeddedStreamIndex',
            if (episodeIndex > 0) 'episode': '$episodeIndex',
            if (header) 'part': 'header',
          },
        );
    await downloadContentFile(fileId: uri.toString(), destination: dest);
  }

  /// BUG-1004：请求 host 在其**本地**裁出视频 [id] 的 `[startMs,endMs)` 段音频（mining 句子
  /// 音频），经已鉴权/钉扎的 [downloadContentFile] 通道落到 [dest]。host 用本地文件裁、不经
  /// 网络/TLS，从根上绕开「移动端 client ffmpeg 打不开 host 自签 https / token 流」的整类失败
  /// （BUG-891 残余缺口）。[audioChannels]/[audioBitrate] 对齐制卡压缩档，使 host 裁出的片段与
  /// 本地路径同规格；[audioStreamIndex]/[audioStreamCount] 选多音轨视频里用户当前听的轨。
  ///
  /// 老 host 无 `clipaudio` 端点 → 该子路径 GET 落 host 兜底 → 404 → [downloadContentFile]
  /// 抛可重试 `SyncBackendError`；调用方 catch 后回退直连 ffmpeg 抽取（Never break userspace）。
  ///
  /// [discTitle]（远端原盘会话）：[id] 那一行所在蓝光盘上的另一条 title（相对盘根，
  /// `BDMV/PLAYLIST/<名>.mpls`），不与 [episodeIndex] 同给。要 host 声明
  /// `liveLibrary.videoClipAudioDiscTitle`：老 host 不认 `discTitle`，会照 [id] 那一行裁出
  /// 另一条 title 的音频，所以不支持时抛 [RemoteDiscTitleAudioUnsupported]、不发请求。
  /// [discTitle] 是多角度 title 的角度成员路径（`00001.a2.mpls`）时还要 host 声明
  /// `liveLibrary.videoClipAudioDiscTitleAngle`，否则同样抛、不发请求；DVD title
  /// （`VIDEO_TS/TITLE_nn.dvdtitle`）要 `liveLibrary.videoClipAudioDiscTitleDvd`，它的角度
  /// 成员路径（`TITLE_nn.aK.dvdtitle`）再要 `liveLibrary.videoClipAudioDiscTitleDvdAngle`。
  Future<void> getRemoteVideoAudioClip(
    String id,
    File dest, {
    required int startMs,
    required int endMs,
    int episodeIndex = 0,
    String? discTitle,
    int? audioStreamIndex,
    int? audioStreamCount,
    int audioChannels = 1,
    String audioBitrate = '64k',
    void Function(double progress)? onProgress,
  }) async {
    await _ensureResolved();
    if (discTitle != null) {
      if (episodeIndex > 0) {
        throw ArgumentError('episodeIndex and discTitle are exclusive');
      }
      if (!await hostSupportsDiscTitleAudio() ||
          (parseBlurayAnglePath(discTitle) != null &&
              !await hostSupportsDiscTitleAngleAudio()) ||
          (isDvdTitlePath(discTitle) &&
              !await hostSupportsDiscTitleDvdAudio()) ||
          (parseDvdTitleAnglePath(discTitle) != null &&
              !await hostSupportsDiscTitleDvdAngleAudio())) {
        throw const RemoteDiscTitleAudioUnsupported();
      }
    }
    final Map<String, String> query = <String, String>{
      'startMs': '$startMs',
      'endMs': '$endMs',
      if (episodeIndex > 0) 'episode': '$episodeIndex',
      'discTitle': ?discTitle,
      if (audioStreamIndex != null) 'audioStreamIndex': '$audioStreamIndex',
      if (audioStreamCount != null) 'audioStreamCount': '$audioStreamCount',
      'ac': '$audioChannels',
      'bitrate': audioBitrate,
    };
    final Uri uri = Uri.parse(
      '$_apiBase/api/library/videos/${_encodeVideoId(id)}/clipaudio',
    ).replace(queryParameters: query);
    await downloadContentFile(
      fileId: uri.toString(),
      destination: dest,
      onProgress: syncTransferFractionOnly(onProgress),
    );
  }

  /// host 是否声明 `liveLibrary.videoClipAudioDiscTitle`（`clipaudio?discTitle=`，远端原盘
  /// 会话按盘 + title 裁音频）。与默认字幕上传共用同一份按 host 缓存的能力表。
  Future<bool> hostSupportsDiscTitleAudio() async =>
      (await _liveLibraryCapabilities())[kVideoClipAudioDiscTitleCapability] ==
      true;

  /// host 是否声明 `liveLibrary.videoClipAudioDiscTitleDvd`（`clipaudio?discTitle=` 认
  /// DVD title `VIDEO_TS/TITLE_nn.dvdtitle`，经 `dvdvideo` demuxer 按 title 裁）。
  Future<bool> hostSupportsDiscTitleDvdAudio() async =>
      (await _liveLibraryCapabilities())[kVideoClipAudioDiscTitleDvdCapability] ==
      true;

  /// host 是否声明 `liveLibrary.videoClipAudioDiscTitleAngle`（`clipaudio?discTitle=` 认
  /// 多角度 title 的角度成员路径，按会话里正在播的角度裁）。
  Future<bool> hostSupportsDiscTitleAngleAudio() async =>
      (await _liveLibraryCapabilities())[kVideoClipAudioDiscTitleAngleCapability] ==
      true;

  /// host 是否声明 `liveLibrary.videoClipAudioDiscTitleDvdAngle`（`clipaudio?discTitle=`
  /// 认 DVD 多角度 title 的角度成员路径 `TITLE_nn.aK.dvdtitle`，按会话里正在播的角度裁）。
  Future<bool> hostSupportsDiscTitleDvdAngleAudio() async =>
      (await _liveLibraryCapabilities())[kVideoClipAudioDiscTitleDvdAngleCapability] ==
      true;

  String? _clipExportCapabilityScope;
  bool? _clipExportCapability;

  /// host 的 `/api/capabilities` 是否声明 `liveLibrary.videoClipExport`（反馈
  /// 6nBmSBj_2W）。同一 host 基址只探一次；探测失败（网络）抛错、不入缓存。
  Future<bool> hostSupportsVideoClipExport() async {
    await _ensureResolved();
    final String scope = _apiBase;
    final bool? cached = _clipExportCapability;
    if (cached != null && _clipExportCapabilityScope == scope) return cached;
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/capabilities',
    );
    final HttpClientResponse res = await _sendBounded(req);
    bool supported = false;
    if (res.statusCode == 404 || res.statusCode == 405) {
      await res.drain<void>();
    } else {
      _ops!.checkStatus(res.statusCode, 'GET /api/capabilities');
      final Object? decoded = jsonDecode(await _readBodyBounded(res));
      final Object? live = decoded is Map ? decoded['liveLibrary'] : null;
      supported = live is Map && live[kVideoClipExportCapability] == true;
    }
    _clipExportCapabilityScope = scope;
    _clipExportCapability = supported;
    return supported;
  }

  /// 反馈 6nBmSBj_2W：请 host 在其**本地**把视频 [id] 的 `[startMs,endMs)` 逐帧精确
  /// 裁成无字幕 mp4，经已鉴权 / 钉扎的 [downloadContentFile] 通道落到 [dest]。字幕由
  /// 调用方拿屏幕上那份 cue 在本机烧录（见 `VideoClipExportHost`）。
  ///
  /// 先看能力位：老 host 没有 `clipvideo` 端点 → 抛 [RemoteVideoClipUnsupported]，
  /// 调用方据此提示「对端版本过低」；不先探就请求的话，老 host 的 404 与「这一集在
  /// host 上没有本地文件」的 404 分不开。
  Future<void> getRemoteVideoClip(
    String id,
    File dest, {
    required int startMs,
    required int endMs,
    int episodeIndex = 0,
    int? audioStreamIndex,
    int? audioStreamCount,
    void Function(double progress)? onProgress,
  }) async {
    if (!await hostSupportsVideoClipExport()) {
      throw const RemoteVideoClipUnsupported();
    }
    final Map<String, String> query = <String, String>{
      'startMs': '$startMs',
      'endMs': '$endMs',
      if (episodeIndex > 0) 'episode': '$episodeIndex',
      if (audioStreamIndex != null) 'audioStreamIndex': '$audioStreamIndex',
      if (audioStreamCount != null) 'audioStreamCount': '$audioStreamCount',
    };
    final Uri uri = Uri.parse(
      '$_apiBase/api/library/videos/${_encodeVideoId(id)}/clipvideo',
    ).replace(queryParameters: query);
    await downloadContentFile(
      fileId: uri.toString(),
      destination: dest,
      onProgress: syncTransferFractionOnly(onProgress),
    );
  }

  /// 整段下载对端视频到 [dest]（用于 UI 的「下载到本机」）。
  ///
  /// 下载走 host 签发的 token stream URL，避免依赖播放器/header 兼容性。
  ///
  /// * **恒取原片**：不带播放用的画质档（公网默认会压到中档，host 于是回 HLS
  ///   playlist，旧实现把那张 `.m3u8` 当 `.mp4` 存下来）。host 仍回了非原始容器的
  ///   流（`streamIsOriginalContainer == false`）就直接报错，绝不落盘。
  /// * **安全续传**：`.part` + `.part.etag` 侧车，续传带 `If-Range`；host 上文件被
  ///   替换（ETag 变了）时 host 回 200，旧 part 丢弃从 0 重写，不会拼坏
  ///   （[downloadWithResumeSidecar]）。没有验证器的旧 `.part` 不续。
  /// * **取消**：[cancelSignal] 完成即强关本次专用的 HttpClient 打断传输，抛
  ///   [RemoteDownloadCancelled]；`.part` 与侧车保留，下次同一 [dest] 从断点续上。
  @override
  Future<void> downloadRemoteVideo(
    String id,
    File dest, {
    void Function(double progress)? onProgress,
    void Function(int received, int? total)? onBytes,
    Future<void>? cancelSignal,
  }) async {
    bool cancelled = false;
    HttpClient? client;
    // 内部取消信号：外部信号完成（不论成败）即触发。
    final Completer<void> cancel = Completer<void>();
    if (cancelSignal != null) {
      unawaited(
        cancelSignal.then((_) {}, onError: (Object _) {}).then((_) {
          cancelled = true;
          if (!cancel.isCompleted) cancel.complete();
          client?.close(force: true);
        }),
      );
    }
    final RemoteVideoStreamUrls urls = await _fetchVideoStreamUrls(
      id,
      preset: null,
    );
    if (!urls.streamIsOriginalContainer) {
      throw SyncBackendError(
        'host returned a transcoded stream for download of $id; '
        'refusing to save it as the original video',
      );
    }
    // 蓝光标题是多段 m2ts 拼起来的播放列表，没有「一个原文件」可存；[streamUrl]
    // 是 `edl://` 段表。只能远端播放，不能整段下载。
    if (urls.discTitle != null) {
      throw SyncBackendError(
        'remote video $id is a Blu-ray title; it can be streamed but not '
        'downloaded as a single file',
      );
    }
    if (cancelled) throw const RemoteDownloadCancelled();
    // TODO-961 M1: https 端点（_activeFingerprint 非空）走 pinned client；明文 http
    // 用裸 client（行为零变化）。stream token URL 自带鉴权，无需额外头。每次下载
    // 独占一个 client，取消时强关它即可打断在途连接，不波及其它请求。
    final String? fp = _activeFingerprint;
    final HttpClient activeClient = fp != null && fp.isNotEmpty
        ? createPinnedHttpClient(expectedFingerprint: fp)
        : HttpClient();
    client = activeClient;
    try {
      // 根因修复（TODO-819）：Range + 同目录 .part + 中断保留 part 可续传。LAN 单源
      // 不分片（单连接 Range 已足够，避免共享出口限流）。
      await downloadWithResumeSidecar(
        url: urls.streamUrl,
        destination: dest,
        open: (Uri uri, Map<String, String> headers) async {
          final ResumableDownloadResponse res = await _openResumableRequest(
            activeClient,
            uri,
            headers,
          );
          if (cancelSignal == null) return res;
          return ResumableDownloadResponse(
            statusCode: res.statusCode,
            headers: res.headers,
            stream: _cancellableBody(res.stream, cancel.future),
          );
        },
        // 稳定视频文件首字节快（videoFirstByteTimeout）。
        firstByteTimeout: videoFirstByteTimeout,
        stallTimeout: downloadStallTimeout,
        requireValidatorToResume: true,
        // 取消靠强关本次专用 client 实现；在调用内接续会撞上已关的 client，
        // 视频下载的接续交给下载管理器的下一次尝试（同一 dest 的 .part 照样续上）。
        resumeInCall: false,
        onProgress: (int received, int? total) {
          if (cancelled) return;
          onBytes?.call(received, total);
          if (total != null && total > 0) {
            onProgress?.call(received / total);
          }
        },
      );
    } catch (_) {
      // 取消靠强关连接实现，打断点抛出的是连接层异常；统一翻成取消语义。
      if (cancelled) throw const RemoteDownloadCancelled();
      rethrow;
    } finally {
      activeClient.close(force: true);
    }
  }

  /// 给响应体套一层取消闸：[cancel] 完成时停止转发并以 [RemoteDownloadCancelled]
  /// 出错收尾。不依赖「强关 HttpClient 后响应流是报错还是静默 done」这一实现细节——
  /// 静默 done 会让 [ResumableDownloader] 把截断的 part 当完整文件提升。
  static Stream<List<int>> _cancellableBody(
    Stream<List<int>> body,
    Future<void> cancel,
  ) {
    StreamSubscription<List<int>>? sub;
    late final StreamController<List<int>> controller;
    controller = StreamController<List<int>>(
      onListen: () {
        sub = body.listen(
          controller.add,
          onError: controller.addError,
          onDone: controller.close,
        );
        unawaited(
          cancel.then((_) {
            if (controller.isClosed) return;
            unawaited(sub?.cancel());
            controller.addError(const RemoteDownloadCancelled());
            unawaited(controller.close());
          }),
        );
      },
      onPause: () => sub?.pause(),
      onResume: () => sub?.resume(),
      onCancel: () => sub?.cancel(),
    );
    return controller.stream;
  }

  // ── 远端原盘（第二期）：只读盘目录共享 ──────────────────────────────────

  String? _discShareCapabilityScope;
  bool? _discShareCapability;

  /// host 的 `/api/capabilities` 是否声明 `liveLibrary.discShareV1`。同一 host 基址
  /// 只探一次；探测失败（网络）抛错、不入缓存。
  @override
  Future<bool> hostSupportsDiscShare() async {
    await _ensureResolved();
    final String scope = _apiBase;
    final bool? cached = _discShareCapability;
    if (cached != null && _discShareCapabilityScope == scope) return cached;
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/capabilities',
    );
    final HttpClientResponse res = await _sendBounded(req);
    bool supported = false;
    if (res.statusCode == 404 || res.statusCode == 405) {
      await res.drain<void>();
    } else {
      _ops!.checkStatus(res.statusCode, 'GET /api/capabilities');
      final Object? decoded = jsonDecode(await _readBodyBounded(res));
      final Object? live = decoded is Map ? decoded['liveLibrary'] : null;
      supported = live is Map && live['discShareV1'] == true;
    }
    _discShareCapabilityScope = scope;
    _discShareCapability = supported;
    return supported;
  }

  /// 签发盘目录共享会话（`GET /api/library/videos/<id>/disc`）。老 host 404 →
  /// [RemoteDiscShareUnsupported]（先看能力位，免得把「不是原盘」误判成老 host）。
  @override
  Future<RemoteDiscShare> openRemoteDiscShare(String videoId) async {
    if (!await hostSupportsDiscShare()) {
      throw const RemoteDiscShareUnsupported();
    }
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/library/videos/${_encodeVideoId(videoId)}/disc',
    );
    final HttpClientResponse res = await _sendBounded(req);
    _ops!.checkStatus(res.statusCode, 'GET /api/library/videos/$videoId/disc');
    final RemoteDiscShare? share = RemoteDiscShare.fromJson(
      jsonDecode(await _readBodyBounded(res)),
    );
    if (share == null) {
      throw SyncBackendError(
        'host returned an invalid disc share for $videoId',
      );
    }
    // https 会话根（自签证书）要让本地中继按配对指纹升回 https：与 API 通道同一
    // 处登记（native 播放器只看到经 [nativePlaybackUri] 降级的 loopback 明文）。
    final String? fp = _activeFingerprint;
    if (share.baseUrl.isScheme('https') && fp != null && fp.isNotEmpty) {
      registerPinnedNativeOrigin(
        host: share.baseUrl.host,
        port: share.baseUrl.port,
        fingerprintSha256: fp,
      );
    }
    return share;
  }

  @override
  Future<Uint8List?> readRemoteDiscFile(
    RemoteDiscShare share,
    String relativePath,
    int maxBytes,
  ) async {
    final DiscShareFile? file = share.manifest.fileAt(relativePath);
    if (file == null || file.size > maxBytes) return null;
    final String? fp = _activeFingerprint;
    final HttpClient client =
        share.baseUrl.isScheme('https') && fp != null && fp.isNotEmpty
        ? createPinnedHttpClient(expectedFingerprint: fp)
        : HttpClient();
    try {
      final HttpClientRequest req = await client
          .getUrl(share.fileUrl(relativePath))
          .timeout(requestTimeout);
      final HttpClientResponse res = await _sendBounded(req);
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        return null;
      }
      final BytesBuilder bytes = BytesBuilder(copy: false);
      await for (final List<int> chunk in res.timeout(requestTimeout)) {
        bytes.add(chunk);
        if (bytes.length > maxBytes) return null;
      }
      return bytes.takeBytes();
    } finally {
      client.close(force: true);
    }
  }

  /// 整盘下载的单文件原语：与 [downloadRemoteVideo] 同一套续传（`.part` + 验证器
  /// 侧车、host 换了文件就从头下）、同一套钉扎与取消。
  @override
  Future<void> downloadRemoteDiscFile(
    RemoteDiscShare share,
    DiscShareFile file,
    File dest, {
    void Function(int received, int? total)? onBytes,
    Future<void>? cancelSignal,
  }) async {
    bool cancelled = false;
    HttpClient? client;
    final Completer<void> cancel = Completer<void>();
    if (cancelSignal != null) {
      unawaited(
        cancelSignal.then((_) {}, onError: (Object _) {}).then((_) {
          cancelled = true;
          if (!cancel.isCompleted) cancel.complete();
          client?.close(force: true);
        }),
      );
    }
    if (cancelled) throw const RemoteDownloadCancelled();
    final String? fp = _activeFingerprint;
    final HttpClient activeClient =
        share.baseUrl.isScheme('https') && fp != null && fp.isNotEmpty
        ? createPinnedHttpClient(expectedFingerprint: fp)
        : HttpClient();
    client = activeClient;
    try {
      await downloadWithResumeSidecar(
        url: share.fileUrl(file.path).toString(),
        destination: dest,
        open: (Uri uri, Map<String, String> headers) async {
          final ResumableDownloadResponse res = await _openResumableRequest(
            activeClient,
            uri,
            headers,
          );
          if (cancelSignal == null) return res;
          return ResumableDownloadResponse(
            statusCode: res.statusCode,
            headers: res.headers,
            stream: _cancellableBody(res.stream, cancel.future),
          );
        },
        firstByteTimeout: videoFirstByteTimeout,
        stallTimeout: downloadStallTimeout,
        requireValidatorToResume: true,
        // 取消靠强关本次专用 client 实现；在调用内接续会撞上已关的 client，
        // 视频下载的接续交给下载管理器的下一次尝试（同一 dest 的 .part 照样续上）。
        resumeInCall: false,
        onProgress: (int received, int? total) {
          if (!cancelled) onBytes?.call(received, total);
        },
      );
    } catch (_) {
      if (cancelled) throw const RemoteDownloadCancelled();
      rethrow;
    } finally {
      activeClient.close(force: true);
    }
  }

  /// ResumableDownloader 的注入缝：用 [client] 发一次带 [headers]（含 Range/If-Range）
  /// 的 GET，包成 [ResumableDownloadResponse]。token stream URL 自带鉴权，无需额外头。
  Future<ResumableDownloadResponse> _openResumableRequest(
    HttpClient client,
    Uri uri,
    Map<String, String> headers,
  ) async {
    final HttpClientRequest request = await client.openUrl('GET', uri);
    for (final MapEntry<String, String> entry in headers.entries) {
      request.headers.set(entry.key, entry.value);
    }
    return wrapResumableResponse(await request.close());
  }

  /// 读 host 端视频 [id] 的播放断点（TODO-653）。host 返回 404（视频不存在）或网络
  /// 异常时返回 (0, 0)，让调用方退回本地 prefs（离线/旧 host 不致崩溃）。
  @override
  Future<({int positionMs, int updatedAtMs})> remoteVideoPosition(
    String id, {
    int episodeIndex = 0,
  }) async {
    await _resolvedForLive();
    final String query = episodeIndex > 0 ? '?episode=$episodeIndex' : '';
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/library/videos/${_encodeVideoId(id)}/position$query',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return (positionMs: 0, updatedAtMs: 0);
    }
    _ops!.checkStatus(res.statusCode, 'GET /api/library/videos/$id/position');
    _noteLiveWriteSupport(res);
    final String body = await _readBodyBounded(res);
    final Map<String, dynamic> json = jsonDecode(body) as Map<String, dynamic>;
    return (
      positionMs: (json['positionMs'] as num?)?.toInt() ?? 0,
      updatedAtMs: (json['positionUpdatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }

  /// 向 host 上报视频 [id] 的本端播放断点（TODO-653）。host 端取较新时间戳决定覆盖。
  @override
  Future<void> putRemoteVideoPosition(
    String id,
    int positionMs,
    int updatedAtMs, {
    int episodeIndex = 0,
  }) async {
    await _resolvedForLive();
    final String query = episodeIndex > 0 ? '?episode=$episodeIndex' : '';
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase/api/library/videos/${_encodeVideoId(id)}/position$query',
    );
    req.headers.set('Content-Type', 'application/json; charset=utf-8');
    req.add(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'positionMs': positionMs,
          'positionUpdatedAtMs': updatedAtMs,
        }),
      ),
    );
    final HttpClientResponse res = await _sendBounded(req);
    await res.drain<void>();
    _ops!.checkStatus(res.statusCode, 'PUT /api/library/videos/$id/position');
  }

  // ── live 写入（三方同步专用，BUG-4431）──────────────────────────────────────

  /// host 是否在 live 位置端点上宣告了带回执的写入契约（[kLiveWriteHeader]），按
  /// [_activeHostIdentity] 缓存：带头的成功响应记 true，不带头的成功响应记 false。
  final Map<String, bool> _liveWriteSupport = <String, bool>{};

  void _noteLiveWriteSupport(HttpClientResponse res) {
    final String? host = _activeHostIdentity;
    if (host == null) return;
    _liveWriteSupport[host] = res.headers.value(kLiveWriteHeader) == '1';
  }

  bool get _liveWriteKnownSupported {
    final String? host = _activeHostIdentity;
    return host != null && _liveWriteSupport[host] == true;
  }

  /// 三方同步向 host 写视频 [id] 的播放位置：带前置条件 [expectedPositionsMs]
  /// （判定时读到的 host 位置），只在 host 确认停在上报位置时返回
  /// [LivePushStatus.confirmed]——调用方据此决定记不记基线。流程见 [_putLive]。
  ///
  /// 旧的 [putRemoteVideoPosition] 一字不改，其它调用方（如 host-playlist 非首集
  /// 上报）照旧只发一次 PUT。
  Future<LivePositionPush> putLiveVideoPosition(
    String id,
    int positionMs,
    int updatedAtMs, {
    int episodeIndex = 0,
    required List<int> expectedPositionsMs,
    bool createProgressOnly = false,
    InterconnectHostPin? pin,
  }) {
    final String query = episodeIndex > 0 ? '?episode=$episodeIndex' : '';
    return _pinned(
      pin,
      () => _putLive<LivePosition>(
        read: () => remoteVideoPosition(id, episodeIndex: episodeIndex),
        expectedHit: (LivePosition now) =>
            expectedPositionsMs.contains(now.positionMs),
        landed: (LivePosition now) => now.positionMs == positionMs,
        legacyPut: (LivePosition pre) => putRemoteVideoPosition(
          id,
          positionMs,
          _legacyLiveStamp(updatedAtMs, storedAtMs: pre.updatedAtMs),
          episodeIndex: episodeIndex,
        ),
        path: () => '/api/library/videos/${_encodeVideoId(id)}/position$query',
        body: <String, Object?>{
          'positionMs': positionMs,
          'positionUpdatedAtMs': updatedAtMs,
          kLiveExpectedPositionsKey: expectedPositionsMs,
          if (createProgressOnly) kLiveCreateProgressOnlyKey: true,
        },
        label: 'PUT /api/library/videos/$id/position',
        parseReceipt: _parsePositionReceipt,
      ),
    );
  }

  /// 有声书版 [putLiveVideoPosition]；[identity] 见 [RemoteAudiobookInfo.identity]。
  Future<LivePositionPush> putLiveAudiobookPosition(
    String identity,
    int positionMs,
    int updatedAtMs, {
    required List<int> expectedPositionsMs,
    bool createProgressOnly = false,
    InterconnectHostPin? pin,
  }) => _pinned(
    pin,
    () => _putLive<LivePosition>(
      read: () => remoteAudiobookPosition(identity),
      expectedHit: (LivePosition now) =>
          expectedPositionsMs.contains(now.positionMs),
      landed: (LivePosition now) => now.positionMs == positionMs,
      legacyPut: (LivePosition pre) => putRemoteAudiobookPosition(
        identity,
        positionMs,
        _legacyLiveStamp(updatedAtMs, storedAtMs: pre.updatedAtMs),
      ),
      path: () =>
          '/api/library/audiobooks/${Uri.encodeComponent(identity)}/position',
      body: <String, Object?>{
        'positionMs': positionMs,
        'positionUpdatedAtMs': updatedAtMs,
        kLiveExpectedPositionsKey: expectedPositionsMs,
        if (createProgressOnly) kLiveCreateProgressOnlyKey: true,
      },
      label: 'PUT /api/library/audiobooks/$identity/position',
      parseReceipt: _parsePositionReceipt,
    ),
  );

  /// 书进度版 [putLiveVideoPosition]：前置条件是 host 进度落在 [expected] 某个
  /// 位置上（[BookProgressBaseline.matches]），「停在上报位置」按 [sameBookPosition]。
  ///
  /// [createProgressOnly]：host 库里没有这本书时请它建一条 progress-only 记录（只对
  /// `progressOnlyEligibleBook` 的书传 true；旧 host 忽略这个字段，照旧回 missing）。
  /// 视频 / 有声书版同名参数同义。
  Future<LiveBookProgressPush> putLiveBookProgress(
    String bookKey,
    RemoteBookProgress progress, {
    required List<BookProgressBaseline> expected,
    bool createProgressOnly = false,
    InterconnectHostPin? pin,
  }) => _pinned(
    pin,
    () => _putLive<RemoteBookProgress>(
      read: () => remoteBookProgress(bookKey),
      expectedHit: (RemoteBookProgress now) =>
          expected.any((BookProgressBaseline b) => b.matches(now)),
      landed: (RemoteBookProgress now) => sameBookPosition(now, progress),
      legacyPut: (RemoteBookProgress pre) => putRemoteBookProgress(
        bookKey,
        RemoteBookProgress(
          sectionIndex: progress.sectionIndex,
          normCharOffset: progress.normCharOffset,
          charOffset: progress.charOffset,
          updatedAtMs: _legacyLiveStamp(
            progress.updatedAtMs,
            storedAtMs: pre.updatedAtMs,
          ),
        ),
      ),
      path: () => '/api/library/books/${Uri.encodeComponent(bookKey)}/progress',
      body: <String, Object?>{
        ...progress.toJson(),
        kLiveExpectedBookProgressKey: <Map<String, Object?>>[
          for (final BookProgressBaseline b in expected)
            <String, Object?>{
              'sectionIndex': b.sectionIndex,
              'normCharOffset': b.normCharOffset,
            },
        ],
        if (createProgressOnly) kLiveCreateProgressOnlyKey: true,
      },
      label: 'PUT /api/library/books/$bookKey/progress',
      parseReceipt: (Object? json) {
        final LiveBookProgressWriteOutcome? o =
            LiveBookProgressWriteOutcome.tryParse(json);
        return o == null
            ? null
            : (
                result: o.result,
                now: o.current,
                limitReached: o.progressOnlyLimitReached,
              );
      },
    ),
  );

  static ({LiveWriteResult result, LivePosition now, bool limitReached})?
  _parsePositionReceipt(Object? json) {
    final LivePositionWriteOutcome? o = LivePositionWriteOutcome.tryParse(json);
    return o == null
        ? null
        : (
            result: o.result,
            now: (positionMs: o.positionMs, updatedAtMs: o.updatedAtMs),
            limitReached: o.progressOnlyLimitReached,
          );
  }

  /// 兼容层发给旧 host 的上报戳：模拟新 host「前置条件命中就不按戳拒收」的口径
  /// （[resolveLivePositionWrite]）——前置 GET 已核对 host 停在期望位置上，上报戳
  /// 不新于 host 已存可信戳（[trustedStoredSyncStamp]）时抬到「已存戳 + 1」，再截到
  /// [capFutureSyncStamp]。不抬的话旧 host 按 LWW 拒收时钟偏慢设备的每一次上报，
  /// 实时上报整场 held（BUG-4431 评审 correctness-1）。
  static int _legacyLiveStamp(int reportedAtMs, {required int storedAtMs}) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final int stored = trustedStoredSyncStamp(storedAtMs, nowMs: now);
    return capFutureSyncStamp(
      reportedAtMs > stored ? reportedAtMs : stored + 1,
      nowMs: now,
    );
  }

  /// live 写入的唯一流程（BUG-4431）。[read] / [legacyPut] 是既有的 GET / PUT
  /// 方法，[path] / [body] 是带前置条件的新式 PUT。
  ///
  /// - host 未宣告新契约（未知或已知不支持）：先 [read] 一次（同时从响应头学到能力）。
  ///   host 此刻的值不在期望集合里 → [LivePushStatus.superseded]，不发 PUT。
  /// - 学到 host 支持：发带前置条件的 PUT，按回执——`applied` → confirmed；
  ///   `unchanged` → host 停在上报位置才 confirmed，否则 rejected；`stale` →
  ///   rejected；`missing` → hostMissing（回执带 progressOnlyLimitReached →
  ///   hostLimitReached）；`preconditionFailed`（409）→ superseded；回执解析不了 →
  ///   rejected 并记诊断。200 空体 = host 已降级：清掉能力缓存，按兼容层再 [read]
  ///   一次确认。
  /// - 兼容层（旧 host）：[legacyPut]（收到前置 GET 读到的值，据此抬戳，见
  ///   [_legacyLiveStamp]）后再 [read]，host 停在上报位置才 confirmed。
  ///   外部限制：旧 host 只有按时间戳的 LWW，前置 GET 与 PUT 之间仍有被第三台设备
  ///   写入覆盖的窗口；清理条件：最低支持的 host 版本都发 [kLiveWriteHeader] 后删掉
  ///   兼容层分支。
  /// - 网络错误 / 超时 / 非 2xx（409 除外）照常抛：调用方保留「待确认」行（BUG-3528）。
  Future<({LivePushStatus status, T? hostNow})> _putLive<T extends Object>({
    required Future<T> Function() read,
    required bool Function(T now) expectedHit,
    required bool Function(T now) landed,
    required Future<void> Function(T precheck) legacyPut,
    required String Function() path,
    required Map<String, Object?> body,
    required String label,
    required ({LiveWriteResult result, T now, bool limitReached})? Function(
      Object? json,
    )
    parseReceipt,
  }) async {
    Future<({LivePushStatus status, T? hostNow})> confirmByRead() async {
      final T now = await read();
      return (
        status: landed(now)
            ? LivePushStatus.confirmed
            : LivePushStatus.rejected,
        hostNow: now,
      );
    }

    if (!_liveWriteKnownSupported) {
      final T now = await read();
      if (!expectedHit(now)) {
        return (status: LivePushStatus.superseded, hostNow: now);
      }
      if (!_liveWriteKnownSupported) {
        await legacyPut(now);
        return confirmByRead();
      }
    }
    await _resolvedForLive();
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase${path()}',
    );
    req.headers.set('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(jsonEncode(body)));
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode != 409) {
      if (res.statusCode >= 300) await res.drain<void>();
      _ops!.checkStatus(res.statusCode, label);
    }
    final String text = await _readBodyBounded(res);
    if (res.statusCode != 409 && text.trim().isEmpty) {
      // host 已降级成旧契约：这一次写已被旧 host 按 LWW 处理，前置条件没生效；
      // 清掉能力缓存，下一次写回到兼容层。
      final String? host = _activeHostIdentity;
      if (host != null) _liveWriteSupport[host] = false;
      return confirmByRead();
    }
    Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      json = null;
    }
    final ({LiveWriteResult result, T now, bool limitReached})? receipt =
        parseReceipt(json);
    if (receipt == null) {
      debugPrint('[sync] $label: unrecognised live write receipt: $text');
      return (status: LivePushStatus.rejected, hostNow: null);
    }
    final LivePushStatus status = switch (receipt.result) {
      LiveWriteResult.applied => LivePushStatus.confirmed,
      LiveWriteResult.unchanged =>
        landed(receipt.now)
            ? LivePushStatus.confirmed
            : LivePushStatus.rejected,
      LiveWriteResult.stale => LivePushStatus.rejected,
      LiveWriteResult.missing =>
        receipt.limitReached
            ? LivePushStatus.hostLimitReached
            : LivePushStatus.hostMissing,
      LiveWriteResult.preconditionFailed => LivePushStatus.superseded,
    };
    return (status: status, hostNow: receipt.now);
  }

  /// 读 host 端视频 [id] 的播放偏好带戳状态（[RemoteVideoPlaybackSync]）。host
  /// 返回 404（旧 host 无端点 / 视频不存在）时返回全默认状态，与
  /// [remoteVideoPosition] 同款降级。
  @override
  Future<VideoPlaybackSyncState> remoteVideoPlayback(String id) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/library/videos/${_encodeVideoId(id)}/playback',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return const VideoPlaybackSyncState();
    }
    _ops!.checkStatus(res.statusCode, 'GET /api/library/videos/$id/playback');
    final String body = await _readBodyBounded(res);
    return VideoPlaybackSyncState.fromJson(
      (jsonDecode(body) as Map<String, dynamic>).cast<String, Object?>(),
    );
  }

  /// 远端视频 [id] 第 [episodeIndex] 集的弹弹play 指纹（[RemoteVideoDanmakuKeyFetch]，
  /// BUG-3614）。旧 host 无端点 / 视频没有本地文件 → 404 → null。
  @override
  Future<DandanplayFileKey?> remoteVideoDanmakuKey(
    String id, {
    int episodeIndex = 0,
  }) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'GET',
      '$_apiBase/api/library/videos/${_encodeVideoId(id)}/danmakukey'
          '${episodeIndex > 0 ? '?episode=$episodeIndex' : ''}',
    );
    final HttpClientResponse res = await _sendBounded(req);
    if (res.statusCode == 404) {
      await res.drain<void>();
      return null;
    }
    _ops!.checkStatus(res.statusCode, 'GET /api/library/videos/$id/danmakukey');
    return DandanplayFileKey.fromJson(jsonDecode(await _readBodyBounded(res)));
  }

  /// 远端视频 [id] 自己拥有的作品资料（[RemoteVideoWorkMetadataFetch]，
  /// BUG-3613）。新 host 按 `bookUid` 只回这一部；旧 host 不认该参数、回全量，
  /// 这里按键再筛一遍，结果一致。host 无刮削端点（404）→ null。
  @override
  Future<VideoMetadataWork?> remoteVideoWorkMetadata(String id) async {
    final List<VideoMetadataWorkEntry>? entries = await getRemoteVideoMetadata(
      bookUid: id,
    );
    if (entries == null) return null;
    for (final VideoMetadataWorkEntry entry in entries) {
      if (!entry.key.isCollection && entry.key.bookUid == id) {
        return entry.work;
      }
    }
    return null;
  }

  /// 向 host 上报视频 [id] 的播放偏好带戳字段（[RemoteVideoPlaybackSync]）。host
  /// 端逐字段「严格较新时间戳者胜」合并；旧 host 无端点 → 404 经 checkStatus 抛，
  /// 调用方 best-effort 捕获（本地 prefs 已持久化）。
  @override
  Future<void> putRemoteVideoPlayback(
    String id,
    VideoPlaybackSyncState state,
  ) async {
    await _ensureResolved();
    final HttpClientRequest req = await _ops!.buildRequest(
      'PUT',
      '$_apiBase/api/library/videos/${_encodeVideoId(id)}/playback',
    );
    req.headers.set('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(jsonEncode(state.toJson())));
    final HttpClientResponse res = await _sendBounded(req);
    await res.drain<void>();
    _ops!.checkStatus(res.statusCode, 'PUT /api/library/videos/$id/playback');
  }

  static String _encodeVideoId(String id) =>
      id.split('/').map(Uri.encodeComponent).join('/');

  // ── Test connection ───────────────────────────────────────────────

  /// 测试单个互联地址是否可用。[fingerprint] 是该地址 TOFU 钉扎的自签证书 SHA-256
  /// 指纹（https 端点必带，明文 http 为 null）。**必须**随地址一起传入：新版 host 默认
  /// 开 TLS（applyFirstHostingTlsDefault），刚配对的地址就是 https + 自签证书；不带
  /// 指纹的裸 WebDavOps 会在自签 TLS 握手处失败，把「其实能连」的 host 误报成
  /// 连接失败（TODO-1330 / BUG：测试连接对已配对 https host 恒失败）。指纹非空 →
  /// pinned client（仅接受指纹相等的自签证书）；null → 明文 http 老路径不变。
  Future<void> testConnection({
    required String url,
    required String token,
    String? fingerprint,
  }) async {
    final ops = WebDavOps(
      baseUrl: WebDavOps.normalizeUrl(url),
      username: 'hibiki',
      password: token,
      // 审计项（BUG-1693 批）：不设 connect 超时时，外层调用方的 Future.timeout
      // 管不住底层 connect（同 [_defaultFushiProbe] 详注）——不可达地址每点一次
      // 「测试连接」就泄漏一个最长 60s 的挂起 socket。
      connectionTimeout: InterconnectSyncBackend.probeTimeout,
      pinnedFingerprint: fingerprint,
      // BUG-2377：互联的凭据是配对 token，不是登录会话。
      unauthorizedKind: SyncAuthFailureKind.pairingRejected,
    );
    try {
      await ops.testConnection().timeout(InterconnectSyncBackend.probeTimeout);
    } finally {
      // force：普通 close 不会取消卡在 connect 上的 socket。
      ops.close(force: true);
    }
  }
}

/// 候选 [candidate] 的基线作用域 id（BUG-4434）：它自己的 hostId；老条目（无
/// hostId）按「是否与某条带 hostId 的候选同一台 host」认领那台的 hostId，认不出 →
/// null（由 [interconnectScopeIdentityOf] 退到凭据作用域）。纯函数。
///
/// 同一台 host 常常一条地址带 hostId（配对 / 学习的锚点）、一条没有（手输的 DDNS
/// 等 host 不公布的名字）。只看候选自己的 hostId 会把同一台 host 的基线拆成两槽：
/// 换网走另一条地址就拿另一槽的旧基线判定，两端都「偏离基线」而反复判冲突、实时
/// 上报 held；两条地址之间故障切换还被当成换 host（评审 compat-1 / correctness-3）。
///
/// 认领判据（都只用本机已存的配对事实，不发请求）：
/// - 两边都钉了证书指纹：相等 → 同一台（指纹 = host 私钥）；不等 → 不是同一台，
///   不再看凭据。
/// - 否则看实际使用的凭据（[interconnectTokenFor]，行内 token 优先、回落全局键）：
///   相等 → 同一台。token 是 host 按设备签发的随机值，另一台 host 不认，所以会话能
///   用这份凭据同步的老条目只可能是签发它的那台。残留：用户给两台 host 手动配了
///   同一个 token 且都没钉指纹时，会被当成同一台。
/// - 认领到的 hostId 必须唯一；与多台 host 都对得上（来源不可考）→ null。
String? interconnectScopeHostIdOf(
  FushiClientUrl candidate,
  List<FushiClientUrl> candidates, {
  required String? fallbackToken,
}) {
  String? idOf(FushiClientUrl c) {
    final String? id = c.hostId;
    return (id == null || id.isEmpty) ? null : id;
  }

  final String? own = idOf(candidate);
  if (own != null) return own;
  final String? fp = candidate.fingerprintSha256;
  final String? token = interconnectTokenFor(candidate, fallbackToken);
  final Set<String> matched = <String>{};
  for (final FushiClientUrl c in candidates) {
    final String? id = idOf(c);
    if (id == null) continue;
    final String? cFp = c.fingerprintSha256;
    if (fp != null && fp.isNotEmpty && cFp != null && cFp.isNotEmpty) {
      if (fingerprintEquals(fp, cFp)) matched.add(id);
      continue;
    }
    if (token != null && interconnectTokenFor(c, fallbackToken) == token) {
      matched.add(id);
    }
  }
  return matched.length == 1 ? matched.single : null;
}

/// 候选 [candidate] 的基线作用域（BUG-4434）：[interconnectScopeHostIdOf] 认得出
/// hostId → 那台 host；认不出（老条目：配对早于 host 公布 hostId 的版本、或明文 http
/// 地址从不学习 hostId）→ 按它实际使用的配对凭据（[interconnectTokenFor]）分槽；连
/// 凭据都没有（这条地址用不了）→ null。纯函数。
///
/// 凭据作身份的依据：token 是 host 用 `Random.secure` 生成的 256 位随机值，按设备
/// 签发（v2）或 host 自己的接入密钥（v1），另一台 host 不认，所以会话能用这份凭据
/// 同步的老条目只可能连着签发它的那台；同一台 host 的多条老地址（同一份凭据）落同一
/// 槽，地址之间切换不算换 host。凭据只经 [syncRemoteTag] 截断哈希进内存与库，不存
/// 明文。代价：重新配对换了 token 就换槽（首轮两端不同的条目判一次冲突，不丢数据）。
/// 残留：两台 host 认同一份凭据（用户手动给两台配了同一个接入密钥、或拿一台的备份
/// 恢复出另一台）时仍会被当成同一台。
InterconnectScopeIdentity? interconnectScopeIdentityOf(
  FushiClientUrl candidate,
  List<FushiClientUrl> candidates, {
  required String? fallbackToken,
}) {
  final String? hostId = interconnectScopeHostIdOf(
    candidate,
    candidates,
    fallbackToken: fallbackToken,
  );
  if (hostId != null) return InterconnectScopeIdentity.host(hostId);
  final String? token = interconnectTokenFor(candidate, fallbackToken);
  return token == null ? null : InterconnectScopeIdentity.credential(token);
}

/// 一台 host 在基线表里的身份（BUG-4434）：它的 hostId，或（认不出 hostId 的老
/// 条目）它签发的配对凭据的截断哈希。见 [interconnectScopeIdentityOf]。
@immutable
class InterconnectScopeIdentity {
  const InterconnectScopeIdentity.host(String this.hostId)
    : credentialTag = null;

  InterconnectScopeIdentity.credential(String token)
    : hostId = null,
      credentialTag = syncRemoteTag('fushiServer-credential\n$token');

  /// host 自报的稳定设备 id；凭据作用域为 null。
  final String? hostId;

  /// 凭据作用域的标签（凭据的截断哈希）；hostId 作用域为 null。
  final String? credentialTag;

  /// 基线维度的远端标签（[remoteScopedKey] 的后缀）。
  String get tag =>
      hostId != null ? syncRemoteTag('fushiServer\n$hostId') : credentialTag!;

  @override
  bool operator ==(Object other) =>
      other is InterconnectScopeIdentity &&
      other.hostId == hostId &&
      other.credentialTag == credentialTag;

  @override
  int get hashCode => Object.hash(hostId, credentialTag);

  @override
  String toString() =>
      hostId != null ? 'host:$hostId' : 'credential:$credentialTag';
}

/// 一个互联会话所连 host 的基线作用域（BUG-4434）。
///
/// [identity] 是那台 host 的作用域（[interconnectScopeIdentityOf]）；null 只出现在
/// 测试替身（无作用域，用无后缀维度）。[serial] 是取 pin 时会话的作用域计数，同一
/// 作用域中途换走又换回也认得出来。
class InterconnectHostPin {
  const InterconnectHostPin({required this.identity, required this.serial});

  final InterconnectScopeIdentity? identity;
  final int serial;

  /// 作用域是 hostId 时的 hostId；凭据作用域 / 无作用域为 null。
  String? get hostId => identity?.hostId;

  /// 基线维度的远端标签；无作用域为 null（用无后缀维度）。
  String? get tag => identity?.tag;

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
  const InterconnectHostScope({
    required this.pin,
    required this.adoption,
    this.predecessorTags = const <String>[],
  });

  final InterconnectHostPin pin;
  final LegacyBaselineAdoption adoption;

  /// 同一台 host 先前用过的作用域标签：当前作用域是 hostId 时，这台 host 的候选
  /// 所用凭据的凭据作用域（老条目学到 hostId / 与带 hostId 的地址归组之前写的基线）。
  /// 绑定时逐行并入当前作用域（见 `ensureBaselinesAdopted`）。
  final List<String> predecessorTags;
}

/// 会话在钉住之后换了 host（BUG-4434）：用旧 host 的基线对新 host 判定会把另一台
/// host 的值当成「对端单边改动」静默落到本机。抛出点在发请求之前，host 没收到请求。
class InterconnectHostChangedException implements Exception {
  const InterconnectHostChangedException({
    required this.expected,
    required this.actual,
  });

  final InterconnectHostPin expected;
  final InterconnectScopeIdentity? actual;

  @override
  String toString() =>
      'InterconnectHostChangedException: session moved off $expected';
}

/// 三方同步一次 live 写入的结局（BUG-4431）。
enum LivePushStatus {
  /// host 确认停在上报位置：调用方可以记基线。
  confirmed,

  /// host 没采纳（较新戳胜出 / 回执不可识别）：不记基线。
  rejected,

  /// host 库里没有这个条目、也没有它的 progress-only 记录，这次也没建（没请求
  /// `createProgressOnly`，或 host 不认识这项能力）：同 [rejected] 处理。
  hostMissing,

  /// 请求了 `createProgressOnly`，但 host 的 progress-only 记录已到上限
  /// （`progressOnlyLimitReached`）：同 [rejected] 处理，并在同步报告里提示。
  hostLimitReached,

  /// host 此刻的值已不是判定时读到的那份（对端在判定后又写过）：不写、不记基线，
  /// 交给下一轮按新事实重新判定。
  superseded,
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

/// [InterconnectSyncBackend] 一条清单 GET 的条件请求缓存槽：[scope] 是写入时的配对
/// 身份，[etag] / [value] 是上一次带 ETag 的 200 与它解析出的清单（null = 还在飞 /
/// 没有可复用的结果），[flight] 是在途那一次请求。
final class _ManifestEtagSlot {
  _ManifestEtagSlot(this.scope);
  final String scope;
  String? etag;
  Object? value;
  Future<Object?>? flight;
}
