import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fushi_engine/sync/optional_host_modules.dart';
import 'package:fushi_engine/sync/device_backup_scope.dart';
import 'package:fushi_engine/storage/path_containment.dart'
    show hasParentSegment;
import 'package:fushi_engine/storage/storage_tree_walk.dart'
    show measureTreeBytes;
import 'package:fushi_core/fushi_core.dart'
    show
        createScratchTemp,
        ProgressOnlyPositionKind,
        SyncTombstoneKind,
        fushiDebugPrint,
        mimeTypeForFilePath,
        runIsolateWithRoots;
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_relay.dart';
import 'package:fushi_engine/ai/ai_settings.dart';
import 'package:fushi_engine/dictionary/dictionary_media_types.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/media_playback_activity.dart';
import 'package:fushi_engine/media/video/bluray/bluray_remote_title.dart';
import 'package:fushi_engine/media/video/live_transcode.dart';
import 'package:fushi_engine/media/video/stream_video_sync.dart';
import 'package:fushi_engine/media/video/video_fingerprint_store.dart';
import 'package:fushi_engine/media/video/video_fingerprint_warmer.dart';
import 'package:fushi_engine/media/video/video_source_fingerprint.dart';
import 'package:fushi_engine/sync/ai_relay_routes.dart';
import 'package:fushi_engine/sync/bluray_clip_relay_pool.dart';
import 'package:fushi_engine/sync/disc_share_routes.dart';
import 'package:fushi_engine/media/video/disc/disc_share_manifest.dart'
    show buildDiscShareManifest, DiscShareManifest;
import 'package:fushi_engine/media/video/video_duration_probe.dart'
    show probeVideoDurationMs;
import 'package:fushi_engine/media/video/video_subtitle_source.dart'
    show
        EmbeddedSubtitleTrack,
        EmbeddedSubtitleTrackProbeResult,
        extractEmbeddedSubtitleTrackFile,
        listEmbeddedSubtitleTracks,
        probeEmbeddedSubtitleTracks,
        resolveEmbeddedAudioLanguageTarget,
        subtitleExtensionForCodec,
        subtitleFormatForCodec;
import 'package:fushi_engine/media/video/video_sidecar.dart'
    show
        SidecarAudioTrackFile,
        isSidecarSubtitleSuffix,
        sidecarSubtitleLanguageTag;
import 'package:fushi_engine/utils/net/bounded_read.dart'
    show readBoundedRequestBody;
import 'package:fushi_engine/sync/repr_digest.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart';
import 'package:fushi_engine/sync/online_library_sync.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart'
    show VideoMetadataWork;
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart'
    show VideoMetadataLookup;
import 'package:fushi_engine/media/video/metadata/video_metadata_wire.dart';
import 'package:fushi_engine/sync/audiobook_partial_package.dart';
import 'package:fushi_engine/sync/sync_audiobook_playback.dart';
import 'package:fushi_engine/sync/video_metadata_manifest.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/peer_delete_operation.dart';
import 'package:fushi_engine/sync/aggregate_push_receipt.dart';
import 'package:fushi_engine/sync/host_manifest_bodies.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart'
    show CanonicalJsonManifest;
import 'package:fushi_engine/sync/body_delta.dart';
import 'package:fushi_engine/sync/http_etag.dart';
import 'package:fushi_engine/sync/host_request_observer.dart';
import 'package:fushi_engine/sync/pdf_sync_package.dart'
    show isPdfFile, kLiveLibraryPdfBooksCapability;
import 'package:fushi_engine/media/video/dandanplay_file_key.dart'
    show DandanplayFileKey;
import 'package:fushi_engine/sync/graphic_subtitle_track_export.dart';
import 'package:fushi_engine/leaderboard/leaderboard_device_link.dart';
import 'package:fushi_engine/sync/interconnect_leaderboard_link.dart';
import 'package:fushi_engine/sync/interconnect_profile_transfer.dart';
import 'package:fushi_engine/sync/interconnect_service_config.dart';
import 'package:fushi_engine/sync/interconnect_plugin_relay.dart';
import 'package:fushi_engine/sync/interconnect_source_share.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/interconnect_peer_kind.dart';
import 'package:fushi_engine/sync/kinds/host_capability.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/library_host_modules.dart';
import 'package:fushi_engine/sync/library_item_address.dart';
import 'package:fushi_engine/sync/library_media_relay.dart';
import 'package:fushi_engine/sync/library_media_streams.dart';
import 'package:fushi_engine/sync/music_library_host_module.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_module.dart';
import 'package:fushi_engine/media/music/host/engine_music_library_host.dart';
import 'package:fushi_engine/sync/interconnect_transcode_prefs.dart';
import 'package:fushi_engine/sync/fushi_manga_ocr_host.dart';
import 'package:fushi_engine/sync/fushi_screen_ocr_host.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:fushi_engine/sync/assistant/host_assistant_routes.dart';
import 'package:fushi_engine/media/video/subtitle/speech_subtitle_detection.dart'
    show isSpeechSubtitleFile;
import 'package:fushi_engine/media/video/subtitle/speech_subtitle_origin.dart'
    show recordSpeechSubtitleFile;
import 'package:fushi_engine/sync/host_jobs/host_job_manager.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_routes.dart';
import 'package:fushi_engine/sync/interconnect_dav_tree_listing.dart';
import 'package:fushi_engine/sync/interconnect_device_name.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_engine/sync/host_update/host_update_protocol.dart';
import 'package:fushi_engine/sync/fushi_remote_api_handlers.dart';
import 'package:fushi_engine/sync/extension_popup_appearance.dart';
import 'package:fushi_engine/sync/pairing/fushi_pair_link.dart';
import 'package:fushi_engine/sync/pairing/fushi_pairing_protocol.dart';
import 'package:fushi_engine/sync/pairing/interconnect_device_key.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/game_stream/game_stream_service.dart';
import 'package:fushi_engine/sync/remote_lookup_routes.dart';
import 'package:fushi_engine/sync/remote_mine_preview.dart';
import 'package:fushi_engine/sync/remote_mining_target.dart';
import 'package:fushi_engine/srs/srs_rebuild_service.dart'
    show kSrsRebuildCapability;
import 'package:fushi_engine/srs/srs_remote_generation.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart';
import 'package:fushi_engine/srs/srs_remote_store_routes.dart';
import 'package:fushi_engine/srs/sync2/srs_host_directory.dart'
    show srsIsHostSrsPath;
import 'package:fushi_engine/sync/srs_change_feed.dart';
import 'package:fushi_engine/sync/video_remote_service.dart';
import 'package:fushi_engine/sync/ttu_filename.dart' show sanitizeTtuFilename;
import 'package:fushi_engine/sync/webdav_path.dart';
import 'package:fushi_net_trust/fushi_net_trust.dart';
import 'package:meta/meta.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;

export 'package:fushi_engine/sync/interconnect_peer_kind.dart';
export 'package:fushi_engine/sync/library_host_modules.dart';

part 'fushi_sync_server/auth.part.dart';
part 'fushi_sync_server/pairing.part.dart';
part 'fushi_sync_server/lookup.part.dart';
part 'fushi_sync_server/library.part.dart';
part 'fushi_sync_server/video.part.dart';
part 'fushi_sync_server/video_metadata.part.dart';
part 'fushi_sync_server/sync_state.part.dart';
part 'fushi_sync_server/webdav.part.dart';
part 'fushi_sync_server/game_stream.part.dart';
part 'fushi_sync_server/leaderboard_link.part.dart';
part 'fushi_sync_server/source_share.part.dart';
part 'fushi_sync_server/plugin_relay.part.dart';
part 'fushi_sync_server/host_update.part.dart';
part 'fushi_sync_server/media_streams.part.dart';
part 'fushi_sync_server/host_routes.part.dart';
part 'fushi_sync_server/host_assembly.part.dart';

/// Embedded WebDAV-style server used for device-to-device LAN sync.
///
/// SECURITY（现状，H11 订正）：
/// - 传输：装配方传入 `securityContext` 时走 TLS（host 自签证书），配对成功响应回传
///   证书 SHA-256 指纹供 client 钉扎（扫码 / 链接配对的指纹走带外通道）。未开 TLS 时是明文
///   HTTP + Basic，token 以可逆 base64 过线。全网卡（局域网）监听时 TLS 双栈
///   （`v6Only:false`），明文只听 IPv4（NAT 之后），不在全局 IPv6 上暴露。
/// - 监听范围：由 [FushiListenScope] 决定（默认只听回环；局域网要显式打开；无头端
///   `bind` 写具体地址时只听该地址），见 [FushiSyncServer.start]。
/// - 凭据：已配对设备各持一枚可单独吊销的 per-peer token；没有稳定 deviceId 的配对
///   （v1、不带 `clientDeviceId` 的 v2）拿 [kFushiLegacyPeerIdPrefix] 前缀的 legacy
///   token，同样可单独吊销，但只过普通鉴权、不过敏感服务门；共享 host token 只为
///   升级前已配对的老设备保留兼容。视频流 / 原盘 / 查词音频等派生凭据记签发凭据，
///   签发凭据被吊销即连带作废。
/// - 端点只有一张表（[InterconnectModuleTable]，服务器自带的部分在 host_routes.part）：每条
///   [InterconnectRoute] 写明方法集、路径模式、门 [InterconnectGate]（票据校验器、已配对设备 /
///   「我的设备」信任级）与它属于哪个功能 [InterconnectFeature]（装没装、是否要求 TLS，每个功能只声明
///   一遍）。门由表按固定顺序执行，handler 只收门产出的凭证与表取好的功能对象，请求里的凭据头已摘掉；
///   拒绝回包只有 [InterconnectDenial] 的 `{error, message}` 一种格式，只有表造得出来。免 Basic 的只有声明了票据门 /
///   匿名门的那几条（路径 × 方法）。
/// - 配对请求来源（局域网 / P2P / 公网含反代）由 pairing.part 的 `_RequestOrigin`
///   一处分类：带转发头的请求不算局域网；PIN 失败按来源类别计预算。
/// - 请求体一律有界读取，超限回 413。
///
/// SECURITY 历史（HBK-AUDIT-011）：本类最初是纯明文 HTTP + Basic，只靠「默认只听
/// 回环、局域网显式开启」限制暴露面；上面的 TLS / 指纹钉扎即是当时列出的加固方向。

/// gzip 报文体达到这个大小就放到一次性 isolate 里压（见 `_gzipTextMiddleware`）。
const int _kGzipOffloadMinBytes = 256 * 1024;

/// 在一次性 isolate 里 gzip [plain]。必须是顶层函数：闭包只捕获 [plain]，不把
/// 中间件作用域里的请求 / 响应（含不可发送的流）带进 `Isolate.run`。
Future<List<int>> _gzipInIsolate(Uint8List plain) =>
    runIsolateWithRoots(() => gzip.encode(plain), debugName: 'gzip-response');

/// 在一次性 isolate 里算 [plain] 的内容 ETag；顶层函数的理由同 [_gzipInIsolate]。
Future<String> _etagInIsolate(Uint8List plain) =>
    runIsolateWithRoots(() => weakContentEtag(plain), debugName: 'json-etag');

/// [plain] 的内容 ETag 与接在 [previous] 之后的变更记录，在一次性 isolate 里算。
Future<(String, BodyHistory)> _recordInIsolate(
  Uint8List plain,
  BodyHistory? previous,
) => runIsolateWithRoots(() {
  final String etag = weakContentEtag(plain);
  return (etag, BodyHistory.record(previous, plain, etag));
}, debugName: 'json-history');

/// 增量要插入的字节超过这个数就放到一次性 isolate 里拼（同 [_kGzipOffloadMinBytes]）。
const int _kDeltaInlineMaxInsert = 64 * 1024;

Future<Uint8List?> _deltaInIsolate(
  BodyHistory history,
  String base,
  Uint8List body,
) => runIsolateWithRoots(
  () => _encodeDelta(history.deltaFrom(base, body)),
  debugName: 'json-delta',
);

Uint8List? _encodeDelta(BodyDelta? delta) =>
    delta == null ? null : utf8.encode(jsonEncode(delta.toJson()));

/// 正文 [body] 该怎么发给 [request]：它报了一份 [history] 认得的旧正文、增量又更小，就发
/// 增量（附应答头 [kBodyDeltaHeader]），否则发整份。
Future<(Uint8List, Map<String, String>)> _deltaOrWhole(
  shelf.Request request,
  Uint8List body,
  BodyHistory? history,
) async {
  final String? base = request.headers[kBodyDeltaHeader];
  if (base == null || history == null || !history.knows(base)) {
    return (body, const <String, String>{});
  }
  final Uint8List? delta =
      _encodeDelta(
        history.deltaFrom(
          base,
          body,
          maxInsert: min(_kDeltaInlineMaxInsert, body.length ~/ 2),
        ),
      ) ??
      (body.length ~/ 2 > _kDeltaInlineMaxInsert
          ? await _deltaInIsolate(history, base, body)
          : null);
  return delta == null || delta.length >= body.length
      ? (body, const <String, String>{})
      : (delta, <String, String>{kBodyDeltaHeader: base});
}

/// 请求上下文里标记信任区的键：P2P 隧道监听口进来的请求为 `'p2p'`。
const String kFushiRequestZone = 'fushi.zone';

/// P2P 隧道请求在配对审批 / 已配对设备列表里显示的来源（而不是 127.0.0.1）。
const String kFushiP2pRemoteAddress = 'P2P tunnel';

/// 请求上下文里隧道对端 NodeId 的键（只在 [kFushiRequestZone] 为 `'p2p'` 且
/// [FushiSyncServer.startP2pListener] 的 `peerResolver` 查得到时存在）。
const String kFushiP2pPeer = 'fushi.p2p.peer';

/// A pairing attempt from a peer that POSTed /api/pair. Carries what the host
/// UI needs to identify the requester in its confirmation prompt.
class FushiPairRequest {
  const FushiPairRequest({
    required this.deviceName,
    required this.remoteAddress,
    this.pinVerified,
    this.pinRequired = false,
    this.clientDeviceId,
    this.ownerDeviceGrant,
    this.sessionId,
    this.pin,
    this.sourceKey,
  });

  /// BUG：v2 配对会话 id（与 [FushiSyncServer.onPairSessionResolved] 的参数同值），
  /// 宿主据此只收起**本会话**的常驻 PIN 弹窗 / pending 条目。旧 /api/pair（v1）为 null。
  final String? sessionId;

  /// 本会话的屏显 PIN：只在 v2 创建阶段的 pinRequired 非票据会话上非 null。PIN 跟着
  /// 会话走、只在进程内传递，绝不进任何响应——宿主按会话持有它，不放进共享单槽。
  final String? pin;

  /// 来源标识（IP，IPv6 按 /64；隧道按 NodeId；不认自报 deviceId），宿主判「同源重试
  /// 取代旧审批框」用。只在能区分真实来源时非 null：经本机反代 / 穿透进来的回环对端
  /// （未经可信代理解析）、查不到 NodeId 的隧道对端都给 null（它们背后的所有
  /// 人共用一个键，按它判同源会让陌生人顶掉别人的常驻 PIN 框）。null = 宿主按不同源处理。
  final String? sourceKey;

  /// Self-reported name from the client (may be null/empty if not sent).
  final String? deviceName;

  /// Source IP of the TCP connection, or null when it can't be resolved.
  final String? remoteAddress;

  /// TODO-961 M1: PIN 校验结果，仅在 /api/pair/v2/confirm 路径携带。
  /// - null：来自旧 /api/pair（无 PIN 概念），由 host 自行决定是否放行。
  /// - true：本会话 pinProof 校验通过（或本会话 pinRequired=false 免 PIN）。
  /// - false：理论上不出现——pinProof 校验失败时 server 直接 401，不会再问 host。
  /// 双重确认（设计稿 §3.1）：v2 路径要求 pinVerified==true **且** host 人工允许。
  final bool? pinVerified;

  /// TODO-1273: 本会话是否真的要求 PIN（= host 的 pinRequired）。host 审批弹窗据此
  /// 决定是否显示 PIN：LAN 免 PIN 会话（pinRequired=false）不显示 PIN，避免 host 屏上
  /// 出现一个 client 从未被要求输入的「幽灵 PIN」。旧 /api/pair（v1，无 PIN）默认 false。
  final bool pinRequired;

  /// v2 配对里 client 上报的设备 id（= 配对成功后 [FushiPairedPeerRegistration.peerId]）。
  /// 自报值、可被冒报，**只作展示 / 诊断**：「这是我的设备」不按它记账，而是挂在
  /// [ownerDeviceGrant]（本会话）上。旧 /api/pair（v1）与没上报 id 的旧 client 为 null。
  final String? clientDeviceId;

  /// 本会话的「这是我的设备」选项。非 null = client 上报了互联设备公钥、本会话可以授予
  /// 该资格：host 审批 UI 选「允许 · 这是我的设备」时置 `granted = true`，confirm 时只有
  /// 设备钥匙验签通过才真正落成「我的设备」。null = 不提供该选项（旧 client 没有设备钥匙 /
  /// v1 配对），UI 只给普通「允许」。
  final FushiPairOwnerDeviceGrant? ownerDeviceGrant;
}

/// TODO-961 M1b: confirm 成功后要落库的一条 per-peer 授权凭据。server 生成 token、
/// 通过注入的 [FushiSyncServer.onPeerPaired] 回调把本记录交给 controller 写进
/// `fushi_paired_peers` 表（server 不直连 DB，保持可单测 / 存储层无依赖）。
class FushiPairedPeerRegistration {
  const FushiPairedPeerRegistration({
    required this.peerId,
    required this.token,
    required this.deviceName,
    required this.remoteAddress,
    this.ownerDevice = false,
    this.deviceKeyFingerprint,
    this.provenCredentialFingerprint,
  });

  /// 该设备原凭据的会话证明。只传摘要，写入方须在事务内与当前行核对。
  final String? provenCredentialFingerprint;

  /// 存在活动行或已退役身份时，只接受当前凭据或原设备钥匙的证明。
  void requireContinuity({
    required String? currentToken,
    required String? registeredKey,
  }) {
    if (currentToken != null &&
        currentToken.isNotEmpty &&
        provenCredentialFingerprint == _credentialFingerprint(currentToken)) {
      return;
    }
    if (registeredKey != null &&
        registeredKey.isNotEmpty &&
        registeredKey == deviceKeyFingerprint) {
      return;
    }
    throw const FushiPairIdentityConflict();
  }

  /// 对端提出的稳定身份。它只是查找键，写入方须确认归属。
  final String peerId;

  /// 本设备专属的长期访问凭据（confirm 派发，写库并回给该 client）。
  final String token;

  /// 对端自报展示名（可空）。
  final String? deviceName;

  /// 配对时对端来源 IP（诊断/展示，可空）。
  final String? remoteAddress;

  /// 本次配对是否授予「我的设备」资格：本会话审批选了「这是我的设备」**且** client 在
  /// confirm 里用设备私钥签过本会话、验签通过。扫码票据配对 / 旧 client 恒 false。
  final bool ownerDevice;

  /// 本次配对里验签通过的设备公钥指纹（`interconnectDeviceKeyFingerprint`）；client 没
  /// 证明设备钥匙时为 null。host 据此判断这台 peer 之后能不能被手动标成「我的设备」。
  final String? deviceKeyFingerprint;
}

/// 身份已被占用且本次会话未证明归属，不向请求方区分活动与已退役。
final class FushiPairIdentityConflict implements Exception {
  const FushiPairIdentityConflict();
}

/// Thrown by [FushiSyncServer.start] when the requested port is already bound
/// by another process. Carries the [port] so the UI can name it.
class SyncServerPortInUseException implements Exception {
  SyncServerPortInUseException(this.port);
  final int port;
  @override
  String toString() => 'SyncServerPortInUseException: port $port is in use';
}

/// True when [e] reports "address already in use": errno 98 (Linux),
/// 10048 (Windows WSAEADDRINUSE) or 48 (macOS), with a message fallback for
/// platforms that omit a numeric code.
bool isAddressInUseError(SocketException e) {
  final int? code = e.osError?.errorCode;
  if (code == 98 || code == 10048 || code == 48) return true;
  // Fall back to the message: cross-process conflicts carry an errno above,
  // but a same-process re-bind raises Dart's "shared flag" guard with no code,
  // and some platforms phrase EADDRINUSE without a numeric code.
  final String message = '${e.osError?.message ?? ''} ${e.message}'
      .toLowerCase();
  return message.contains('address already in use') ||
      message.contains('address in use') ||
      message.contains('only one usage of each socket address') ||
      message.contains('shared flag to bind');
}

/// 互联 host 唯一的请求路径形态：已 URL 解码、带前导 `/`。路由分发与鉴权中间件的
/// 豁免判定都只用它，两边不会对同一个请求看出两条不同的路径（`%2F` 等编码）。
///
/// 按名字寻址的库条目，名字里的 `%2F` 在解码前先换成不透明标识
/// （[LibraryItemAddress.canonicalize]）：解码后路径里的 `/` 就只有分隔符一种含义。
String canonicalRequestPath(shelf.Request r) =>
    Uri.decodeFull(LibraryItemAddress.canonicalize('/${r.url.path}'));

/// TODO-1215: dictionary media endpoint accepts these query token param
/// names (aligned with yomitan-api server). A browser <img> GET carries no
/// Authorization header, so it authenticates via ?token= instead.
const List<String> _kDictionaryMediaTokenParams = <String>[
  'token',
  'apiKey',
  'api_key',
  'key',
  'fushiApiKey',
  'fushi_api_key',
  // 旧名保留兼容（见 fushi_api_server.dart 的 _apiKeyParameterNames）。
  'yomitanApiKey',
  'yomitan_api_key',
];

// ── 跨域共享的顶层 helper（原 FushiSyncServer 的 private static；extension 体内看不到宿主类
//    的 static，故提到库顶层——对包外零可见性变化）。

bool _constantTimeEquals(Uint8List a, Uint8List b) {
  final len = a.length > b.length ? a.length : b.length;
  var result = a.length ^ b.length;
  for (var i = 0; i < len; i++) {
    result |= (i < a.length ? a[i] : 0) ^ (i < b.length ? b[i] : 0);
  }
  return result == 0;
}

/// host 当前有效凭据的一次性快照。所有鉴权与派生凭据校验都从同一份快照读；
/// 配对 / 吊销经 [FushiSyncServer.invalidatePeerTokenCache] 推进代际后整体作废。
/// 一代库连接的已配对凭据快照（惰性加载 + 单飞 + 代际）。[invalidate] 推进代际：在飞的加载结果读于
/// 作废之前，丢弃不写回。
final class _PeerCredentialCache {
  _CredentialSnapshot? snapshot;
  int generation = 0;
  Future<_CredentialSnapshot>? loading;

  void invalidate() {
    generation++;
    snapshot = null;
    loading = null;
  }
}

class _CredentialSnapshot {
  _CredentialSnapshot({
    required String sharedToken,
    required Set<String> peerTokens,
    required Set<String> legacyPeerTokens,
    required Set<String> extensionTokens,
    Map<String, String> peerIdByToken = const <String, String>{},
  }) : peerTokens = Set<String>.unmodifiable(peerTokens),
       peerIdByToken = Map<String, String>.unmodifiable(peerIdByToken),
       legacyPeerTokens = Set<String>.unmodifiable(legacyPeerTokens),
       extensionTokens = Set<String>.unmodifiable(extensionTokens),
       fingerprints = Set<String>.unmodifiable(<String>{
         _credentialFingerprint(sharedToken),
         for (final String t in peerTokens) _credentialFingerprint(t),
         for (final String t in legacyPeerTokens) _credentialFingerprint(t),
         for (final String t in extensionTokens) _credentialFingerprint(t),
       }),
       dictionaryMediaKeys = List<Uint8List>.unmodifiable(<Uint8List>[
         for (final String t in <String>{
           sharedToken,
           ...peerTokens,
           ...legacyPeerTokens,
           ...extensionTokens,
         })
           Uint8List.fromList(utf8.encode(dictionaryMediaKeyFor(t))),
       ]);

  /// 带稳定 deviceId 配上的设备 token：过普通鉴权，也过「已配对设备」门（`_pairedPeerIdentity`）。
  final Set<String> peerTokens;

  /// `legacy-` 行的 token（[kFushiLegacyPeerIdPrefix]）：只过普通鉴权（`_identifyCredential`），认得出是哪台设备、但不到已配对设备信任级。
  /// 只有 [FushiSyncServer.pairedPeerCredentialsProvider] 能区分出来。
  final Set<String> legacyPeerTokens;

  /// 签给浏览器扩展的 token（[kBrowserExtensionPeerIdPrefix]）：认得出是谁，但只到扩展自己那几个端点
  /// （[InterconnectCredentialScope.browserExtension]），不到已配对设备信任级。
  final Set<String> extensionTokens;

  /// 带稳定 deviceId 配上的设备 token → 它的 peerId（= 那台设备的同步设备 id）。只有
  /// [FushiSyncServer.pairedPeerCredentialsProvider] 给得出；设备备份命名空间据此认写入方是哪台设备
  /// （device_backup_scope.dart）。
  final Map<String, String> peerIdByToken;

  /// sha256hex(utf8(token))：共享 + peer + legacy + 扩展。供派生凭据记签发者用。
  final Set<String> fingerprints;

  /// 词典媒体作用域 key（[dictionaryMediaKeyFor]，utf8 字节）：共享 + peer + legacy + 扩展
  /// 各一份。`/api/media/dictionary` 的 query 凭据以 `fmk1.` 开头时逐个常量时间比对。
  final List<Uint8List> dictionaryMediaKeys;
}

String _credentialFingerprint(String token) =>
    sha256.convert(utf8.encode(token)).toString();

/// 词典媒体作用域 key 的方案名：`/api/extension/status` 以 `dictionaryMediaKey` 字段
/// 公布，扩展见到它才改发 [dictionaryMediaKeyFor] 派生的 key（BUG-4394）。
const String kDictionaryMediaKeyScheme = 'fmk1';

const String _kDictionaryMediaKeyLabel = 'fushi-dictionary-media-v1';

/// 由 [credential]（共享 token / 已配对设备 token）派生的词典媒体作用域 key：
/// `'fmk1.' + base64url(无填充)(HMAC-SHA256(key: utf8(credential), msg: utf8('fushi-dictionary-media-v1')))`。
///
/// 只换得到 `GET|HEAD /api/media/dictionary` 的 query 免 Basic 入口；签发凭据被吊销后，
/// 它不在当前凭据快照里，key 随之失效。扩展端同一定义在
/// `tools/browser-extension/dict-media-key.js`，两边逐字节一致。
String dictionaryMediaKeyFor(String credential) {
  final Digest mac = Hmac(
    sha256,
    utf8.encode(credential),
  ).convert(utf8.encode(_kDictionaryMediaKeyLabel));
  return '$kDictionaryMediaKeyScheme.'
      '${base64Url.encode(mac.bytes).replaceAll('=', '')}';
}

/// 把 [file] 的字节流式交给响应体，流结束（传完 / 对端断开取消订阅）后删它所在的
/// 临时目录。用 `async*` 的 `finally`：订阅被取消时同样执行。
Stream<List<int>> _streamThenDeleteDir(File file) async* {
  try {
    yield* file.openRead();
  } finally {
    try {
      await file.parent.delete(recursive: true);
    } catch (_) {
      // best-effort：临时目录清理失败不影响已发出的响应。
    }
  }
}

/// 库条目 id 是不是路径穿越：含 `..` **段**或反斜杠。按段判，名字里连着的点（`Wait... What`）
/// 不算。所有域共用这一处。
bool _isTraversalId(String id) => id.contains(r'\') || hasParentSegment(id);

String? _extractVideoId(String reqPath, String suffix) {
  const String prefix = '/api/library/videos/';
  final String fullSuffix = '/$suffix';
  if (!reqPath.startsWith(prefix)) return null;
  if (!reqPath.endsWith(fullSuffix)) return null;
  final String id = reqPath.substring(
    prefix.length,
    reqPath.length - fullSuffix.length,
  );
  if (id.isEmpty) return null;
  // 允许 `/`（bookUid 形如 video/xxx）；`Wait... What` 这类名字里的点不是穿越。
  if (_isTraversalId(id)) return null;
  return id;
}

/// 从请求 header 读一个 URL-encoded 值并解码（HTTP header 只收 ASCII，非 ASCII 值
/// 由 client 端 [Uri.encodeComponent] 编码）。缺失/空返回 null；解码失败退回原文。
/// 先读新名，读不到再读改名前的旧名（[interconnectHeaderNameCandidates]）。
String? _decodeHeaderValue(shelf.Request request, String name) {
  final String? raw = _interconnectHeaderValue(request, name);
  if (raw == null) return null;
  try {
    return Uri.decodeComponent(raw);
  } catch (_) {
    return raw;
  }
}

/// 读互联自定义 header 的原文：新名优先，缺失/空时回退改名前的旧名。
String? _interconnectHeaderValue(shelf.Request request, String name) {
  for (final String candidate in interconnectHeaderNameCandidates(name)) {
    final String? raw = request.headers[candidate];
    if (raw != null && raw.isNotEmpty) return raw;
  }
  return null;
}

/// [file] 是普通文件（跟随链接）则返回其长度，否则 / stat 失败返回 null。一次 async
/// stat 同时代替 `existsSync` + `lengthSync`（BUG-3756：host 路径上不留同步 stat）。
Future<int?> _regularFileLength(File file) async {
  try {
    final FileStat stat = await file.stat();
    return stat.type == FileSystemEntityType.file ? stat.size : null;
  } on FileSystemException {
    return null;
  }
}

/// [path] 指向的封面文件存在则返回，否则 null。async：视频 / 合集封面常和视频一起
/// 落在网络盘上，host 跑在 app 主 isolate 上，同步 existsSync 冷目录时会冻结全部
/// 端点与 UI（BUG-3756）。
Future<File?> _coverFile(String? path) async {
  if (path == null || path.isEmpty) return null;
  final File file = File(path);
  try {
    return await file.exists() ? file : null;
  } on FileSystemException {
    return null;
  }
}

/// MIME 推断收敛到 fushi_core 单一映射表 [mimeTypeForFilePath]（命名统一轮 G8）。
/// 旧本地 switch 副本缺 `.webp` → webp 封面按 application/octet-stream 下发，
/// 对端 WebView 拒绝内联渲染（BUG-1122）；查共享表后随表修复。保留薄 shim 供
/// 本文件既有调用方。
String _guessContentType(String filePath) => mimeTypeForFilePath(filePath);

/// 互联 host 的 TCP 监听范围。引擎此前只收一个 `allowLan` 布尔，无头端把 `bind`
/// 压成「是不是 127.0.0.1」，写了具体地址 / `::1` 的配置实际全网卡监听；现在边界
/// 处直接传类型化的范围，「是否只听本机」也只从这里判一次。
sealed class FushiListenScope {
  const FushiListenScope();

  /// 只听 127.0.0.1（`allowLan: false`）。
  const factory FushiListenScope.loopbackV4() = FushiListenLoopbackV4;

  /// `allowLan: true`：明文只听 anyIPv4；TLS 双栈 anyIPv6（`v6Only:false`），
  /// 绑不上回落 anyIPv4。
  const factory FushiListenScope.lan() = FushiListenLan;

  /// 精确绑定这一个地址（明文与 TLS 相同）；地址不在本机网卡上时启动失败，
  /// 不回落全网卡。
  const factory FushiListenScope.exact(InternetAddress address) =
      FushiListenExact;

  /// 只在本机回环上可达（不枚举网卡地址、不开 P2P 隧道）。
  bool get isLoopbackOnly;
}

/// 见 [FushiListenScope.loopbackV4]。
final class FushiListenLoopbackV4 extends FushiListenScope {
  const FushiListenLoopbackV4();

  @override
  bool get isLoopbackOnly => true;
}

/// 见 [FushiListenScope.lan]。
final class FushiListenLan extends FushiListenScope {
  const FushiListenLan();

  @override
  bool get isLoopbackOnly => false;
}

/// 见 [FushiListenScope.exact]。
final class FushiListenExact extends FushiListenScope {
  const FushiListenExact(this.address);

  final InternetAddress address;

  @override
  bool get isLoopbackOnly => address.isLoopback;

  /// [other] 是不是同一个地址（按类型 + 原始字节比，不依赖具体实现类的 `==`）。
  bool matches(InternetAddress other) =>
      other.type == address.type &&
      _sameBytes(other.rawAddress, address.rawAddress);

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// 只保留 [address] 这一条地址的网卡视图（精确监听时公布的地址集）。
final class _ListenAddressNic implements NetworkInterface {
  _ListenAddressNic(this._nic, this.addresses);

  final NetworkInterface _nic;

  @override
  final List<InterfaceAddress> addresses;

  @override
  String get name => _nic.name;

  @override
  int get index => _nic.index;
}

/// 互联 host 的 WebDAV 根目录名：[FushiSyncServer] 在宿主给的数据目录下拼这一段。
/// app 在 `<support>` 下（登记为 `AppStorageArea.interconnectSyncData`）。
const String kInterconnectSyncDataDirName = 'sync-data';

/// 互联 host 基目录下的视频来源指纹表文件名（[EngineStorageArea.videoFingerprints]，
/// 两个宿主的落点表都引用它）。
const String kInterconnectVideoFingerprintsFileName = 'video_fingerprints.json';

/// host 的传输层：明文 HTTP，或带自签证书的 HTTPS（证书指纹随配对载荷交给 client 做 TOFU 钉扎）。
/// 以前是两个可空参数 `securityContext` / `hostFingerprint`，两者是否同时给只靠调用方自觉。
sealed class FushiHostTransport {
  const FushiHostTransport();
}

/// 明文 HTTP（TLS 默认关）。
final class FushiHostPlainHttp extends FushiHostTransport {
  const FushiHostPlainHttp();
}

/// HTTPS：[securityContext] 透传给 `HttpServer.bindSecure`，[fingerprint] 是这张自签证书的 SHA-256
/// 指纹（`aa:bb:..` 形式）。
final class FushiHostHttps extends FushiHostTransport {
  const FushiHostHttps({
    required this.securityContext,
    required this.fingerprint,
  });

  final SecurityContext securityContext;
  final String fingerprint;
}

/// server 自己的几样内部件。生产上一律 [FushiHostInternals.production]；测试换成可控的（时钟、蓝光
/// 会话池、指纹计算、预热延时、网卡枚举）。以前它们是构造器上可省略的参数，网卡枚举还是 server 上一个
/// 公开可写的字段（`interfaceLister`），构造之后谁都能改。
@hostAssembly
final class FushiHostInternals {
  FushiHostInternals.production()
    : now = DateTime.now,
      blurayClipRelays = BlurayClipRelayPool(),
      videoFingerprints = VideoSourceFingerprint.instance,
      videoFingerprintWarmDelay = const Duration(minutes: 1),
      listNetworkInterfaces = _listNetworkInterfaces,
      deviceBackupQuotaBytes = kDeviceBackupQuotaBytes;

  @visibleForTesting
  const FushiHostInternals({
    required this.now,
    required this.blurayClipRelays,
    required this.videoFingerprints,
    required this.videoFingerprintWarmDelay,
    required this.listNetworkInterfaces,
    required this.deviceBackupQuotaBytes,
  });

  final DateTime Function() now;

  /// 蓝光标题分段的解密会话池。
  final BlurayClipRelayPool blurayClipRelays;

  /// `/fingerprint` 端点与后台预热共用的指纹计算（生产是进程单例，与本地制卡同一份在途去重与缓存）。
  final VideoSourceFingerprint videoFingerprints;

  /// 起服务后多久开始后台预热视频指纹（避开启动高峰）。
  final Duration videoFingerprintWarmDelay;

  /// 网卡枚举（地址集 / 配对链接里的网卡地址）。
  final Future<List<NetworkInterface>> Function() listNetworkInterfaces;

  /// 每台设备在设备备份命名空间里最多占多少字节（生产 [kDeviceBackupQuotaBytes]，测试给小值）。
  final int deviceBackupQuotaBytes;

  static Future<List<NetworkInterface>> _listNetworkInterfaces() =>
      NetworkInterface.list(includeLinkLocal: false);
}

@hostAssembly
class FushiSyncServer {
  FushiSyncServer({
    required String syncDataDir,
    required int port,
    required String token,
    required FushiListenScope listenScope,
    required this.host,
    required FushiHostTransport transport,
    required String deviceName,
    required FushiHostInternals internals,
  }) : syncDataDir = p.join(syncDataDir, kInterconnectSyncDataDirName),
       _blurayClipRelays = internals.blurayClipRelays,
       _videoFingerprintWarmDelay = internals.videoFingerprintWarmDelay,
       _videoFingerprints = internals.videoFingerprints,
       _listNetworkInterfaces = internals.listNetworkInterfaces,
       _deviceBackupQuotaBytes = internals.deviceBackupQuotaBytes,
       _videoFingerprintStore = VideoFingerprintStore(
         File(p.join(syncDataDir, kInterconnectVideoFingerprintsFileName)),
       ),
       _requestedPort = port,
       _token = token,
       _listenScope = listenScope,
       _transport = transport,
       _deviceName = deviceName,
       _now = internals.now {
    for (final InterconnectHostModule m in _modules.modules) {
      m.streamResolvers.forEach(_mediaStreams.registerResolver);
    }
  }

  /// 本 host 的装配：每个服务 / 钩子接没接都在这里。构造之后不可改，测试也一样——要换钩子就在装配里
  /// 给一个读可变状态的闭包，或者重建 server。
  final FushiHostAssembly host;

  final String syncDataDir;
  final int _requestedPort;
  final String _token;
  final FushiListenScope _listenScope;

  /// 明文 HTTP 或 HTTPS（[FushiHostTransport]）。
  final FushiHostTransport _transport;

  /// HTTPS 时透传给 HttpServer.bindSecure；明文时 null（TLS 默认关，Never break userspace）。
  SecurityContext? get _securityContext => switch (_transport) {
    FushiHostHttps(:final SecurityContext securityContext) => securityContext,
    FushiHostPlainHttp() => null,
  };

  /// TODO-961 M1: 本 host 自签证书的 SHA-256 指纹（aa:bb:.. 形式），仅在 TLS 开启
  /// 时非 null。配对成功响应回传给 client 做 TOFU 钉扎核对（首连记录）。
  String? get _hostFingerprint => switch (_transport) {
    FushiHostHttps(:final String fingerprint) => fingerprint,
    FushiHostPlainHttp() => null,
  };

  /// TODO-963 M2: host 自报展示名，/api/ping 回传给手动配对的 client 展示「你正在连
  /// 到 <name>」。空串 = 不报（client 回退用 IP）。
  final String _deviceName;

  /// 网卡枚举（[FushiHostInternals.listNetworkInterfaces]）。
  final Future<List<NetworkInterface>> Function() _listNetworkInterfaces;

  /// 每台设备的设备备份配额（[FushiHostInternals.deviceBackupQuotaBytes]）。
  final int _deviceBackupQuotaBytes;
  FushiRemoteLookupService? get _remoteLookupService =>
      host.remoteLookupService.valueOrNull;
  FushiRemoteMiningService? get _miningService =>
      host.miningService.valueOrNull;
  FushiRemoteHistoryService? get _historyService =>
      host.historyService.valueOrNull;
  LibraryHostModules? get _libraryModules => host.library.valueOrNull;
  FushiLibraryHostService? get _libraryService => _libraryModules?.library;

  /// 库连接身份（`library_generation.dart`）：库模块表交来的那个；没有库模块的 host 恒为 null、从不换代。
  Object? _libraryConnection() =>
      _libraryModules?.generation.connectionIdentity;

  /// server 上从库派生、跨请求存活的状态一律经它建：库换代后第一次取就收掉旧的、按新连接重建。
  LibraryBound<Object?, T> _libraryBound<T extends Object>({
    required T Function() build,
    required void Function(T stale) retire,
  }) => LibraryBound<Object?, T>(
    connection: _libraryConnection,
    build: (Object? _) => build(),
    retire: retire,
  );

  // 装配带进来的模块（前七个是服务器无条件登记的功能，装配只给它们的 host：没接时模块照样占住
  // 路径、回 404，不会落进 WebDAV 文件树）。它们与服务器自带的模块排成一张表（[_modules]，见
  // host_routes.part.dart）。
  late final MusicLibraryHostModule _musicModule = MusicLibraryHostModule(
    host.musicLibrary.valueOrNull,
    usesTls: () => usesTls,
    isOwner: (String token) async =>
        await sourceShareHost?.isOwnerDevicePeer(token) ?? false,
  );

  late final List<InterconnectHostModule>
  _injectedModules = <InterconnectHostModule>[
    MangaOcrInterconnectModule(host.mangaOcrJobs.valueOrNull),
    HostJobsInterconnectModule(host.hostJobs.valueOrNull),
    host.downloads.valueOrNull ?? AbsentInterconnectModule.downloads(),
    host.torrentEngine.valueOrNull?.call(
          () => _pairedPeerIdsByCredentialFingerprint(),
        ) ??
        AbsentInterconnectModule.torrentEngine(),
    host.subscriptions.valueOrNull ?? AbsentInterconnectModule.subscriptions(),
    HostAssistantInterconnectModule(host.assistant.valueOrNull),
    _musicModule,
    RemoteDebugInterconnectModule(host.remoteDebug.valueOrNull),
    ...host.modules,
    // 章级漫画进度（拍板 design-ic-manga-chapter-progress）是库服务的一个可选模块（同
    // [BookProgressBatchHost]），读模块表的那个槽位，不另设装配点。
    MangaChapterProgressInterconnectModule(
      host.library.valueOrNull?.mangaChapterProgress.valueOrNull,
      progressOnly:
          host.library.valueOrNull?.progressOnlyMangaChapters.valueOrNull,
    ),
  ];

  /// 互联端点表：服务器自带的各类功能与构造参数带进来的模块（漫画 OCR 任务、通用任务、代下载、BT 引擎、
  /// 订阅、助手、经 `modules` 注册的新功能如音乐库）。鉴权豁免、分发、能力位、流解析器都是对它的循环；
  /// 构造函数体里第一次读它，路由冲突 / 能力键冲突在构造时就报错。
  late final InterconnectModuleTable _modules = InterconnectModuleTable(
    _hostModules(_injectedModules),
  );

  /// 服务器本体各功能的「装没装 / 要不要 TLS」声明（每个功能一份，见 host_routes.part.dart）。
  late final _HostFeatures _features = _HostFeatures(this);

  /// 端点表本身，供从表派生的守卫读（哪些路由免 Basic、某条路径归谁）。
  @visibleForTesting
  InterconnectModuleTable get endpointTable => _modules;

  /// 截屏识字（`/api/ocr/screen` + capabilities `screenOcrV1`）。null = host 不提供，端点 404。
  ScreenOcrHost? get _screenOcr => host.screenOcr.valueOrNull;

  /// TODO-1215: dictionary media (gaiji/accent SVG, etc.) byte provider.
  /// Injected rather than depending on the FushiDicts singleton directly, so
  /// the server has no compile-time coupling to the dictionary engine and
  /// stays unit-testable. Returns null -> the media endpoint answers 404.
  ///
  /// 可以异步：宿主的词典引擎在它自己的 isolate 里，媒体字节是一条命令的回信，
  /// HTTP isolate 上不做词典 FFI。
  HostDictionaryMediaProvider? get _dictionaryMediaProvider =>
      host.dictionaryMediaProvider.valueOrNull;

  /// 词典名 → 该词典自带的 CSS（与 app 内弹窗 `window.dictionaryStyles` 同源）。查词
  /// 结果来自本机时，对端弹窗也必须用本机的词典样式渲染——对端未必装了同名词典，
  /// 装了也可能是另一个版本。null = 端点 404（老调用方 / 单测不接线）。
  HostDictionaryStylesProvider? get _dictionaryStylesProvider =>
      host.dictionaryStylesProvider.valueOrNull;

  /// 浏览器扩展直连本 host 时的弹窗外观（主题 / 语言 / 尺寸回写）。null = 字段省略、
  /// `/api/extension/popup-size` 404。
  ExtensionPopupAppearance? get _extensionPopupAppearance =>
      host.extensionPopupAppearance.valueOrNull;

  /// `/api/lookup/dictionary` 的 `stylesRevision` 门控用的样式快照（BUG-3425），按
  /// [_dictionaryStylesProvider] 返回的 map **身份**复用：词典集合不变就不重算指纹。
  RemotePopupDictionaryCss? _peerPopupDictionaryCss;
  FushiRemoteGameStreamService? get _gameStreamService =>
      host.gameStreamService.valueOrNull;
  VideoRemoteService? get _videoRemoteService =>
      host.videoRemoteService.valueOrNull;

  /// 偏好读侧（互联 host 的实时转码开关）。null = 调用方没接线（老调用方、单测），
  /// 按默认值走，行为与从前一致。
  PrefStore? get _prefs => host.prefs.valueOrNull;

  /// 视频指纹落盘缓存（拍板台 left3657）。放在 sync-data（WebDAV 根）的**上一级**，
  /// 不经 WebDAV 暴露给对端；起服务时挂到 [_videoFingerprints]。
  final VideoFingerprintStore _videoFingerprintStore;

  /// `/fingerprint` 端点与后台预热共用的指纹计算（默认进程单例
  /// [VideoSourceFingerprint.instance]，与本地制卡同一份在途去重与内存缓存）。
  final VideoSourceFingerprint _videoFingerprints;

  /// 起服务后多久开始后台预热视频指纹（避开启动高峰）。
  final Duration _videoFingerprintWarmDelay;
  Timer? _videoFingerprintWarmStart;

  /// 后台低优先级预热视频指纹；host 不提供媒体库时为 null。
  VideoFingerprintWarmer? _videoFingerprintWarmer;

  /// `/fingerprint` 端点发起、还没收尾的指纹计算（含 `wait=0` 转后台算的）。[stop]
  /// 等它们结束：每一个都开着视频文件、算完还写落盘缓存（BUG-5078 / BUG-5087）。
  final Set<Future<void>> _videoFingerprintWork = <Future<void>>{};

  /// 本次运行里 `/fingerprint` 端点发起 / 加入的指纹计算共用的取消信号：起服务时换新，
  /// 停机时取消（拍板台 host-stop-fingerprint-cancel）。
  VideoFingerprintCancellation _videoFingerprintCancel =
      VideoFingerprintCancellation();

  /// 停机收尾已开始（或还没起服务）：`/fingerprint` 端点不再开新的指纹计算。停机时
  /// 被 `close(force: true)` 留下的在途 handler 可能在 [stop] 排空登记之后才解析完文件，
  /// 没有这道闸它会在 [stop] 返回后再开视频文件（BUG-5078 / BUG-5087）。
  bool _videoFingerprintsClosed = true;
  final DateTime Function() _now;

  /// 单词音频 token（TTL 5 分钟 + BUG-908(a) 上限 128）与查词/制卡端点的 handler
  /// 正文都收在 [RemoteLookupRoutes]，与 FushiApiServer 共用一份。
  late final RemoteAudioTokenStore _audioTokens = RemoteAudioTokenStore(
    now: _now,
  );
  late final RemoteLookupRoutes _lookupRoutes = RemoteLookupRoutes(
    audioTokens: _audioTokens,
    lookup: _remoteLookupService,
    mining: _miningService,
    // BUG-4393：音频 id 记签发凭据（端点表把门产出的凭证指纹交给签发路由），取字节时对照当前快照
    // （吊销即连带作废）。
    issuerValid: _issuerStillValid,
  );

  /// 统一流票（视频、音乐曲目、MV 共用，设计 2026-11-23 §3.5）。
  ///
  /// 每张票记着签发时的库连接身份，库换代后别代的票在下一次签发 / 取流前被摘掉（[LibraryMediaStreams.prune]）。
  late final LibraryMediaStreams _mediaStreams = LibraryMediaStreams(
    now: _now,
    libraryConnection: _libraryConnection,
    onDrop: _onMediaStreamDropped,
  );

  /// 转码 HLS 分段的小 LRU（video-34），键含签发分段的流 token + 段号；token 作废
  /// （释放流票 / TTL / 上限淘汰 / 吊销）时连同它的段一起清掉。
  final TranscodeSegmentCache _transcodeSegments = TranscodeSegmentCache();

  /// 在途的 host 预取（转码 HLS 的「下一段」），按签发它的流 token 分组；预取结束
  /// （成功 / 失败 / 取消）即移出。seek 走远时作废没人等的旧预取，释放流票时连同
  /// 已被前台请求合流的一起取消。
  final Map<String, List<_TranscodePrefetch>> _transcodePrefetches =
      <String, List<_TranscodePrefetch>>{};

  /// 在途预取的完成信号（测试等它们收尾用）。
  final Set<Future<void>> _transcodePrefetchRuns = <Future<void>>{};

  /// 源文件平均码率（bps）的探测缓存，键 = 路径 + 大小 + 修改时间（文件被替换即
  /// 失效）。`/streamurl` 下发给 client 的「自动」档判据用，ffprobe 每个文件只跑一次。
  final Map<String, int?> _sourceBitrateCache = <String, int?>{};

  /// 远端原盘的共享会话（`disc_share_routes.dart`）：token 在路径里，按空闲续期。
  /// 会话绑着库里那部视频的盘路径，按库连接身份建与失效：库换代即整表作废。
  late final LibraryBound<Object?, DiscShareTokenStore> _discShares =
      _libraryBound<DiscShareTokenStore>(
        build: () => DiscShareTokenStore(now: _now),
        retire: (DiscShareTokenStore stale) => stale.clear(),
      );

  /// 蓝光标题分段的解密会话（按流 token 复用，空闲回收；见 [BlurayClipRelayPool]）。
  final BlurayClipRelayPool _blurayClipRelays;

  /// BUG-908(d)：WebDAV 写操作（PUT / MKCOL / DELETE）的按路径串行闸门。key 是目标
  /// 文件系统绝对路径，value 是该路径上最近一次写的完成 future。新的写先 await 同一
  /// 路径上前一次写的 future 再执行——同一路径的写串行、不同路径可并行。读操作
  /// （PROPFIND / GET / HEAD）不入闸。仅单路径链式 await、绝不嵌套持锁，故无死锁。
  final Map<String, Future<void>> _davWriteChain = <String, Future<void>>{};

  /// TODO-961 M1：进行中的 v2 配对会话（pair/v2 创建、pair/v2/confirm 消费）。
  /// 内存态、不落盘；server 重启即清空（半截配对作废，安全侧）。
  final Map<String, FushiPairSession> _pairSessions =
      <String, FushiPairSession>{};

  /// TODO-961 M3：PIN 爆破限速器。按来源（IP，IPv6 按 /64；隧道按 NodeId。不认自报
  /// deviceId，BUG-4391）聚合 PIN 校验失败；同一来源在滑动窗口内累计到阈值即锁定退避一段时间，期间 confirm
  /// 直接被拒（不再触碰 PIN 比对）。粒度选「来源」而非「会话」的理由见
  /// [FushiPinRateLimiter] 文档：[FushiPairSession.consumed] 已让单会话只能撞一次，
  /// 真正的爆破面是不断开新会话逐个撞——只有按来源聚合才挡得住。纯内存态，随
  /// [_prunePairSessions] 一并 prune 防泄漏；server 重启即清空。
  final FushiPinRateLimiter _pinRateLimiter = FushiPinRateLimiter();

  /// BUG-4391：按来源类别的 PIN 失败总预算。换来源（IPv6 前缀、多台机器）绕得过
  /// [_pinRateLimiter]，绕不过这里；分类别是为了公网被刷锁时局域网 / 隧道照常配对。
  final Map<FushiPairOriginClass, FushiPinFailureBudget> _pinBudgets =
      <FushiPairOriginClass, FushiPinFailureBudget>{
        for (final FushiPairOriginClass c in FushiPairOriginClass.values)
          c: FushiPinFailureBudget(),
      };

  /// 当前因 PIN 失败过多而锁定的来源类别及各自的解锁时刻（BUG-4391）；只含锁定中的。
  Map<FushiPairOriginClass, DateTime> get pairingLockouts {
    final DateTime now = _now();
    return <FushiPairOriginClass, DateTime>{
      for (final MapEntry<FushiPairOriginClass, FushiPinFailureBudget> e
          in _pinBudgets.entries)
        if (e.value.isLockedOut(now)) e.key: e.value.lockedUntil!,
    };
  }

  /// 管理员解除配对锁定（BUG-4391）：清掉全部类别预算与按来源的限速记录。
  void resetPairingLockout() {
    for (final FushiPinFailureBudget b in _pinBudgets.values) {
      b.reset();
    }
    _pinRateLimiter.reset();
  }

  HttpServer? _server;

  /// Interactive pairing approval. When a client POSTs /api/pair, the server
  /// asks the host UI via this callback (Bluetooth-style "device X wants to
  /// pair — allow?") and only hands out [_token] when it resolves true. While
  /// null (no UI wired), every pairing request is refused, so the raw token is
  /// never handed out without a deliberate human approval on the host device.
  HostPairApproval? get onPairRequest => host.onPairRequest.valueOrNull;

  /// TODO-961 M1: host 生成 6 位 PIN 并喂给审批弹窗显示的供给器。pair/v2 创建会话时
  /// 调用一次拿到本会话 PIN（同一 PIN 显示给用户、又用于 confirm 时重算比对）。
  /// null（无 UI 接线）时 server 自行用 [FushiPairingProtocol.generatePin] 兜底。
  ///
  /// 只在 pinRequired 的非票据会话上、来源锁定检查之后调用；返回值写进会话并经
  /// [FushiPairRequest.pin] 交给 [onPairRequest]。它只是**供给器**：宿主不得借它
  /// 存「当前 PIN」之类的共享状态——并发会话会互相覆盖（BUG：PIN 单槽被他人顶掉）。
  HostPairPinSupplier? get onPairPinGenerated =>
      host.onPairPinGenerated.valueOrNull;

  /// TODO-961 M1: host 偏好「LAN 自动发现也要 PIN」的供给器（默认 false=自家免）。
  /// 注入而非直读 DB，保持 server 对存储层无依赖、可单测。
  HostLanRequiresPin? get lanRequiresPinProvider =>
      host.lanRequiresPinProvider.valueOrNull;

  /// BUG-4390：回环 TCP 对端（127/8、::1）是否算局域网来源。app 保持 true（同机
  /// 多实例 / 本机联调）；无头端设 false——经回环进来的几乎都是本机反代 / 穿透
  /// （frp TCP 模式不加转发头），把它当 LAN 会让公网请求免 PIN。
  bool get loopbackPeerIsLan => host.loopbackPeerIsLan;

  /// BUG-4391：pinRequired 会话的 [onPairRequest] 批准是不是人点的。app 是（弹审批框），
  /// 无头端不是（自动放行、PIN 本身就是人因）。人工批准过的会话不会被会话上限淘汰——
  /// 攻击者没法不经主人点头就占住它们；自动批准的会话则谁都能刷出来，必须可淘汰。
  bool get pinApprovalIsManual => host.pinApprovalIsManual;

  /// BUG-4390：可信反代地址（IP / CIDR）供给器，每请求现读；null = 没有。TCP 对端
  /// 命中时才读转发头里的真实来源，**只**用于限速键与展示 IP，不让任何请求变回局域网
  /// （带转发头的请求恒按公网）。条目非法时按空集处理——校验在配置加载处做。
  HostTrustedProxies? get trustedProxiesProvider =>
      host.trustedProxiesProvider.valueOrNull;

  /// TODO-1330 / BUG：pinRequired 会话的 client 提交了 confirm（PIN 已被对方读到并
  /// 用于算 proof）时回调一次，让 host UI 关掉那个「一直显示 PIN、等对方输入」的审批
  /// 弹窗。修的是「host 点允许即关窗抹掉 PIN → client 还没输就看不到 PIN」的时序死锁：
  /// host 点允许后弹窗改为常驻显示 PIN，直到本回调（或用户手动关 / TTL 超时）才收起。
  /// 免 PIN 会话不涉及（本就没有常驻 PIN 弹窗），故仅 pinRequired 分支触发。
  /// 参数是被解决的会话 id（= [FushiPairRequest.sessionId]）：宿主只收起该会话的
  /// 弹窗 / pending 条目，别的会话的 confirm / 过期不得收起它。
  HostPairSessionResolved? get onPairSessionResolved =>
      host.onPairSessionResolved.valueOrNull;

  /// TODO-961 M1b: confirm 成功后把新派发的 per-peer 凭据交给 host 落库（写
  /// `fushi_paired_peers` 表）。注入而非直连 DB，保持 server 存储层无依赖、可单测。
  /// null（未接线，如纯协议单测）时 confirm 回退派发共享 [_token]，不落 per-peer 行
  /// ——既有 pair_v2 行为零变化（Never break userspace）。
  HostPeerPaired? get onPeerPaired => host.onPeerPaired.valueOrNull;

  /// 已鉴权的对端经 WebDAV 成功写入（PUT）或删除（DELETE）了同步目录里的一个文件后回调，
  /// 参数是相对 [syncDataDir] 的路径（`/` 分隔，如 `fushi-data/fushi-srs/<profile>/v2/devices/<id>/head-…json`）。
  /// host 自己也参与同一套资产协议时（复习同步：app 作为 host 直接读写这块目录）据此去抖触发
  /// 一轮本机同步。host 经本机文件系统写，不走这里，所以不会自己触发自己。
  HostClientWrite? get onClientWrite => host.onClientWrite.valueOrNull;

  /// 同 [onClientWrite]，只在写入（PUT）成功时回调，并带上写入方那台设备的 token
  /// （[InterconnectCaller.deviceToken]：已配对设备的专属口令或 `legacy-` 行 token，都是每台设备一枚；共享
  /// token 分不出是谁，为 null）。host 据此认出是配对表里的哪一行写的（复习同步：没自报名字的设备用对端名
  /// 补全，devices.rs）。
  HostClientUpload? get onClientUpload => host.onClientUpload.valueOrNull;

  /// 复习同步的「有新段」通知（`GET /api/srs/changes` 长轮询，srs_change_feed.dart）。对端写进 `fushi-srs/`
  /// 时这里自己 bump；host 自己的复习数据发布到本机目录后由 app 调 [notifySrsChanged]。
  final SrsChangeFeed srsChanges = SrsChangeFeed();

  /// host 自己的复习数据刚发布到本机同步目录（app 侧在本机目录一轮上传了段之后调）。
  void notifySrsChanged() => srsChanges.bump();

  /// host 自己此刻是否已加入复习同步 v2（[kSrsSyncStatusPath]，BUG-4320），每个请求现读。app 装配为「首次 v2 同步已
  /// 确认」；null（无头服务端 / 旧调用方 / 单测：没有首次确认这一步）→ 端点 404，客户端按「不报告」处理。
  HostSrsSync2Joined? get srsSync2Joined => host.srsSync2Joined.valueOrNull;

  /// TODO-961 M1b: 供给当前全部未吊销的 per-peer token（auth 校验入站请求时，除共享
  /// [_token] 外接受任一 peer token）。注入而非直连 DB。首次 auth 时惰性加载并缓存；
  /// [invalidatePeerTokenCache] 在配对/吊销后清缓存促其下次重载。null 时只认共享 token。
  HostPairedPeerTokens? get pairedPeerTokensProvider =>
      host.pairedPeerTokensProvider.valueOrNull;

  /// BUG-4393：供给全部未吊销的已配对设备凭据（peerId → token）。优先于
  /// [pairedPeerTokensProvider]：peerId 以 [kFushiLegacyPeerIdPrefix] 开头的 token
  /// 只过普通鉴权（与共享 token 同权），[kBrowserExtensionPeerIdPrefix] 开头的只到浏览器扩展的端点，
  /// 其余还过只认已配对设备的敏感服务门。归类见 [interconnectPeerKindOf]。
  /// 缓存 / 失效语义同 [pairedPeerTokensProvider]。
  HostPairedPeerCredentials? get pairedPeerCredentialsProvider =>
      host.pairedPeerCredentialsProvider.valueOrNull;

  /// 「跟随已配对设备自动登录 Fushi 账户」的 host 能力（app 装配，见
  /// `interconnect_leaderboard_link.dart`）。null（旧调用方 / 无头服务端 / 单测）→
  /// 端点 404、`/api/capabilities` 不声明，行为同升级前。
  InterconnectLeaderboardLinkHost? get leaderboardLinkHost =>
      host.leaderboardLinkHost.valueOrNull;

  /// 互联「来源共享」的 host 侧（`interconnect_source_share.dart`）：把用户自配的服务器
  /// 来源与已装插件共享给「我的设备」。null（无头服务端 / 单测）→ 端点 404、能力位不声明。
  InterconnectSourceShareHost? get sourceShareHost =>
      host.sourceShareHost.valueOrNull;

  /// 互联「插件中继」的 host 侧（`interconnect_plugin_relay.dart`）：替没有插件运行时的
  /// 「我的设备」代跑本机的音乐 / 歌词插件并转发媒体。null（无头服务端 / 单测 / 本机没有插件
  /// 运行时）→ 端点 404、能力位不声明。
  InterconnectPluginRelayHost? get pluginRelayHost =>
      host.pluginRelayHost.valueOrNull;

  /// 插件中继的流票（进程内，不持久化：重启后 client 起播时重新解析一张）。
  final InterconnectPluginRelayTickets _pluginRelayTickets =
      InterconnectPluginRelayTickets();

  /// 远程复习库（docs/specs/2026-11-01-srs-remote-review-design.md）：每个请求现取，复习模块关着时回 null →
  /// 端点 503 `unavailable`（V2）/ 404（V1）、`/api/capabilities` 不声明 [kSrsRemoteStoreCapabilityV2] /
  /// [kSrsRemoteStoreCapability]。开着时两个都声明：V2 是真端点，V1 只是拒绝桩（D31，srs_remote_generation.dart）。
  HostSrsRemoteStore? get srsRemoteStoreProvider =>
      host.srsRemoteStoreProvider.valueOrNull;

  /// 「互联主机」AI 提供商的主机侧（反馈 M8KvhMTHVS，`ai/ai_relay.dart`）：已配对设备把
  /// 补全交给本机，用本机的提供商执行，key 不出本机。每个请求现取本机的 AI 设置；开关
  /// 每个请求现读 [_prefs]（[readInterconnectAiRelayEnabled]）。null（旧调用方 / 单测）
  /// → `/api/ai/relay/*` 404、能力位不声明 [kAiRelayCapability]，客户端据 404 报「主机
  /// 版本太旧」。
  HostAiRelaySettings? get aiRelaySettings => host.aiRelaySettings.valueOrNull;

  /// 主机执行补全用的客户端（测试注入假上游）；null = 默认 [AiChatClient]。
  HostAiRelayClientFactory? get aiRelayClientFactory =>
      host.aiRelayClientFactory.valueOrNull;

  AiRelayHostService? _aiRelayService;

  AiRelayHostService? get _aiRelay {
    final AiSettingsSource Function()? settings = aiRelaySettings;
    if (settings == null) return null;
    return _aiRelayService ??= AiRelayHostService(
      settings: settings,
      clientFactory: aiRelayClientFactory,
    );
  }

  bool get _aiRelayAdvertised =>
      aiRelaySettings != null && readInterconnectAiRelayEnabled(_prefs);

  /// 本 host 的稳定设备 id（与 LAN 广播 TXT `id=` 同值）。非 null 时
  /// `/api/ping`（无鉴权）回传 `hostId` 供 client 选路时核对身份；地址集走需鉴权的
  /// `/api/host/addresses`（`{hostId, addresses}`），不进 capabilities。client 据此把
  /// 同一台 host 的多条地址归为一组、自动学习新地址
  /// （docs/specs/2026-09-28-interconnect-remote-reach.md §1）。null（老调用方 /
  /// 单测）→ 不回传、`/api/host/addresses` 404，client 行为同升级前。
  String? get hostId => host.hostId.valueOrNull;

  /// 「立即给这个视频补字幕」（`POST /api/library/videos/<id>/subtitle/backfill`）。
  /// 服务本体是引擎的 `VideoSubtitleBackfillService`（media/video/subtitle/），app 与
  /// 无头服务端各自装配字幕来源后注入。null（单测 / 旧调用方）= 这个功能没装：端点表回
  /// 404 `not_available`，能力位 `videoSubtitleBackfill=false`（两处读同一份功能声明）。
  VideoSubtitleBackfillRunner? get videoSubtitleBackfill =>
      host.videoSubtitleBackfill.valueOrNull;

  /// 图形字幕整轨回传（`GET /api/library/videos/<id>/graphicsubtitle`）用的抽取实现。
  /// 由装配方注入（app 与无头服务端都注入引擎的
  /// `InterconnectGraphicSubtitleExporter`，见 `interconnect_graphic_subtitle_export.dart`）——null = 这个功能没装：端点表回 404 `not_available`，能力位 `videoGraphicSubtitleTrack=false`（两处读同一份功能声明），client 的
  /// 图形字幕时间表退回边播边记。见 `graphic_subtitle_track_export.dart`。
  GraphicSubtitleTrackExporter? get graphicSubtitleTrackExporter =>
      host.graphicSubtitleTrackExporter.valueOrNull;

  /// 远程更新本机 app（`GET/POST /api/host/update`，反馈 Pp8XPyve0N）。实现是各平台
  /// app 的现有自更新流程，无头服务端是 `ServerSelfUpdater`；null 时端点 404、能力位
  /// `hostUpdate=false`。
  HostSelfUpdater? get hostSelfUpdater => host.hostSelfUpdater.valueOrNull;

  /// 触发远程更新的一次性 nonce（GET 签发、POST 核销）。
  late final HostUpdateNonceStore _hostUpdateNonces = HostUpdateNonceStore(
    now: _now,
  );

  /// 用户在 host 上填的公网 / 反代 / DDNS 地址（每次 `/api/host/addresses` 实时读）。
  HostPublicUrls? get publicUrlsProvider => host.publicUrlsProvider.valueOrNull;

  /// 网卡之外的附加地址（P2P 节点等），每次 `/api/host/addresses` 实时读。
  HostExtraAddresses? get extraAddressesProvider =>
      host.extraAddressesProvider.valueOrNull;

  /// 当前有效的一次性配对票据（同时只有一张：重新打开二维码即作废旧的）。
  FushiPairTicket? _pairTicket;

  /// 签发一次性配对票据（host 屏上显示二维码 / 复制链接时调用），旧票据随之作废。
  /// secret 为 24 字节随机数（192 bit），代替 PIN 进 HMAC，不可爆破。
  FushiPairTicket issuePairTicket({Duration ttl = const Duration(minutes: 5)}) {
    final FushiPairTicket ticket = FushiPairTicket(
      id: FushiPairingProtocol.generateNonce(),
      secret: FushiPairingProtocol.generateNonce(),
      expiresAt: _now().add(ttl),
    );
    _pairTicket = ticket;
    return ticket;
  }

  /// 关掉二维码时调用：票据立即作废，已凭票据开出、还没 confirm 的会话一并作废。
  void revokePairTicket() {
    _pairTicket = null;
    _pairSessions.removeWhere(
      (String _, FushiPairSession s) => s.ticketId != null,
    );
  }

  /// 组装配对链接（二维码 / 复制链接 / NFC 贴纸共用）。[ticket] 为 null 时是不带
  /// 票据的长期链接（贴纸）。没有 hostId 的 host 无从被分组，抛 [StateError]。
  Future<FushiPairLink> buildPairLink({FushiPairTicket? ticket}) async {
    final String? id = hostId;
    if (id == null) throw StateError('host id not configured');
    return FushiPairLink(
      hostId: id,
      addresses: await _hostAddresses(),
      deviceName: _deviceName.isEmpty ? null : _deviceName,
      fingerprint: _hostFingerprint,
      ticketId: ticket?.id,
      ticketSecret: ticket?.secret,
    );
  }

  /// 本 host 当前可公布的地址集。仅本机监听时不枚举网卡——公布网卡地址等于告诉
  /// client 一堆连不上的地址；但 `publicUrls`（本机反代 / 穿透的对外地址）与
  /// `extra`（P2P）不经网卡监听口，照样可达，照常公布（BUG-4391：VPS 上
  /// `bind: 127.0.0.1` + 反代的无头端签发的配对链接否则一个地址都没有）。
  Future<List<InterconnectHostAddress>> _hostAddresses() async {
    if (_server == null) return const <InterconnectHostAddress>[];
    return listInterconnectHostAddresses(
      port: port,
      tls: _securityContext != null,
      publicUrls:
          await (publicUrlsProvider?.call() ??
              Future<List<String>>.value(const <String>[])),
      extra:
          extraAddressesProvider?.call() ?? const <InterconnectHostAddress>[],
      interfaceLister: listensBeyondLoopback
          ? _listenedInterfaces
          : () async => const <NetworkInterface>[],
    );
  }

  /// 网卡地址里真正有监听口的那些：精确监听时只剩那一条地址，其余照常。
  Future<List<NetworkInterface>> _listenedInterfaces() async {
    final List<NetworkInterface> nics = await _listNetworkInterfaces();
    final FushiListenScope scope = _listenScope;
    if (scope is! FushiListenExact) return nics;
    return <NetworkInterface>[
      for (final NetworkInterface nic in nics)
        if (nic.addresses.any(scope.matches))
          _ListenAddressNic(nic, <InterfaceAddress>[
            for (final InterfaceAddress a in nic.addresses)
              if (scope.matches(a)) a,
          ]),
    ];
  }

  /// 已配对凭据快照（避免每个请求打一次 DB），按库连接身份建与失效：配对表在库里，库换代后旧库的
  /// token 不该继续过鉴权、新库里的设备也不该等到下一次配对 / 吊销才认得（`library_generation.dart`）。
  /// 配对新增 / 吊销经 [invalidatePeerTokenCache] 作废当前这一份。
  late final LibraryBound<Object?, _PeerCredentialCache> _peerCredentials =
      _libraryBound<_PeerCredentialCache>(
        build: _PeerCredentialCache.new,
        retire: (_PeerCredentialCache stale) => stale.invalidate(),
      );

  bool get isRunning => _server != null;

  /// 是否以 HTTPS 对外服务（P2P 地址据此带 `?tls=1`）。
  bool get usesTls => _securityContext != null;
  int get port => _server?.port ?? _requestedPort;

  /// 实际监听的地址（未运行时 null）。启动日志打这个，而不是配置值。
  InternetAddress? get boundAddress => _server?.address;

  /// 监听口是否在本机回环之外可达（据此公布网卡地址、决定能否开 P2P 隧道）。
  bool get listensBeyondLoopback => !_listenScope.isLoopbackOnly;

  static String generateToken() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return base64Url.encode(bytes);
  }

  Future<void> start() async {
    if (_server != null) return;
    // The WebDAV root maps to [syncDataDir]; materialise it up front so a
    // freshly enabled server answers PROPFIND on '/' with a 207 (an empty
    // collection) instead of a 404. The client's reachability probe PROPFINDs
    // the root and gates every other op — including the MKCOL that would
    // otherwise lazily create this dir — so without this a reachable,
    // correctly-authenticating host is reported as "No reachable Fushi server
    // address", a chicken-and-egg deadlock that never bootstraps (BUG-035).
    // Deliberately outside the bind try/catch below: a read-only/permission
    // failure here should fail-fast and bubble to the caller's error handling
    // (sync_settings_schema._startServer catch-all) rather than masquerade as a
    // port-in-use error — and since it runs before serve(), a failure leaves no
    // half-bound socket to roll back.
    await Directory(syncDataDir).create(recursive: true);
    final shelf.Handler handler = _buildHandler();
    try {
      _server = await _bindListener(handler);
      _startVideoFingerprintWarmup();
    } on SocketException catch (e) {
      if (isAddressInUseError(e)) {
        throw SyncServerPortInUseException(_requestedPort);
      }
      rethrow;
    }
  }

  /// 慢请求 / 请求频率进诊断日志（app 当 host 时本 isolate 就是 UI isolate，
  /// 慢请求就是用户看到的卡顿）。
  final HostRequestObserver _requestObserver = HostRequestObserver(
    log: (String line) =>
        engineLog.logDiagnostic('FushiSyncServer.requests', line),
  );

  shelf.Handler _buildHandler() => const shelf.Pipeline()
      .addMiddleware(_requestObserver.middleware())
      .addMiddleware(_gzipTextMiddleware())
      .addMiddleware(_conditionalJsonMiddleware())
      .addMiddleware(bodyLimitMiddleware())
      .addHandler(_handleRequest);

  shelf.Handler? _inProcessHandler;

  /// 进程内调用互联 API：与网络请求同一条 pipeline（鉴权、路由、错误码一致），
  /// 以 host token 的身份通过 Basic 鉴权。
  ///
  /// 只给**已鉴权的可信进程内调用方**用——无头服务端的 admin API 先验过
  /// admin_token，再经它让管理员用到「只对已配对 peer 开放」的库 / 刮削 / 进度
  /// 等接口，不必另写一套同功能路由。配对路由依赖对端地址，不走这里：调用方
  /// 负责挡掉（见 fushi_server 的 `/api/admin/host/*`）。
  Future<shelf.Response> handleInProcess(shelf.Request request) async {
    final shelf.Handler handler = _inProcessHandler ??= _buildHandler();
    final String basic = base64Encode(utf8.encode('admin:$_token'));
    return handler(
      request.change(
        headers: <String, String>{'authorization': 'Basic $basic'},
      ),
    );
  }

  /// P2P 隧道的信任区监听口（docs/specs/2026-09-28-interconnect-remote-reach.md §5）。
  HttpServer? _p2pServer;

  /// 为 P2P 隧道单独开一个 loopback 监听口，与主监听口同一个 handler，但请求带
  /// `fushi.zone = p2p` 标记。隧道流量在 host 看来来自 127.0.0.1——不单独标出来，
  /// 配对判据会把它当「本机 / 局域网」免 PIN，任何拿到 NodeId 的人都能配上。
  /// 返回监听端口（重复调用返回同一个）。同样起 TLS：隧道里仍是端到端钉扎的
  /// 自签证书，与直连同一套信任。
  ///
  /// [peerResolver]：监听口上一条连接的对端端口 → 隧道对端 NodeId。原生隧道把每条流转发成一条到本
  /// 监听口的 TCP 连接并登记其源端口（`fp2p_host_peer`）。它跟着监听口的生命周期走：开口时给，
  /// [stopP2pListener] 时清，没有「口开着、解析器另行赋值」的写口。
  Future<int> startP2pListener({
    required String? Function(int remotePort) peerResolver,
  }) {
    _p2pPeerResolver = peerResolver;
    final HttpServer? existing = _p2pServer;
    if (existing != null) return Future<int>.value(existing.port);
    return _p2pStarting ??= _bindP2pListener().whenComplete(
      () => _p2pStarting = null,
    );
  }

  Future<int>? _p2pStarting;

  /// 当前隧道监听口的对端解析器（[startP2pListener] 给，[stopP2pListener] 清）。
  String? Function(int remotePort)? _p2pPeerResolver;

  /// 本请求的隧道对端 NodeId（查不到 → null）。
  String? _resolveTunnelPeer(shelf.Request request) {
    final String? Function(int remotePort)? resolve = _p2pPeerResolver;
    final Object? info = request.context['shelf.io.connection_info'];
    if (resolve == null || info is! HttpConnectionInfo) return null;
    return resolve(info.remotePort);
  }

  /// 主机已停就拒绝；bind 期间主机被停（[stop] 在 await 之间落地）就把刚绑上的
  /// 口立刻关掉——否则留下一个挂着完整 handler 的孤儿监听口，iroh 继续把公网流量
  /// 转进来，「主机已关闭」之后对端仍能访问库（审查问题 5）。
  Future<int> _bindP2pListener() async {
    if (_server == null) throw StateError('sync server is not running');
    final shelf.Handler inner = _buildHandler();
    final HttpServer server = await shelf_io.serve(
      (shelf.Request request) {
        final String? peer = _resolveTunnelPeer(request);
        return inner(
          request.change(
            context: <String, Object>{
              kFushiRequestZone: 'p2p',
              if (peer != null) kFushiP2pPeer: peer,
            },
          ),
        );
      },
      InternetAddress.loopbackIPv4,
      0,
      securityContext: _securityContext,
    );
    if (_server == null) {
      await server.close(force: true);
      throw StateError('sync server stopped while binding the P2P listener');
    }
    _p2pServer = server;
    return server.port;
  }

  Future<void> stopP2pListener() async {
    _p2pPeerResolver = null;
    final Future<int>? starting = _p2pStarting;
    if (starting != null) {
      // 在飞的 bind 落地后再关，免得它在我们关完之后才把口挂上。
      await starting.then<void>((_) {}, onError: (Object _) {});
    }
    final HttpServer? server = _p2pServer;
    _p2pServer = null;
    await server?.close(force: true);
  }

  /// 仅本机 → loopback v4。精确地址 → 只绑该地址。允许 LAN → IPv6 双栈（`::`、`v6Only:false`，同一个端口
  /// 同时收 v4 与 v6）：国内家宽普遍没有公网 v4 却有公网 v6，只监听 v4 等于把这
  /// 条最便宜的直连路堵死。v4 对端在双栈 socket 上报成 `::ffff:a.b.c.d`，由
  /// [FushiPairingProtocol.unmapIPv4MappedAddress] 还原。
  ///
  /// 系统禁用了 IPv6（内核关掉 / 容器无 v6 栈）时 `::` 根本绑不上，这是平台能力
  /// 边界，回落只监听 v4——行为与升级前一致。端口被占不在此回落：它在 v4 上同样会
  /// 撞，交给调用方报 [SyncServerPortInUseException]。
  Future<HttpServer> _bindListener(shelf.Handler handler) async {
    final FushiListenScope scope = _listenScope;
    switch (scope) {
      case FushiListenLoopbackV4():
        return shelf_io.serve(
          handler,
          InternetAddress.loopbackIPv4,
          _requestedPort,
          securityContext: _securityContext,
        );
      case FushiListenExact(:final InternetAddress address):
        // 精确监听：绑不上（地址不在本机 / 端口被占）照常抛，不回落全网卡。
        return shelf_io.serve(
          handler,
          address,
          _requestedPort,
          securityContext: _securityContext,
        );
      case FushiListenLan():
        break;
    }
    // 明文 host 维持升级前的只监听 v4（在 NAT 之后）：双栈会让它在全局 IPv6 上
    // 直接对公网可达，token 与数据明文跑在公网上，用户却没有任何开关。开了 TLS
    // 才双栈——此时公网上的对端也只能经指纹钉扎的 TLS 进来。
    if (_securityContext == null) {
      return shelf_io.serve(handler, InternetAddress.anyIPv4, _requestedPort);
    }
    try {
      return await shelf_io.serve(
        handler,
        InternetAddress.anyIPv6,
        _requestedPort,
        securityContext: _securityContext,
      );
    } on SocketException catch (e) {
      if (isAddressInUseError(e)) rethrow;
      engineLog.logDiagnostic(
        'FushiSyncServer.bind',
        'IPv6 dual-stack bind failed, IPv4 only: $e',
      );
      return shelf_io.serve(
        handler,
        InternetAddress.anyIPv4,
        _requestedPort,
        securityContext: _securityContext,
      );
    }
  }

  /// 导出包缓存（epub/词典/有声书/本地音频 GET 的 Range 续传字节稳定性基础）。
  ///
  /// 键是库里的对象 id，按库连接身份建与失效：库换代后同一个 id 可能是另一本书 / 另一部词典，旧缓存连同
  /// 落盘的包一起收掉，在飞的旧导出打完即丢（[ExportPackageCache.dispose]）。
  late final LibraryBound<Object?, ExportPackageCache> _exportCache =
      _libraryBound<ExportPackageCache>(
        build: ExportPackageCache.new,
        retire: (ExportPackageCache stale) => unawaited(stale.dispose()),
      );

  /// 答应过 client 的有声书增量包（`POST …/partial-package`）。不必随库换代清：下载时按
  /// 当时库里的书现打，书不在了就是 404。
  final AudiobookPartialPlans _audiobookPartialPlans = AudiobookPartialPlans();

  Future<void> stop() async {
    final HttpServer? main = _server;
    // 先摘主句柄：在飞的隧道口 bind 落地时据此发现主机已停并自行关掉。
    _server = null;
    await stopP2pListener();
    await main?.close(force: true);
    await _blurayClipRelays.closeAll();
    // 停机收尾只摘已经建好的那一份，不读库连接（此刻库可能已关）。
    _discShares.take()?.clear();
    await _exportCache.take()?.dispose();
    for (final String stream in _transcodePrefetches.keys.toList()) {
      _cancelTranscodePrefetches(stream, (_TranscodePrefetch _) => true);
    }
    _transcodeSegments.clear();
    // 漫画 P3：host 停机时中止在跑的 OCR 任务（页边界停，断点缓存保留）。
    await _modules.disposeAll();
    await _screenOcr?.dispose();
    await _stopVideoFingerprintWarmup();
  }

  /// 每条 JSON GET 都是条件请求：200 应答带弱内容 ETag（正文摘要，[weakContentEtag]），
  /// 请求的 `If-None-Match` 命中就回 304 空体，其余响应头照发。
  ///
  /// 收在这一层而不是各 handler：能力表、媒体清单、进度批量、在线源条目、删除墓碑、
  /// WebDAV 上的设置快照每轮同步都要问一遍，内容多半没变；新加的 GET 端点天然有份。
  /// 正文每次照常现算，版本就是正文本身，所以不存在「该失效没失效」。不带
  /// `If-None-Match` 的老 client 照旧拿 200 全文。
  ///
  /// 不管的：自己已经带 ETag 的（后台所有者连摘要一起算好的清单体，[_conditionalBody]；
  /// 导出包的续传验证器）、声明 `no-store` 的（凭据 / 整套设置）、边写边发的流。
  shelf.Middleware _conditionalJsonMiddleware() =>
      (shelf.Handler innerHandler) => (shelf.Request request) async {
        final shelf.Response response = await innerHandler(request);
        final Map<String, String> headers = response.headers;
        if (request.method != 'GET' ||
            response.statusCode != 200 ||
            !(headers['content-type'] ?? '').toLowerCase().startsWith(
              'application/json',
            ) ||
            headers.containsKey('etag') ||
            (headers['cache-control'] ?? '').contains('no-store') ||
            response.context[kShelfIoBufferOutput] == false) {
          return response;
        }
        final BytesBuilder read = BytesBuilder(copy: false);
        await response.read().forEach(read.add);
        final Uint8List body = read.takeBytes();
        final BodyHistory? history;
        final String etag;
        if (body.length >= kBodyDeltaMinBytes &&
            request.headers.containsKey(kBodyDeltaHeader)) {
          (etag, history) = await _recordJsonBody('${request.url}', body);
        } else {
          history = null;
          etag = body.length >= _kGzipOffloadMinBytes
              ? await _etagInIsolate(body)
              : weakContentEtag(body);
        }
        final Map<String, String> conditional = <String, String>{
          'ETag': etag,
          // 允许对端缓存，但每次都要带 ETag 回来问（内容随时会变）。
          'Cache-Control': 'no-cache',
        };
        if (ifNoneMatchHits(request.headers['if-none-match'], etag)) {
          return shelf.Response.notModified(
            headers: <String, String>{
              for (final MapEntry<String, String> h in headers.entries)
                if (!h.key.toLowerCase().startsWith('content-')) h.key: h.value,
              ...conditional,
            },
          );
        }
        final (Uint8List bytes, Map<String, String> delta) =
            await _deltaOrWhole(request, body, history);
        return response.change(
          headers: <String, String>{
            ...conditional,
            ...delta,
            if (headers.containsKey('content-length'))
              'Content-Length': '${bytes.length}',
          },
          body: bytes,
        );
      };

  /// [_conditionalJsonMiddleware] 管的大正文的变更记录，键是路径 + 查询串，最近用过的在后。
  /// 没有清单缓存可以挂，单独留着；只有哈希，不留正文。
  final Map<String, BodyHistory> _jsonHistories = <String, BodyHistory>{};

  static const int _jsonHistoriesMax = 32;

  Future<(String, BodyHistory)> _recordJsonBody(
    String route,
    Uint8List body,
  ) async {
    final (String, BodyHistory) made = await _recordInIsolate(
      body,
      _jsonHistories[route],
    );
    _jsonHistories
      ..remove(route)
      ..[route] = made.$2;
    if (_jsonHistories.length > _jsonHistoriesMax) {
      _jsonHistories.remove(_jsonHistories.keys.first);
    }
    return made;
  }

  /// gzip 压缩 JSON/XML 文本响应（`Accept-Encoding: gzip` 内容协商）。
  ///
  /// 只压 `application/json` 与 XML（WebDAV PROPFIND 207）——文件流（epub/视频/
  /// 封面/音频包，含 Range/206 与断点续传）一律不碰：`Content-Encoding` 与
  /// `Content-Range`/`Content-Length` 字节账在下载器（ResumableDownloader）与
  /// libmpv 侧语义交叉，且媒体本身已压缩、gzip 无收益。清单 JSON（books/videos/
  /// aggregate/collections，大库数百 KB CJK 文本）压到约 1/5~1/6。不带该头的旧
  /// client 收到原样明文——纯内容协商，零协议破坏（dart:io HttpClient 默认发
  /// gzip accept 并透明解压，新旧 client 均无需改动）。
  shelf.Middleware _gzipTextMiddleware() {
    return (shelf.Handler innerHandler) {
      return (shelf.Request request) async {
        final shelf.Response innerResponse = await innerHandler(request);
        final String type = (innerResponse.headers['content-type'] ?? '')
            .toLowerCase();
        // 只认 JSON 与 XML 文档类型本身（WebDAV 207 是 application/xml）。`image/svg+xml`
        // 这类 `+xml` 后缀的是媒体文件（词典外字 SVG 走 /api/media/dictionary），按上面
        // 「文件流一律不碰」不压：拿子串 `xml` 判会把它也压了。
        final String mime = type.split(';').first.trim();
        final bool compressible =
            (type.contains('application/json') ||
                mime == 'application/xml' ||
                mime == 'text/xml') &&
            innerResponse.headers['content-encoding'] == null;
        // 声明「不缓冲输出」的是边写边发的流（AI 转发的心跳 JSON 等）：压缩要攒齐
        // 整个体，流里的每一块就都被扣到最后才发。
        final bool streamed =
            innerResponse.context[kShelfIoBufferOutput] == false;
        if (!compressible || streamed) return innerResponse;
        // 表示随 Accept-Encoding 变（RFC 9110 §12.5.5）：发不发 gzip 都声明，缓存
        // 才不会把 gzip 体交给不认 gzip 的请求。清单端点的 ETag 因此是弱的
        // （[weakContentEtag]）：两种表示共用一个验证器。
        final shelf.Response response = innerResponse.change(
          headers: <String, String>{'Vary': 'Accept-Encoding'},
        );
        final String accept = (request.headers['accept-encoding'] ?? '')
            .toLowerCase();
        if (!accept.contains('gzip')) return response;
        // 按块攒进 BytesBuilder：展开成 List<int> 会把每字节装箱成 8 字节槽，几百 KB
        // 的清单要多拷一份、多占 8 倍内存（同 game_stream.part.dart 的上传体）。
        final BytesBuilder body = BytesBuilder(copy: false);
        await response.read().forEach(body.add);
        final Uint8List plain = body.takeBytes();
        // 大报文体（合集清单 7 MB → 压缩约 70 ms）放到一次性 isolate 里压：本
        // isolate 在 app 里就是 UI isolate。小报文体起 isolate 不划算，原地压。
        final List<int> gzipped = plain.length >= _kGzipOffloadMinBytes
            ? await _gzipInIsolate(plain)
            : gzip.encode(plain);
        return response.change(
          headers: <String, String>{
            'Content-Encoding': 'gzip',
            'Content-Length': '${gzipped.length}',
          },
          body: gzipped,
        );
      };
    };
  }

  /// TODO-961 M1b：配对新增一台设备 / 吊销一台设备后调用，清 per-peer token 缓存，
  /// 使下一次凭据校验从 [pairedPeerTokensProvider] 重新拉取最新集合。
  /// controller 在 upsert / revoke 后调它，保证吊销即时生效、新 token 立即受理。
  ///
  /// 只作废已经建好的那一份、不读库连接：配对回调里库一定开着，但吊销可能落在换代空档。
  void invalidatePeerTokenCache() => _peerCredentials.built?.invalidate();

  late final _HostGateAuthority _gateAuthority = _HostGateAuthority(this);

  /// 请求入口：路由与判门都交给端点表（[InterconnectModuleTable.serve]：找路由、执行它声明的门、过了才进
  /// handler）；表里没有的路径落进 WebDAV 文件树（最后的兜底），那里要不限作用域的 Basic。
  Future<shelf.Response> _handleRequest(shelf.Request request) async {
    final method = request.method.toUpperCase();
    // 解不出规范化路径（`%FF` 这类非法 UTF-8 转义）的请求无从路由，也无从判门：统一回 400。
    final String reqPath;
    try {
      reqPath = canonicalRequestPath(request);
    } on FormatException {
      return InterconnectModuleTable.malformedPath();
    }
    final shelf.Response? served = await _modules.serve(
      request,
      reqPath,
      _gateAuthority,
    );
    if (served != null) return served;
    // WebDAV 文件树：CORS 预检（OPTIONS）不带凭据，照旧直接答；其余方法要有效 Basic（浏览器扩展的凭据不行）。
    InterconnectCaller? caller;
    if (method != 'OPTIONS') {
      switch (await InterconnectModuleTable.admitOffTable(
        request,
        reqPath,
        _gateAuthority,
      )) {
        case InterconnectAdmitted<InterconnectCaller>(caller: final admitted):
          caller = admitted;
        case final InterconnectRefused<InterconnectCaller> refused:
          return refused.response;
      }
    }

    // 入口统一定下目录身份，读写、授权与配额都使用同一组路径段。
    final WebDavPath? target = WebDavPath.resolve(syncDataDir, reqPath);
    if (target == null) return shelf.Response.forbidden('Invalid WebDAV path');
    final String fsPath = target.fsPath;

    // 设备备份命名空间（device_backup_scope.dart）：写 / 删只许动自己的设备目录，删不了它的上级。
    final DeviceBackupWriteTarget backupTarget =
        (method == 'PUT' || method == 'MKCOL' || method == 'DELETE')
        ? classifyDeviceBackupWrite(target.segments)
        : const OutsideDeviceBackups();
    switch (backupTarget) {
      case OutsideDeviceBackups():
        break;
      case DeviceBackupsContainer(:final bool isNamespace):
        if (method == 'DELETE' || (isNamespace && method == 'PUT')) {
          return shelf.Response.forbidden(
            'Device backups can only be removed per device',
          );
        }
      case DeviceBackupSlot(:final String deviceKey):
        if (deviceKey != await _callerBackupDeviceKey(caller)) {
          return shelf.Response.forbidden("Not this device's backup folder");
        }
    }

    switch (method) {
      case 'PROPFIND':
        return _handlePropfind(request, reqPath, fsPath);
      case 'GET':
        return _handleGet(fsPath);
      // BUG-908(d)：改动文件系统的写操作按目标路径串行化，避免并发 PUT/DELETE/MKCOL
      // 同一路径互相踩（截断/半写/删了又建的竞态）。读操作（PROPFIND/GET/HEAD）不入闸。
      case 'PUT':
        if (backupTarget case DeviceBackupSlot(
          :final List<String> slotRelative,
        )) {
          // 设备目录里的写先占这台设备的整个目录（再占目标路径）：量占用、判上限、写入一气呵成，同一台设备
          // 并发的两个 PUT 不会各自看到「还有空间」一起写超。锁序恒为「设备目录 → 目标路径」，不会成环。
          final String slot = p.joinAll(<String>[
            p.normalize(syncDataDir),
            ...slotRelative,
          ]);
          return _reportClientWrite(
            reqPath,
            await _serializeDavWrite(
              slot,
              () => _serializeDavWrite(fsPath, () async {
                final int used = await measureTreeBytes(slot);
                final int replaced =
                    await _regularFileLength(File(fsPath)) ?? 0;
                return _handlePut(
                  request,
                  fsPath,
                  byteBudget: _deviceBackupQuotaBytes - (used - replaced),
                );
              }),
            ),
            published: true,
            writer: caller?.deviceToken,
          );
        }
        return _reportClientWrite(
          reqPath,
          await _serializeDavWrite(fsPath, () => _handlePut(request, fsPath)),
          published: true,
          writer: caller?.deviceToken,
        );
      case 'MKCOL':
        return _serializeDavWrite(fsPath, () => _handleMkcol(fsPath));
      case 'DELETE':
        return _reportClientWrite(
          reqPath,
          await _serializeDavWrite(fsPath, () => _handleDelete(fsPath)),
        );
      case 'HEAD':
        return _handleHead(fsPath);
      case 'OPTIONS':
        return shelf.Response.ok(
          '',
          headers: {
            'Allow': 'OPTIONS, GET, POST, PUT, DELETE, MKCOL, PROPFIND, HEAD',
            'DAV': '1',
          },
        );
      default:
        return shelf.Response(405);
    }
  }

  /// 写成功（2xx）才回调 [onClientWrite]；回调异常不影响响应。[published] = 这次写带来了新内容（PUT）：
  /// 只有它推进复习同步的长轮询令牌。删旧 head（客户端每发一个新 head 就按内核给的清单清掉更早的）没有任何新数据，
  /// 以前也推进令牌，等于每轮多唤醒一次全部设备。
  ///
  /// [writer]：写入方那台设备的 token（门产出的 [InterconnectCaller.deviceToken]——已配对设备的专属口令
  /// 与 `legacy-` 行 token 都算，每台设备各一枚；BUG-4382 长轮询据此分辨「是不是自己写的」，上传回执据此
  /// 查设备名）。只有共享口令多台设备共用、分不出是谁，为 null。只在内存里比对，不落盘、不进日志。
  shelf.Response _reportClientWrite(
    String reqPath,
    shelf.Response response, {
    bool published = false,
    String? writer,
  }) {
    final String relative = reqPath.startsWith('/')
        ? reqPath.substring(1)
        : reqPath;
    if (published &&
        response.statusCode >= 200 &&
        response.statusCode < 300 &&
        // 复习同步的命名空间（[srsIsHostSrsPath]）下的 head：段先于 head
        // 写，head 落地才说明这一轮的段齐了，只在这时唤醒长轮询。
        srsIsHostSrsPath(relative) &&
        p.posix.basename(reqPath).startsWith('head-')) {
      srsChanges.bump(writer: writer);
    }
    final void Function(String relativePath)? cb = onClientWrite;
    if (cb != null && response.statusCode >= 200 && response.statusCode < 300) {
      try {
        cb(relative);
      } catch (e, stack) {
        engineLog.log('FushiSyncServer.onClientWrite', e, stack);
      }
    }
    final void Function(String, String?)? upload = onClientUpload;
    if (published &&
        upload != null &&
        response.statusCode >= 200 &&
        response.statusCode < 300) {
      try {
        upload(relative, writer);
      } catch (e, stack) {
        engineLog.log('FushiSyncServer.onClientUpload', e, stack);
      }
    }
    return response;
  }

  Future<shelf.Response> _handleVideoRemote(
    shelf.Request request,
    String path,
    InterconnectPairedCaller caller,
    VideoRemoteService service,
  ) async {
    final String operation = path.substring('/api/video-remote/'.length);
    if (!videoRemoteOperations.contains(operation)) {
      return shelf.Response.notFound('Unknown video remote operation');
    }
    // 独占遥控权绑在已配对凭据上（端点表上这条路由的已配对门）：归属键取自门产出的凭证，body 里的
    // peerId 和 Basic 用户名都不是经过认证的身份。
    final String peerId = caller.peerIdentity;
    final BytesBuilder bytes = BytesBuilder(copy: false);
    await for (final List<int> chunk in request.read()) {
      bytes.add(chunk);
      if (bytes.length > 2 * 1024 * 1024) {
        return shelf.Response(413);
      }
    }
    final Map<String, dynamic> body;
    try {
      final Object? decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
      if (decoded is! Map<String, dynamic>) throw const FormatException();
      body = decoded;
    } on FormatException {
      return shelf.Response(
        400,
        body: '{"error":"invalid_json"}',
        headers: <String, String>{'content-type': 'application/json'},
      );
    }
    try {
      return jsonResponse(await service.handle(operation, body, peerId));
    } on VideoRemoteException catch (error) {
      return shelf.Response(
        error.status,
        body: jsonEncode(<String, String>{
          'error': error.code,
          if (error.reason != null) 'reason': error.reason!,
        }),
        headers: <String, String>{'content-type': 'application/json'},
      );
    } catch (error, stack) {
      // 适配层把可预期失败都翻成 [VideoRemoteException]；走到这里的是真缺陷。
      // 记日志并回稳定机器码，手机按码本地化，不把内部异常文本发给对端。
      engineLog.log('FushiSyncServer.videoRemote.$operation', error, stack);
      return shelf.Response(
        500,
        body: jsonEncode(<String, String>{'error': videoRemoteInternalError}),
        headers: <String, String>{'content-type': 'application/json'},
      );
    }
  }

  /// BUG-1568 测试钩子：当前驻留的视频流 token 数（验证签发侧 cap 逐出行为）。
  @visibleForTesting
  int get videoStreamTokenCount =>
      _mediaStreams.countOf(LibraryMediaStreamKind.video);

  /// 统一流票表里的票数（全部种类）。
  @visibleForTesting
  int get mediaStreamCount => _mediaStreams.length;

  /// video-34 测试钩子：当前缓存的转码分段数（验证 token 作废时段随之清掉）。
  @visibleForTesting
  int get cachedTranscodeSegmentCount => _transcodeSegments.length;

  /// 测试钩子：当前在途的 host 预取数。
  @visibleForTesting
  int get pendingTranscodePrefetchCount => _transcodePrefetches.values.fold(
    0,
    (int sum, List<_TranscodePrefetch> l) => sum + l.length,
  );

  /// 测试钩子：等此刻在途的 host 预取全部收尾（成功 / 失败 / 取消都算）。
  @visibleForTesting
  Future<void> transcodePrefetchesSettled() =>
      Future.wait<void>(_transcodePrefetchRuns.toList());

  /// BUG-908(a) 测试钩子：当前驻留的音频 token 数（验证 cap 逐出行为）。
  @visibleForTesting
  int get remoteAudioTokenCount => _audioTokens.count;

  /// 测试钩子：当前进行中的配对会话数（验证 prune/cap 行为）。
  @visibleForTesting
  int get pendingPairSessionCount => _pairSessions.length;

  /// TODO-961 M3 测试钩子：当前限速器跟踪的来源记录数（验证 prune 不泄漏）。
  @visibleForTesting
  int get pinRateLimitTrackedSourceCount => _pinRateLimiter.trackedSourceCount;
}

// ── Range 流式传输辅助（P4-1）────────────────────────────────────────────────

/// HTTP `Range: bytes=` 解析结果。
///
/// [start] / [end] 均为闭区间（如 `0..99` 表示前 100 字节）。
/// [unsatisfiable] 为 true 时表示范围越界或格式合法但不可满足（应回 416）。
class ByteRange {
  const ByteRange({required this.start, required this.end});

  /// 不可满足的特殊单例（start==-1, end==-1）。
  static const ByteRange unsatisfiable = ByteRange(start: -1, end: -1);

  final int start;
  final int end;

  bool get isUnsatisfiable => start == -1 && end == -1;

  /// 区间字节数（闭区间长度）。
  int get length => isUnsatisfiable ? 0 : end - start + 1;

  @override
  String toString() =>
      isUnsatisfiable ? 'ByteRange.unsatisfiable' : 'ByteRange($start-$end)';
}

/// 纯函数：解析 `Range: bytes=<spec>` 头，返回闭区间 [ByteRange]。
///
/// 支持三种合法格式（RFC 7233）：
/// - `bytes=start-end`：完整范围（两端均含）。
/// - `bytes=start-`：从 [start] 到文件末尾。
/// - `bytes=-suffix`：文件最后 [suffix] 字节。
///
/// 以下情况返回 [ByteRange.unsatisfiable]（调用方回 416）：
/// - [rangeHeader] 为 null/空：**不返回 unsatisfiable，返回 null**（表示无 Range 头，
///   调用方回 200 全量）——通过返回 `null` 区分「无头」与「不可满足」。
/// - 格式不符（非 `bytes=` 前缀、缺 `-`、非数字）：返回 unsatisfiable。
/// - suffix=0：返回 unsatisfiable（RFC 7233 §2.1 suffix-length 为 0 无意义）。
/// - 解析后范围越界（start >= fileLength）：返回 unsatisfiable。
/// - start > end（规范化后）：返回 unsatisfiable。
ByteRange? parseByteRange(String? rangeHeader, int fileLength) {
  if (rangeHeader == null || rangeHeader.isEmpty) return null;
  if (!rangeHeader.startsWith('bytes=')) return ByteRange.unsatisfiable;

  final String spec = rangeHeader.substring(6).trim(); // 去掉 'bytes='
  final int dashIdx = spec.indexOf('-');
  if (dashIdx < 0) return ByteRange.unsatisfiable;

  final String startStr = spec.substring(0, dashIdx).trim();
  final String endStr = spec.substring(dashIdx + 1).trim();

  int start;
  int end;

  if (startStr.isEmpty) {
    // `-suffix` 形式
    final int? suffix = int.tryParse(endStr);
    if (suffix == null || suffix <= 0) return ByteRange.unsatisfiable;
    start = fileLength - suffix;
    if (start < 0) start = 0;
    end = fileLength - 1;
  } else {
    // `start-` 或 `start-end` 形式
    final int? parsedStart = int.tryParse(startStr);
    if (parsedStart == null || parsedStart < 0) {
      return ByteRange.unsatisfiable;
    }
    start = parsedStart;

    if (endStr.isEmpty) {
      // `start-` 形式
      end = fileLength - 1;
    } else {
      final int? parsedEnd = int.tryParse(endStr);
      if (parsedEnd == null || parsedEnd < 0) {
        return ByteRange.unsatisfiable;
      }
      // RFC 7233: end 超出文件末尾时钳制到 fileLength-1（不算越界）
      end = parsedEnd < fileLength ? parsedEnd : fileLength - 1;
    }
  }

  // 越界检查：start 超出文件末尾才是真正不可满足
  if (fileLength == 0 || start >= fileLength) {
    return ByteRange.unsatisfiable;
  }
  if (start > end) return ByteRange.unsatisfiable;

  return ByteRange(start: start, end: end);
}

/// shelf handler helper：对 [file] 提供 Range 感知流式响应。
///
/// - 有合法 `Range` 头 → `206 Partial Content` + `Content-Range` + 字节区间流。
/// - 无 `Range` 头 → `200 OK` + 全量流。
/// - 不可满足的 Range → `416 Range Not Satisfiable` + `Content-Range: bytes */total`。
///
/// 所有路径均加 `Accept-Ranges: bytes`（告知客户端支持 Range）。
/// Content-Type 由 [_guessContentType] 按扩展名确定。
/// 响应体全程流式（`file.openRead(start, end+1)`），不把文件读入内存。
///
/// [etag] 非空时：所有响应带 `ETag` 头；且 Range 请求按 RFC 7233 §3.2 校验
/// `If-Range`——验证器不匹配（服务端字节已换代，如导出缓存过期重导出）时**忽略
/// Range 降级 200 全量**，绝不让 client 把两代字节拼成损坏文件。这是导出包
/// （epub/词典/有声书/本地音频）断点续传的正确性前提：`export*` 重打包不保证
/// 字节稳定，续传必须钉在同一份缓存文件上（见 [FushiSyncServer._exportCache]）。
///
/// [ifRangeRequired]（默认 true，上面的导出包语义）：带 Range 却**缺** `If-Range`
/// 时同样降级 200。源文件原地的视频流传 false——播放器（mpv）的 seek Range 不带
/// `If-Range`，必须照常 206；而带了 `If-Range` 的下载续传仍按验证器精确匹配，
/// 不匹配（host 上文件已被替换）照样 200 全量（RFC 7233 §3.2 的原本语义）。
///
/// [playback]：送的是播放字节（视频 / 音轨 / 原盘 / 音乐），送的期间算媒体播放会话，见
/// [_maybePlaybackBody]。封面、漫画页、导出包等不传。
///
/// [reprDigest]：整份表示（不是本次 Range 片段）的 RFC 9530 `Repr-Digest` 头值
/// （`sha-256=:<base64>:`）。200 / 206 都带：续传的 client 把各段拼完后据它做整体
/// 校验，判定「拼出来的就是 host 那份字节」（Sn4fYseBt4）。
///
/// 函数名无下划线前缀（公开），便于测试文件直接导入使用。
Future<shelf.Response> serveFileWithRange(
  File file,
  shelf.Request request, {
  String? etag,
  bool ifRangeRequired = true,
  String? reprDigest,
  bool playback = false,
}) async {
  // 一次 async stat 同时拿存在性与长度：视频流 / 漫画页 / 导出包都经这里，源文件
  // 可能在网络盘上，同步 existsSync + lengthSync 会冻结 host 所在 isolate（BUG-3756）。
  final FileStat stat;
  try {
    stat = await file.stat();
  } on FileSystemException {
    return shelf.Response.notFound('File not found');
  }
  if (stat.type != FileSystemEntityType.file) {
    return shelf.Response.notFound('File not found');
  }

  final int fileLength = stat.size;
  final String contentType = _guessContentType(file.path);
  String? rangeHeader = request.headers['range'];
  if (etag != null && rangeHeader != null) {
    final String? ifRange = request.headers['if-range'];
    if (ifRange == null ? ifRangeRequired : ifRange != etag) {
      // 验证器不匹配或缺失：client 手里的 .part 可能属于上一代字节（导出缓存
      // 过期重打包），忽略 Range 整包 200 重发（client 侧 ResumableDownloader
      // 收到 200 会丢弃旧 part 从 0 重写）。带 etag 的调用方声明「字节可能
      // 换代」，故续传**必须**验证器精确匹配——缺 If-Range 的盲 Range 也拒绝，
      // 正确性优先于续传收益（[ifRangeRequired] 为 false 的视频流对盲 Range
      // 照常 206，见函数文档）。
      rangeHeader = null;
    }
  }
  final ByteRange? range = parseByteRange(rangeHeader, fileLength);

  // 无 Range 头：200 全量
  if (range == null) {
    return shelf.Response.ok(
      _maybePlaybackBody(file.openRead(), file.path, playback),
      headers: <String, String>{
        'Content-Type': contentType,
        'Content-Length': '$fileLength',
        'Accept-Ranges': 'bytes',
        if (etag != null) 'ETag': etag,
        if (reprDigest != null) kReprDigestHeader: reprDigest,
      },
    );
  }

  // Range 不可满足：416
  if (range.isUnsatisfiable) {
    return shelf.Response(
      416,
      headers: <String, String>{
        'Content-Range': 'bytes */$fileLength',
        'Accept-Ranges': 'bytes',
        if (etag != null) 'ETag': etag,
      },
    );
  }

  // 合法 Range：206 Partial Content
  final int rangeLength = range.length;
  return shelf.Response(
    206,
    body: _maybePlaybackBody(
      file.openRead(range.start, range.end + 1),
      file.path,
      playback,
    ),
    headers: <String, String>{
      'Content-Type': contentType,
      'Content-Length': '$rangeLength',
      'Content-Range': 'bytes ${range.start}-${range.end}/$fileLength',
      'Accept-Ranges': 'bytes',
      if (etag != null) 'ETag': etag,
      if (reprDigest != null) kReprDigestHeader: reprDigest,
    },
  );
}

/// [serveFileWithRange] 的 `playback`：这是在给另一台设备送**播放**字节（视频 / 音轨 /
/// 原盘 / 音乐），送的期间算一个媒体播放会话（[MediaPlaybackActivity]），送完再续一个
/// 活动窗口盖住 seek / 下一个 Range 之间的空隙。客户端暂停时连接通常还挂着、body 没读完，
/// 照样算在播。网络卷上的整文件哈希据此让路（BUG-5890）。
Stream<List<int>> _maybePlaybackBody(
  Stream<List<int>> body,
  String path,
  bool playback,
) => playback ? _playbackBody(body, path) : body;

Stream<List<int>> _playbackBody(Stream<List<int>> body, String path) async* {
  final MediaPlaybackActivity activity = MediaPlaybackActivity.instance;
  final void Function() end = activity.begin();
  try {
    yield* body;
  } finally {
    activity.touch(path);
    end();
  }
}

/// 视频源文件的强验证器（`"vid-<size>-<mtimeMs>"`），给 `/stream` 的 ETag /
/// `If-Range` 用：host 上同一路径的文件被替换（换版本、重新压制）时 size 或 mtime
/// 必变，client 手里的 `.part` 续传因验证器不匹配降级 200 全量，不会把两份文件
/// 拼成坏片。与导出包的 `pkg-` 验证器（[ExportPackageCache.etagFor]）刻意分开：
/// 那边钉的是进程内缓存的代数，这里钉的是用户库里的原文件。纯 ASCII。
///
/// async（一次 stat 取 size + mtime）：源文件常在网络盘上（BUG-3756）。文件不存在 /
/// stat 失败抛 [FileSystemException]，与旧 `lengthSync` 同一契约。
Future<String> videoFileEtag(File file) async {
  final FileStat stat = await file.stat();
  if (stat.type == FileSystemEntityType.notFound) {
    throw FileSystemException('Cannot stat video file', file.path);
  }
  return '"vid-${stat.size}-${stat.modified.millisecondsSinceEpoch}"';
}

/// 导出包进程级缓存：包端点（epub/词典/有声书/本地音频）Range 续传的字节稳定性
/// 基础。
///
/// `export*` 每次调用重新打包，zip 条目时间戳等使两次导出的字节**不保证相同**——
/// 若直接对每请求的临时导出文件做 Range，「第一次 200 的前半 + 第二次 206 的
/// 后半」会拼出损坏包。因此导出结果搬进缓存目录保留 [ttl]：TTL 内同一 (kind,id)
/// 的续传请求命中同一份字节；过期重导出后 ETag 变化，`If-Range` 不匹配自动降级
/// 200 全量（见 [serveFileWithRange]）。
///
/// 并发：同 key 的 in-flight 导出去重（并发首下载只打包一次）；换代旧文件删除是
/// best-effort（Windows 上被正在流式的请求占用则删不掉，留给 [dispose] 整目录
/// 清理——缓存目录是 `createTempSync` 的进程私有目录，进程退出后 OS 临时目录
/// 策略兜底）。
///
/// **TTL 从最后一次使用起算**（Sn4fYseBt4）：旧实现按缓存文件 mtime（= 导出时刻）
/// 判过期，一个大包（如几 GB 的本地音频库）传了 15 分钟以上再断，续传请求必然
/// 撞上重导出 → ETag 换代 → 200 从 0 重下，断点续传对恰恰最需要它的大文件失效。
/// 现在每次 [obtain] 命中、以及正在流式发送这份字节（[markUsed]）都把它续期，
/// 只有「闲置满 [ttl]」才换代。
///
/// 每份导出同时算一次整包 SHA-256（[reprDigestFor]，后台 isolate 跑，不占 host
/// 所在 isolate），随响应发 `Repr-Digest`，供 client 续传拼完后做整体校验。
///
/// **内容版本**（[obtain] 的 `version`）：调用方能说出「这一项此刻的内容版本」时
/// （有声书：`audiobookContentState` 的 revision），缓存只在版本相同时命中——host
/// 上换过音频 / 字幕的书，下一次普通下载就重新打包，不必等 TTL 闲置换代，也不靠
/// 每条写入路径记得通知缓存。换代时正在发送的旧包不受影响：它的响应体早已打开那份
/// 文件，照常发完（旧文件删不掉的留给 [dispose]）；它之后的续传请求带的是旧 ETag，
/// 撞上新包的 ETag 不匹配，`If-Range` 规则让它收到 200 全量新包、从 0 重下
/// （[serveFileWithRange]）——干净地失败重来，绝不把两代字节拼在一起。
class ExportPackageCache {
  ExportPackageCache({this.ttl = const Duration(minutes: 15)});

  final Duration ttl;
  Directory? _root;
  final Map<String, File> _latest = <String, File>{};
  final Map<String, Future<File>> _inFlight = <String, Future<File>>{};

  /// key → 最后一次使用（命中 / 生产 / 流式发送）时刻；滑动 TTL 的依据。
  final Map<String, DateTime> _lastUsed = <String, DateTime>{};

  /// key → 当前缓存那份是按哪个内容版本导出的（[obtain] 的 `version`；没给版本的
  /// 项不在表里）。
  final Map<String, String> _versions = <String, String>{};

  /// key → 当前 [_latest] 那份出自第几次开始的导出（[_produce] 的启动序号）。
  /// 按版本去重后同一 key 可能有两次导出并行（内容刚换过）：后开始的那次代表更新的
  /// 内容，先开始、后打完的旧导出不得把它顶掉。
  final Map<String, int> _installedStart = <String, int>{};
  int _startSeq = 0;

  /// 缓存文件路径 → `Repr-Digest` 头值（`sha-256=:<base64>:`）。
  final Map<String, String> _reprDigests = <String, String>{};
  int _seq = 0;

  /// 把 (kind,id) 的当前缓存标记为「刚被用过」，滑动 TTL 续期。流式发送这份字节的
  /// 响应体每出一块就调一次（O(1) 的 map 写），长传输期间缓存不会被判闲置换代。
  void markUsed(String kind, String id) {
    final String key = '$kind|$id';
    if (_latest.containsKey(key)) _lastUsed[key] = DateTime.now();
  }

  /// [file]（必须是本缓存 [obtain] 交出的文件）的 `Repr-Digest` 头值；没算出来
  /// （哈希失败）时 null，响应就不带该头，client 退回只做长度校验。
  String? reprDigestFor(File file) => _reprDigests[file.path];

  Future<Directory>? _rootCreating;

  /// [dispose] 过了。
  bool _closed = false;
  static const String _kClosedExportCache =
      'export cache closed (library generation changed or host stopped)';

  /// 缓存目录（首次用时异步建：导出端点在 host 所在 isolate 上跑，不做同步 IO）。
  Future<Directory> _dir() async {
    if (_closed) throw StateError(_kClosedExportCache);
    final Directory? root = _root;
    if (root != null) return root;
    final Directory created = await (_rootCreating ??= createScratchTemp(
      'fushi_export_cache',
    ));
    return _root ??= created;
  }

  /// 取 (kind,id) 的缓存导出文件；TTL 内直接命中，否则经 [export] 重新打包。
  /// [export] 返回的临时文件（连同其父临时目录）所有权移交本缓存。
  ///
  /// [version]（可选）：这一项此刻的内容版本。给了就只在缓存那份是同一版本导出的
  /// 时候命中，版本不同当 miss 重新打包（见类注释「内容版本」）；不给 = 只按 TTL。
  ///
  /// 命中判据走 async stat（包下载端点在 host 所在 isolate 上跑，同步 stat 会和别的
  /// 请求抢 isolate，BUG-3756）。await 之后再读 [_inFlight] / [_latest]：两段之间别的
  /// 请求可能已换代，命中判据只认 await 后仍是「当前代」的那份。
  Future<File> obtain(
    String kind,
    String id,
    Future<File> Function() export, {
    String? version,
  }) async {
    if (_closed) throw StateError(_kClosedExportCache);
    final String key = '$kind|$id';
    final File? hit = _latest[key];
    if (hit != null) {
      try {
        final FileStat stat = await hit.stat();
        final DateTime? lastUsed = _lastUsed[key];
        if (identical(_latest[key], hit) &&
            stat.type == FileSystemEntityType.file &&
            lastUsed != null &&
            DateTime.now().difference(lastUsed) < ttl &&
            (version == null || _versions[key] == version)) {
          _lastUsed[key] = DateTime.now();
          return hit;
        }
      } on FileSystemException {
        // stat 失败：当 miss 处理，走重导出。
      }
    }
    // 在跑的导出按「key + 版本」去重：内容刚换过时，新版本的请求不能搭上旧版本
    // 那次还没打完的导出。
    final String flightKey = version == null ? key : '$key#$version';
    // 注意回调必须用块体：`=> _inFlight.remove(key)` 会把被移除的 Future（即本
    // whenComplete 链自身）作为回调返回值交还 whenComplete，而 whenComplete 对
    // 返回的 Future 会等其完成——自己等自己，永久死锁。
    return _inFlight[flightKey] ??= _produce(key, export, version).whenComplete(
      () {
        _inFlight.remove(flightKey);
      },
    );
  }

  /// 让 (kind,id) 的缓存导出作废，下一次 [obtain] 必定重新打包。旧文件 best-effort
  /// 删除（Windows 上被正在流式的请求占用则删不掉，留给 [dispose]）。
  Future<void> invalidate(String kind, String id) async {
    _lastUsed.remove('$kind|$id');
    _versions.remove('$kind|$id');
    final File? old = _latest.remove('$kind|$id');
    if (old == null) return;
    _reprDigests.remove(old.path);
    try {
      await old.delete();
    } catch (_) {
      // 占用中：留给 dispose 整目录清理。
    }
  }

  /// 缓存文件的强验证器（`"pkg-<代数>-<size>-<mtimeMs>"`）：字节换代 ⇒ 值必变。
  /// 代数取自缓存文件名前缀 `e<seq>_`（进程内单调，快速换代时 size+mtime 粒度
  /// 不够也不撞车）；mtime 兜底跨进程重启的唯一性。纯 ASCII（CJK 词典名不进
  /// ETag——header 值必须 ASCII 安全）。
  ///
  /// async（一次 stat 取 size + mtime），理由同 [videoFileEtag]。
  static Future<String> etagFor(File file) async {
    final String base = p.basename(file.path);
    final int us = base.indexOf('_');
    final String seq = (base.startsWith('e') && us > 1)
        ? base.substring(1, us)
        : '0';
    final FileStat stat = await file.stat();
    if (stat.type == FileSystemEntityType.notFound) {
      throw FileSystemException('Cannot stat export package', file.path);
    }
    return '"pkg-$seq-${stat.size}-${stat.modified.millisecondsSinceEpoch}"';
  }

  Future<File> _produce(
    String key,
    Future<File> Function() export,
    String? version,
  ) async {
    final int start = ++_startSeq;
    final File exported = await export();
    if (_closed) {
      // 收掉之后才打完的导出（库换代 / 停机时还在飞）：读的是上一代库，丢掉，不再建缓存目录。
      try {
        await exported.parent.delete(recursive: true);
      } catch (_) {
        // best-effort：导出方的临时父目录
      }
      throw StateError(_kClosedExportCache);
    }
    // 保留原始文件名（扩展名决定 Content-Type，如 .epub → application/epub+zip），
    // 前缀序号防同名不同 key 撞车。
    final File target = File(
      p.join((await _dir()).path, 'e${_seq++}_${p.basename(exported.path)}'),
    );
    try {
      await exported.rename(target.path);
    } on FileSystemException {
      // 跨盘 rename 失败：复制兜底。
      await exported.copy(target.path);
    }
    try {
      await exported.parent.delete(recursive: true);
    } catch (_) {
      // best-effort：导出方的临时父目录
    }
    // 整包摘要只算这一次（同一份字节在 TTL 内被反复续传），放后台 isolate：
    // 几 GB 的包同步哈希会冻住 host 所在 isolate（BUG-3756 同理）。
    try {
      _reprDigests[target.path] = await computeReprDigestSha256(target);
    } on Exception catch (e, stack) {
      // 只损失整体校验（client 退回长度校验），不影响下载本身。
      engineLog.log('ExportPackageCache.reprDigest', e, stack);
    }
    // 比这次晚开始的导出已经装进缓存：那份是更新的内容（版本换过之后才开始的），
    // 这份更旧。不能把它顶回 [_latest]——那会让缓存退回旧版本，还会删掉新那份，而
    // 新那份的请求方可能还没打开它（拿到 File 与开流之间还有 await）。这份照常交给
    // 本次请求方发完；文件留在缓存目录，[dispose] 整目录回收。
    if ((_installedStart[key] ?? 0) > start) return target;
    _installedStart[key] = start;
    final File? old = _latest[key];
    _latest[key] = target;
    _lastUsed[key] = DateTime.now();
    if (version == null) {
      _versions.remove(key);
    } else {
      _versions[key] = version;
    }
    if (old != null) {
      _reprDigests.remove(old.path);
      try {
        await old.delete();
      } catch (_) {
        // Windows 占用中：留给 dispose 整目录清理。
      }
    }
    return target;
  }

  /// 清空缓存目录（服务器 stop 时调用；best-effort）。
  ///
  /// 收掉之后这份缓存不再接活：在飞的导出打完即丢、新的 [obtain] 抛 [StateError]（端点按 404 回）。
  /// 持有方（server 的库换代 / 停机）之后取的是新建的一份。
  Future<void> dispose() async {
    _closed = true;
    _latest.clear();
    _inFlight.clear();
    _lastUsed.clear();
    _versions.clear();
    _installedStart.clear();
    _reprDigests.clear();
    final Directory? root = _root;
    _root = null;
    _rootCreating = null;
    if (root == null) return;
    try {
      await root.delete(recursive: true);
    } catch (_) {
      // best-effort：仍被占用的文件随 OS 临时目录策略清理。
    }
  }
}

class _DavEntry {
  const _DavEntry({
    required this.href,
    required this.isCollection,
    required this.displayName,
    required this.contentLength,
    this.modified,
  });

  final String href;
  final bool isCollection;
  final String displayName;
  final int contentLength;

  /// 文件在 host 上的修改时间（host 的时钟 = 互联的服务器时间）；目录不填。
  final DateTime? modified;
}

/// 视频流票的视图（P4-2）：票本身在统一流票表 [LibraryMediaStreams] 里（6 小时 TTL、128 上限、按签发
/// 凭据吊销），视频专属的签发参数在 [_VideoStreamOptions]。
class _VideoStreamToken {
  const _VideoStreamToken(this._grant, this.value);

  final LibraryMediaGrant _grant;

  /// 票值本身（转码工作按它登记，释放 / 吊销时据此取消）。
  final String value;

  _VideoStreamOptions get _options =>
      _grant.options as _VideoStreamOptions? ?? const _VideoStreamOptions();

  /// 绑定的视频 id（即 VideoBooks.bookUid，可含 `/`）。
  String get videoId => _grant.id;

  /// 签发请求所用凭据的指纹（BUG-4393）。
  String get issuer => _grant.issuer;

  int get episodeIndex => _options.episodeIndex;
  VideoTranscodeProfile? get transcodeProfile => _options.transcodeProfile;
  int? get transcodeAudioStreamIndex => _options.transcodeAudioStreamIndex;
  int? get transcodeDurationMs => _options.transcodeDurationMs;
}

/// 视频票的签发参数。
class _VideoStreamOptions {
  const _VideoStreamOptions({
    this.episodeIndex = 0,
    this.transcodeProfile,
    this.transcodeAudioStreamIndex,
    this.transcodeDurationMs,
  });

  /// 远端播放列表集下标（TODO-885）；单视频 / 当前集恒 0。
  final int episodeIndex;

  /// 非 null 时 `/stream` 走实时转码（弱网降码率），null 是原文件 Range 直传。
  ///
  /// 档位**绑定在 token 上**而不是由 `/stream` 的 query 决定：`/stream` 是唯一豁免
  /// Basic 鉴权的视频路径（auth.part.dart），谁拿到 URL 谁就能取流，让它自带 query
  /// 就等于把「在 host 上起一个任意参数的 ffmpeg」敞开给 URL 持有者。签发侧
  /// （`/streamurl`，要 Basic）定档，取流侧只认 token 里的那一份。
  final VideoTranscodeProfile? transcodeProfile;

  /// 转码流选哪条音轨（多音轨番剧的日配/中配）。null = 源的第一条音轨。
  final int? transcodeAudioStreamIndex;

  /// 转码流的源时长（毫秒），签发时 ffprobe 一次（HLS playlist 与每个分段都按它算）。
  final int? transcodeDurationMs;
}
