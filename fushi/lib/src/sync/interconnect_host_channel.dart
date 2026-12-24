/// 互联 client 到**某一台已配对 host** 的共享请求通道。
///
/// 此前每个互联功能 client（代下载、订阅、AI 助手、任务、漫画 OCR…）各自复制一份
/// 传输层：自己筛候选、取 token、选钉扎、解析错误；超时只包住 `client.send`（响应
/// 体读取不受约束）、自建的 `http.Client` 没有关闭路径、候选按存储顺序试而不选路。
/// 这里把这些收成一份：
///
/// - **成员**：按 [InterconnectHostRef] 解出的 host 身份（[HostIdentity]）筛已启用地址，
///   可再叠一层会话绑定 [InterconnectHostBinding]（凭据 / 指纹必须与会话开始时一致）。
/// - **选路**：[rankInterconnectCandidatesDetailed]（可达者优先、未核对的明文地址扣下）。
/// - **凭据**：per-peer token（[interconnectTokenFor]）。
/// - **钉扎**：host 有指纹时，https 只走钉扎 client，明文只放行本进程的 P2P 转发口；
///   被拒的地址一个字节都不发。
/// - **整段超时**：建连 → 响应头 → 读完响应体共用一个 deadline。
/// - **明文出口**：进程级共享一份 keep-alive 明文 client（[createAppHttpClient]：应用代理
///   裁决 + 建连超时），各通道按需租用；功能 client 不自带、也不借给通道明文 client。
/// - **生命周期**：钉扎 client 归通道所有。[InterconnectHostChannel.close] 是硬关：在途
///   请求与已交出的流以 [InterconnectChannelFailure.cancelled] 收尾。
///   [InterconnectHostChannel.retire] 是退役：不再接新请求，在途请求与已交出的流跑完
///   后才关（会话换绑用它，不砍在途的大文件传输）。
/// - **错误分型**：[InterconnectChannelException] 的 kind + `mayHaveDelivered`。
///   client 还没开始读请求体（建连被拒 / 建连超时 / DNS 失败）的失败一个字节都没
///   发出，任何请求都换同组下一条地址；请求体开始写出之后，非幂等请求与流式上传
///   不再换地址重发。撞了传输失败就作废这台 host 的选路缓存，下次重新竞速。
/// - **5xx 换地址**：某条地址回了 5xx（多半是这条地址前面的反代 / 隧道在报错，host
///   本身从另一条地址仍可达）时换同组下一条地址重试；全部地址都没给出更好的回答才把
///   那条 5xx 原样交回（见 [InterconnectHostChannel.send]）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/webdav_ops.dart';
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:fushi_engine/utils/net/app_http.dart' show createAppHttpClient;
import 'package:fushi_engine/sync/interconnect_device_name.dart';
import 'package:fushi_engine/sync/pairing/fushi_pair_v2_client.dart'
    show probeInterconnectCredential;
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:meta/meta.dart';

/// 互联出站连接的建连超时。连不上的地址（防火墙静默丢 SYN）要等 OS 级 TCP 超时
/// （Windows 约 21 秒）才算失败；封顶后死地址在请求自身超时之前就让出，同组的
/// 下一条地址才来得及试。
const Duration kInterconnectConnectTimeout = Duration(seconds: 10);

/// 一台已配对 host 的定位：选路、凭据、钉扎都按它所指的 host，不按某一条 URL。
///
/// 它只是**定位**（记下的 hostId，或一条锚点地址），身份在每次用的时候按当时的配对
/// 列表现算（[resolve]，[HostIdentity.of] 唯一口径）：锚点那条老地址后来学到了真实
/// hostId、或凭指纹 / 凭据被认出属于某台带 hostId 的 host，这个定位跟着指到那台
/// host，不会因为行上的 hostId 变了就再也匹配不上。
@immutable
final class InterconnectHostRef {
  /// [row] 所属 host 的定位：行上记着 hostId 就记它（[HostIdentity.ownHostIdOf]），锚点
  /// 是该行的持久 URL。行上没记（被认领的老地址）时身份在 [resolve] 里按配对列表现算。
  factory InterconnectHostRef.ofRow(FushiClientUrl row) =>
      InterconnectHostRef._(
        HostIdentity.ownHostIdOf(row),
        interconnectPersistedUrl(row.url),
      );

  /// 从持久化的「hostId + 持久 URL」还原（偏好里存的那台 host）。[hostId] 为空 =
  /// 只按锚点地址定位。
  factory InterconnectHostRef.persisted({
    required String? hostId,
    required String anchorUrl,
  }) => InterconnectHostRef._(
    _hostIdHint(hostId),
    interconnectPersistedUrl(anchorUrl),
  );

  /// 只知道一条地址（老 API 按 base URL 构造的 client）：定位到这条地址所属的 host。
  factory InterconnectHostRef.anchor(String url) =>
      InterconnectHostRef._(null, interconnectPersistedUrl(url));

  const InterconnectHostRef._(this.hostId, this.anchorUrl);

  static String? _hostIdHint(String? raw) {
    final String? id = raw?.trim();
    return (id == null || id.isEmpty) ? null : id;
  }

  /// 定位时记下的 hostId；null = 只按锚点地址定位。
  final String? hostId;

  /// 持久 URL（`p2p://` 而非本次的本地转发口）。
  final String anchorUrl;

  /// `host:<id>` | `url:<anchorUrl>`：定位的键（缓存槽 / 去重用）。
  String get key => hostId != null ? 'host:$hostId' : 'url:$anchorUrl';

  /// 按 [book]（当时的配对列表）解出这台 host 的身份：记着 hostId → 它；否则锚点地址
  /// 那一行的身份（[HostIdentity.of]）；锚点已不在列表里 → null（没配对）。
  HostIdentity? resolve(HostIdentityBook<FushiClientUrl> book) {
    final String? id = hostId;
    if (id != null) return HostIdentity.hostId(id);
    for (final FushiClientUrl row in book.rows) {
      if (interconnectPersistedUrl(row.url) == anchorUrl) {
        return book.identityOf(row);
      }
    }
    return null;
  }

  /// [row] 是否属于这台 host：两者在 [book] 里的身份相同。
  bool matches(FushiClientUrl row, HostIdentityBook<FushiClientUrl> book) {
    final HostIdentity? identity = resolve(book);
    return identity != null && book.identityOf(row) == identity;
  }

  @override
  bool operator ==(Object other) =>
      other is InterconnectHostRef && other.key == key;

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() => 'InterconnectHostRef($key)';
}

/// 在「已启用 / 属于这台 host」之外再筛一道地址行的判据。[book] 是当时的配对列表：
/// 按 host 筛（只发给某台、跳过判死的词典 host）一律经 `book.identityOf(row)` 认身份
/// （[HostIdentity.of] 唯一口径），不读行上的原始 hostId。
typedef InterconnectRowFilter =
    bool Function(FushiClientUrl row, HostIdentityBook<FushiClientUrl> book);

/// 会话绑定：成员除了属于 [InterconnectHostRef] 之外，有效凭据必须等于 `token`，
/// 老条目（无 hostId）的指纹还必须等于 `fingerprint`。不满足 → notPaired。
typedef InterconnectHostBinding = ({String? token, String? fingerprint});

/// 偏好里存的某条地址 → 那台 host（不在列表 → null）。URL 在列表里唯一。
InterconnectHostRef? interconnectHostRefForUrl(
  HostIdentityBook<FushiClientUrl> book,
  String url,
) {
  final String persisted = interconnectPersistedUrl(url);
  final FushiClientUrl? rep = interconnectPeerRepresentativeOf(book, persisted);
  return rep == null ? null : InterconnectHostRef.ofRow(rep);
}

/// 每台已启用 host（[HostIdentity.of]）一个 ref，按首次出现的顺序（同一台 host 的老
/// 地址与带 hostId 的地址不重复列）。认不出身份（没有凭据）的地址不列。
List<InterconnectHostRef> interconnectPairedHostRefs(
  HostIdentityBook<FushiClientUrl> book,
) => <InterconnectHostRef>[
  for (final FushiClientUrl rep in interconnectPeerRepresentatives(
    book,
    book.rows.where((FushiClientUrl u) => u.enabled),
  ))
    if (book.identityOf(rep) != null) InterconnectHostRef.ofRow(rep),
];

/// 展示名：组内第一个非空 deviceName（同 [interconnectPeerRowName] 口径），
/// 没有 → anchorUrl。
String interconnectHostLabel(
  HostIdentityBook<FushiClientUrl> book,
  InterconnectHostRef host,
) {
  for (final FushiClientUrl u in book.rows) {
    if (!host.matches(u, book)) continue;
    final String? name = u.deviceName;
    if (name == null) continue;
    final String readable = interconnectPeerDisplayName(name);
    if (readable.isNotEmpty) return readable;
  }
  return host.anchorUrl;
}

enum InterconnectChannelFailure {
  /// 没有属于这台 host（且满足会话绑定、带凭据）的已启用地址。
  notPaired,

  /// 没有任何地址给出 HTTP 回答（含被扣下的明文地址、整段超时）。
  unreachable,

  /// 能到达的地址全部 401。
  authRejected,

  /// 试过的地址全部证书不符（或明文地址撞上钉扎），一个请求字节都没发。有任何一条
  /// 地址只是传输失败时不算这一类（报 [unreachable]，过一会儿可能就好）。
  certificateMismatch,

  /// 通道已关闭（调用方 dispose）。
  cancelled,
}

final class InterconnectChannelException implements Exception {
  const InterconnectChannelException(
    this.kind, {
    this.mayHaveDelivered = false,
    this.cause,
    this.rejection,
  });

  final InterconnectChannelFailure kind;

  /// 最后一次传输层失败的原始异常（[InterconnectChannelFailure.unreachable] /
  /// [InterconnectChannelFailure.certificateMismatch]）：`SocketException` /
  /// `TimeoutException` / `TlsException` / `http.ClientException`。只给调用方做错误
  /// 分型与日志，通道自己不看。
  final Object? cause;

  /// [InterconnectChannelFailure.authRejected] 时最后一条 401 应答（host 在响应体里
  /// 给的拒绝原因由调用方读）。流式应答（[InterconnectHostChannel.open]）的 401 不带。
  final InterconnectChannelResponse? rejection;

  /// 请求可能已经到达 host 并被执行（写出后传输中断 / 等应答超时）。只有它为
  /// false 时失败才是「确定没送到」，非幂等请求可以放心重发。
  final bool mayHaveDelivered;

  /// no_host / unreachable / auth_rejected / certificate_mismatch / cancelled
  String get code => switch (kind) {
    InterconnectChannelFailure.notPaired => 'no_host',
    InterconnectChannelFailure.unreachable => 'unreachable',
    InterconnectChannelFailure.authRejected => 'auth_rejected',
    InterconnectChannelFailure.certificateMismatch => 'certificate_mismatch',
    InterconnectChannelFailure.cancelled => 'cancelled',
  };

  /// 换地址、过一会儿再试都不会好（凭据 / 证书 / 未配对）。cancelled 与 unreachable
  /// 不算。
  bool get permanent => switch (kind) {
    InterconnectChannelFailure.notPaired ||
    InterconnectChannelFailure.authRejected ||
    InterconnectChannelFailure.certificateMismatch => true,
    InterconnectChannelFailure.unreachable ||
    InterconnectChannelFailure.cancelled => false,
  };

  @override
  String toString() => mayHaveDelivered ? '$code (may have delivered)' : code;
}

/// 本地拒绝：请求会绕过 host 的钉扎。
class InterconnectPinRefused implements Exception {
  const InterconnectPinRefused();
  @override
  String toString() => 'certificate_mismatch';
}

sealed class InterconnectRequestBody {
  const InterconnectRequestBody();

  const factory InterconnectRequestBody.json(Object? value) = _JsonBody;

  const factory InterconnectRequestBody.bytes(
    Uint8List bytes, {
    String contentType,
  }) = _BytesBody;

  /// 流式上传：请求体真正开始写出时才调用 [open] 取流。同一次 [InterconnectHostChannel.send]
  /// 最多调用一次——流一旦打开，通道就不再换地址（大文件上传不重放），幂等与否
  /// 都一样；没打开就失败的地址（建连被拒 / 握手被拒）照常换下一条。
  const factory InterconnectRequestBody.stream(
    Stream<List<int>> Function() open, {
    int? contentLength,
    String contentType,
  }) = _StreamBody;
}

final class _JsonBody extends InterconnectRequestBody {
  const _JsonBody(this.value);
  final Object? value;
}

final class _BytesBody extends InterconnectRequestBody {
  const _BytesBody(this.bytes, {this.contentType = 'application/octet-stream'});
  final Uint8List bytes;
  final String contentType;
}

final class _StreamBody extends InterconnectRequestBody {
  const _StreamBody(
    this.open, {
    this.contentLength,
    this.contentType = 'application/octet-stream',
  });
  final Stream<List<int>> Function() open;
  final int? contentLength;
  final String contentType;
}

final class InterconnectChannelResponse {
  InterconnectChannelResponse({
    required this.statusCode,
    required this.bodyBytes,
    required this.headers,
    required this.via,
  });

  final int statusCode;
  final Uint8List bodyBytes;
  final Map<String, String> headers;

  /// 本次实际走的地址（可能是 P2P 本地转发口）。
  final FushiClientUrl via;

  String get text => utf8.decode(bodyBytes, allowMalformed: true);

  /// 响应头 [name]（大小写不敏感）；没有 → null。
  String? header(String name) => headers[name.toLowerCase()];

  /// 响应体是 JSON 对象时返回它；空体 / 非 JSON / 非对象 → null。
  Map<String, dynamic>? get jsonObject {
    if (bodyBytes.isEmpty) return null;
    try {
      final Object? decoded = jsonDecode(text);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } on FormatException {
      return null;
    }
  }

  /// JSON 对象里 [field] 的字符串形式（没有 / 非 JSON → null）。
  String? jsonString(String field) => jsonObject?[field]?.toString();
}

/// [InterconnectHostChannel.open] 的应答：响应头已到，响应体由调用方订阅
/// （只能订阅一次；不再需要时取消订阅即断开传输）。
final class InterconnectChannelStream {
  InterconnectChannelStream({
    required this.statusCode,
    required this.headers,
    required this.via,
    required this.stream,
    required this.contentLength,
  });

  final int statusCode;
  final Map<String, String> headers;
  final FushiClientUrl via;
  final Stream<List<int>> stream;
  final int? contentLength;

  String? header(String name) => headers[name.toLowerCase()];
}

/// 明文请求能否发往钉扎 host：只有本进程存活的 P2P 转发口可以（隧道认 NodeId）。
bool interconnectPlaintextAllowed(Uri uri, {String? pin}) {
  if (pin == null || pin.isEmpty) return true;
  return interconnectPersistedUrl(uri.origin).startsWith('p2p://');
}

/// [baseUrl] 的 scheme / 主机 / 端口 + [path] + [query] → 请求 URI（基址自带的
/// 路径、查询、片段都丢掉）。[query] 为空时 URI 不带查询串（结尾没有 `?`）。
/// 基址畸形或不是 http(s) → null（调用方跳过该候选）。
Uri? interconnectRequestUri(
  String baseUrl,
  String path, [
  Map<String, String> query = const <String, String>{},
]) {
  try {
    final Uri base = Uri.parse(WebDavOps.normalizeUrl(baseUrl));
    if (!base.isScheme('http') && !base.isScheme('https')) return null;
    return Uri(
      scheme: base.scheme,
      userInfo: base.userInfo.isEmpty ? null : base.userInfo,
      host: base.host,
      port: base.hasPort ? base.port : null,
      path: path,
      queryParameters: query.isEmpty ? null : query,
    );
  } on FormatException {
    return null; // 畸形
  } on SyncBackendError {
    return null; // 非 http(s)（normalizeUrl 抛）
  }
}

/// [interconnectRankedCandidates] 的结局：[members] 是筛出的已启用成员（选路前），
/// [ranked] / [withheld] 同 [InterconnectRankedCandidates]。凭据取各行的行内凭据
/// （[interconnectTokenFor]）。
typedef InterconnectCandidateSelection = ({
  List<FushiClientUrl> members,
  List<FushiClientUrl> ranked,
  int withheld,
});

/// 互联 client 的**唯一**候选来源：已启用地址 → 成员筛选 → 组内选路
/// （[rankInterconnectCandidatesDetailed]：可达者优先、未核对的明文地址扣下）。
/// [InterconnectHostChannel]（到某一台 host）与 [InterconnectHostFanout]
/// （跨 host 逐台 fallback）都从这里取候选，不再各写一份筛选。
///
/// - [onlyCandidate]：只留这台 host 的地址（带 hostId 按 host 认，否则按 URL +
///   指纹认），且有效凭据必须等于它的 token——吊销 / 重新配对让会话失效，绝不
///   换到另一个媒体库。
/// - [member]：额外的成员判据（通道按 [InterconnectHostRef] + 会话绑定筛）。
Future<InterconnectCandidateSelection> interconnectRankedCandidates(
  InterconnectPairingSource repo, {
  FushiClientUrl? onlyCandidate,
  bool Function(FushiClientUrl row, HostIdentityBook<FushiClientUrl> book)?
  member,
  InterconnectAddressProbe? probe,
  bool skipUnreachableRoutes = false,
}) async {
  final HostIdentityBook<FushiClientUrl> book = await repo
      .getHostIdentityBook();
  final HostIdentity? onlyHost = onlyCandidate == null
      ? null
      : book.identityOf(onlyCandidate);
  bool keep(FushiClientUrl u) {
    if (!u.enabled) return false;
    if (member != null && !member(u, book)) return false;
    if (onlyCandidate == null) return true;
    // 「只发给这台」认的是 host（[HostIdentity.of]，凭据仍须一致）：同一台 host 的
    // 任一地址都行，出门后不会因为当初那条 LAN 地址不通就失败。
    final bool sameHost = onlyHost != null && book.identityOf(u) == onlyHost;
    return sameHost && interconnectTokenFor(u) == onlyCandidate.token;
  }

  final List<FushiClientUrl> members = book.rows.where(keep).toList();
  // BUG-6128：只看本轮探测真正超时或连不上的地址，不把缓存、证书错误、
  // 不支持 ping 的旧端点当成离线。路由层仍会先并发探测、尝试 mDNS 和隧道。
  final Set<String> unreachable = <String>{};
  Future<bool> checkRoute(FushiClientUrl row, String? hostId) async {
    void markOffline() => unreachable.add(interconnectPersistedUrl(row.url));
    if (probe == null) {
      return defaultInterconnectAddressProbe(
        row,
        hostId,
        onUnreachable: markOffline,
      );
    }
    final bool ok = await probe(row, hostId);
    if (!ok) markOffline();
    return ok;
  }

  final InterconnectRankedCandidates ranked =
      await rankInterconnectCandidatesDetailed(
        members,
        probe: skipUnreachableRoutes
            ? checkRoute
            : probe ?? defaultInterconnectAddressProbe,
      );
  if (unreachable.isEmpty) {
    return (members: members, ranked: ranked.ranked, withheld: ranked.withheld);
  }
  final List<FushiClientUrl> candidates = <FushiClientUrl>[
    for (final FushiClientUrl row in ranked.ranked)
      if (!unreachable.contains(interconnectPersistedUrl(row.url))) row,
  ];
  if (candidates.isEmpty && ranked.ranked.isNotEmpty) {
    reportInterconnectCandidateUnreachable(ranked.ranked.first);
  }
  return (
    members: members,
    ranked: candidates,
    withheld: ranked.withheld + ranked.ranked.length - candidates.length,
  );
}

/// 一台 host（+ 会话绑定）的能力表缓存槽（[InterconnectHostChannel.capabilities]）：
/// [signature] 是写入时的配对配置签名，[response] 是带 ETag 的 200 + JSON 对象应答
/// （null = 还在飞 / 没拿到可缓存的应答），[etag] 是它的 ETag，[flight] 是在途那一次请求。
final class _CapabilitiesSlot {
  _CapabilitiesSlot(this.signature);
  final String signature;
  InterconnectChannelResponse? response;
  String? etag;
  Future<InterconnectChannelResponse>? flight;
}

final Map<String, _CapabilitiesSlot> _capabilitiesSlots =
    <String, _CapabilitiesSlot>{};

/// 测试用：清空能力表缓存（含在途记录）。
@visibleForTesting
void resetInterconnectCapabilitiesCache() => _capabilitiesSlots.clear();

/// [InterconnectHostChannel] 的测试缝：给一次发送（发往地址 [address]、带凭据
/// [token]）换一个 client。返回的 client 不得关掉 [real]（它归通道所有）。
typedef InterconnectDebugTransport =
    http.Client Function(
      http.Client real,
      FushiClientUrl address,
      String token,
    );

class InterconnectHostChannel {
  InterconnectHostChannel({
    required InterconnectPairingSource repo,
    required this.host,
    InterconnectHostBinding? binding,
    http.Client Function()? plainClientFactory,
    http.Client Function(String expectedFingerprint)? pinnedClientFactory,
    InterconnectAddressProbe? probe,
    InterconnectRowFilter? rowFilter,
    this.skipUnreachableRoutes = false,
    InterconnectDebugTransport? debugTransport,
  }) : _repo = repo,
       _binding = binding,
       _plainFactory = plainClientFactory,
       _pinnedFactory = pinnedClientFactory,
       _probe = probe,
       _rowFilter = rowFilter,
       _debugTransport = debugTransport;

  final InterconnectPairingSource _repo;
  final InterconnectHostRef host;
  final InterconnectHostBinding? _binding;

  /// 会话绑定（凭据 / 指纹）；null = 不绑定。会话层据此判断「换绑后还是不是同一条
  /// 通道」（是就原样复用，不关不建）。
  InterconnectHostBinding? get binding => _binding;

  /// 测试缝：给这条通道建明文 client 的工厂（建出的 client 归通道所有）。null（生产）
  /// → 租用进程级共享的明文 client（[_SharedPlainClient]）。
  final http.Client Function()? _plainFactory;
  http.Client? _plainClient;
  bool _leasedSharedPlain = false;

  /// 建出的 client 归通道所有。null → 默认钉扎 client（能识别证书不符）。
  final http.Client Function(String expectedFingerprint)? _pinnedFactory;
  final InterconnectAddressProbe? _probe;

  /// 测试缝：包住每次发送用的 client（选路、钉扎闸、换地址、错误分型照常跑，
  /// 只换最底下那一跳）。null（生产）→ 原样发。
  final InterconnectDebugTransport? _debugTransport;

  /// 在「属于这台 host」之外再筛一道地址行（跨 host 逐台 fallback 的调用方只发给
  /// 开着某个开关的地址行）。null = 不筛。
  final InterconnectRowFilter? _rowFilter;

  /// 不再逐条重拨本次选路已经判定连不上的地址。
  final bool skipUnreachableRoutes;

  /// 按规范化指纹缓存的钉扎 client（全部归通道所有）。
  final Map<String, http.Client> _pinned = <String, http.Client>{};

  /// 默认钉扎 client 的证书回调拒绝过的 `host:port`：握手异常时据此判定「证书
  /// 不符」，与握手中断等传输失败区分开。
  final Set<String> _certRejected = <String>{};

  /// 在途等待的取消回调：[close] 逐个触发；等待结束即注销，长寿通道不攒闭包。
  final Set<void Function()> _onClose = <void Function()>{};
  bool _closed = false;

  /// 已退役（[retire]）：不再接新请求，在途的跑完就关。
  bool _retired = false;

  /// 在途请求数 + 已交出、还没读完 / 取消的流式应答数。
  int _inFlight = 0;

  bool get isClosed => _closed;

  /// 硬关：关掉本通道的全部 client；在途请求、已交出的流与之后的 send 一律以
  /// cancelled 收尾。只给「这条通道的结果已经没人要了」的场合（登出、调用方 dispose）。
  void close() {
    if (_closed) return;
    _closed = true;
    for (final void Function() cancel in List<void Function()>.of(_onClose)) {
      cancel();
    }
    _onClose.clear();
    for (final http.Client c in _pinned.values) {
      c.close();
    }
    _pinned.clear();
    if (_leasedSharedPlain) {
      _leasedSharedPlain = false;
      _SharedPlainClient.release();
    } else {
      _plainClient?.close();
    }
    _plainClient = null;
  }

  /// 退役：之后的 send / open 抛 cancelled，在途请求与已交出的流式应答照常跑完，
  /// 全部结束后才关 client。会话换到另一条通道时旧通道走这里——在途的大文件上传 /
  /// 包下载不因为换绑被砍断重来，非幂等写入也不会落进「host 执行了没有不可知」。
  void retire() {
    if (_closed || _retired) return;
    _retired = true;
    if (_inFlight == 0) close();
  }

  void _releaseInFlight() {
    _inFlight--;
    if (_retired && _inFlight == 0) close();
  }

  static const InterconnectChannelException _cancelled =
      InterconnectChannelException(InterconnectChannelFailure.cancelled);

  /// 明文 client：生产路径租用进程级共享的那一份（[_SharedPlainClient]），各功能
  /// client 的多条通道复用同一批 keep-alive 连接，出口只有一种（应用代理裁决 + 建连
  /// 超时）。测试经 [_plainFactory] 换掉。
  http.Client get _plain {
    final http.Client? existing = _plainClient;
    if (existing != null) return existing;
    final http.Client Function()? factory = _plainFactory;
    if (factory != null) return _plainClient = factory();
    _leasedSharedPlain = true;
    return _plainClient = _SharedPlainClient.acquire();
  }

  http.Client _pinnedClientFor(String fingerprint) {
    final String key = canonicalSha256Fingerprint(fingerprint) ?? fingerprint;
    return _pinned.putIfAbsent(key, () {
      final http.Client Function(String)? factory = _pinnedFactory;
      if (factory != null) return factory(fingerprint);
      final HttpClient inner = createPinnedHttpClient(
        expectedFingerprint: fingerprint,
        connectionTimeout: kInterconnectConnectTimeout,
        onPinMismatch: (String certHost, int port) {
          _certRejected.add('$certHost:$port');
        },
      );
      return IOClient(inner);
    });
  }

  /// `GET /api/capabilities`，经进程级能力表缓存做条件请求重验（BUG-5603）。
  ///
  /// 互联 client 上的所有能力探测（视频遥控、远程复习、AI 转发、代下载、任务、
  /// 订阅、漫画 OCR、音乐、BT 引擎…）都走这里，不再各自直发：此前视频页每切一次
  /// tab 就对每台已配对 host 整份拉一次能力表，各功能入口也各拉各的。
  ///
  /// - **不设有效期**：能力表随 host 的设置实时变化（开关、就绪状态），任何有效期都会让
  ///   host 改完设置后 client 一段时间内看到旧值。每次调用都问 host，但缓存里有这台
  ///   host 带 ETag 的应答时带 `If-None-Match`：正文没变 host 回 304 空体，这里返回缓存
  ///   的那份（`via` 换成这次实际走的地址）；变了 host 回 200 新正文，写回缓存。
  /// - **老 host**（应答不带 ETag）：不缓存，每次整份请求（同改动前），绝不拿旧值顶替。
  /// - **失效**：取消配对、重新配对、地址或身份变了，配置签名随之变化，旧条目当场作废
  ///   （不带旧 ETag 去问新配置）。
  /// - **在途合并**：同一键已有请求在飞时共用它的结局（成功或失败），不另发。发起方
  ///   的通道被关掉（cancelled）而本通道没关时，本通道自己重发一次。
  /// - **失败不缓存**：连不上 / 凭据被拒 / 非 200 / 非 JSON 一律不进缓存，下一次照常
  ///   整份重试。
  Future<InterconnectChannelResponse> capabilities({
    required Duration timeout,
  }) async {
    if (_closed) throw _cancelled;
    final InterconnectHostBinding? binding = _binding;
    final String key =
        '${host.key}\n${binding?.token ?? ''}\n${binding?.fingerprint ?? ''}';
    final String signature = await _capabilitiesSignature();
    if (_closed) throw _cancelled;
    final _CapabilitiesSlot? existing = _capabilitiesSlots[key];
    final _CapabilitiesSlot? slot =
        existing != null && existing.signature == signature ? existing : null;
    final Future<InterconnectChannelResponse>? inFlight = slot?.flight;
    if (inFlight != null) {
      try {
        final InterconnectChannelResponse response = await inFlight;
        if (_closed) throw _cancelled;
        return response;
      } on InterconnectChannelException catch (e) {
        if (_closed) throw _cancelled;
        // 发起方自己的通道被关掉了：那不是这台 host 的结局，本通道重发。
        if (e.kind != InterconnectChannelFailure.cancelled) rethrow;
      }
    }
    final _CapabilitiesSlot mine = _CapabilitiesSlot(signature);
    final InterconnectChannelResponse? cached = slot?.response;
    final String? cachedEtag = slot?.etag;
    if (cached != null && cachedEtag != null) {
      mine
        ..response = cached
        ..etag = cachedEtag;
    }
    _capabilitiesSlots[key] = mine;
    final Future<InterconnectChannelResponse> flight = _revalidateCapabilities(
      mine,
      timeout,
    );
    mine.flight = flight;
    try {
      return await flight;
    } finally {
      mine.flight = null;
      if (mine.response == null && identical(_capabilitiesSlots[key], mine)) {
        _capabilitiesSlots.remove(key);
      }
    }
  }

  /// 发一次能力表请求：[slot] 里有缓存就带 `If-None-Match` 重验；304 → 缓存那份，200 +
  /// ETag + JSON 对象 → 写回 [slot]，其余（含老 host 不带 ETag 的 200）清掉 [slot] 的缓存。
  Future<InterconnectChannelResponse> _revalidateCapabilities(
    _CapabilitiesSlot slot,
    Duration timeout,
  ) async {
    final InterconnectChannelResponse? cached = slot.response;
    final String? cachedEtag = slot.etag;
    final InterconnectChannelResponse response;
    try {
      response = await send(
        'GET',
        '/api/capabilities',
        timeout: timeout,
        headers: <String, String>{
          if (cached != null && cachedEtag != null) 'If-None-Match': cachedEtag,
        },
      );
    } on Object {
      slot
        ..response = null
        ..etag = null;
      rethrow;
    }
    if (response.statusCode == 304 && cached != null) {
      return InterconnectChannelResponse(
        statusCode: cached.statusCode,
        bodyBytes: cached.bodyBytes,
        headers: cached.headers,
        via: response.via,
      );
    }
    final String? etag = response.headers['etag'];
    if (response.statusCode == 200 &&
        etag != null &&
        etag.isNotEmpty &&
        response.jsonObject != null) {
      slot
        ..response = response
        ..etag = etag;
    } else {
      slot
        ..response = null
        ..etag = null;
    }
    return response;
  }

  /// 这台 host 当前配对配置的签名：成员行的地址 / 启用 / 凭据 / 指纹 / 设备名。
  /// 任一变化 = 取消配对 / 重新配对 / 换地址 / 换身份，能力表缓存作废。
  Future<String> _capabilitiesSignature() async {
    final HostIdentityBook<FushiClientUrl> book = await _repo
        .getHostIdentityBook();
    // 换行做分隔符：URL / 指纹 / token 里都不会出现裸换行，拼不出歧义签名。
    final StringBuffer buffer = StringBuffer();
    for (final FushiClientUrl u in book.rows) {
      if (!host.matches(u, book)) continue;
      buffer
        ..write('\n')
        ..write(u.url)
        ..write('\n')
        ..write(u.enabled)
        ..write('\n')
        ..write(book.identityOf(u))
        ..write('\n')
        ..write(u.token ?? '')
        ..write('\n')
        ..write(u.fingerprintSha256 ?? '')
        ..write('\n')
        ..write(u.deviceName ?? '');
    }
    return buffer.toString();
  }

  /// 发一次请求。[timeout] 覆盖「建连 → 响应头 → 读完响应体」整段（跨候选共用）；
  /// null = 不设整段期限，只给**流式上传**用（请求体发送时长与文件大小成正比，host
  /// 收尾可能分钟级，固定值封顶会砍断合法的慢传输）。
  /// [idempotent] 缺省 = method 是 GET / HEAD。
  ///
  /// 2xx / 3xx 与 4xx（401 除外）原样返回：那是 host 的回答，换同一台 host 的另一条
  /// 地址只会得到同样的回答。401 换下一条地址（per-peer 凭据）。
  ///
  /// 5xx 换同组下一条地址重试——公网 / 反代 / 隧道地址前面的中间层报 502 / 503 时，
  /// host 从局域网地址往往照常可达。**只有幂等请求换**：5xx 说明不了请求有没有被 host
  /// 执行——504 / 部分 502 是反代已经把请求转给 host、等应答超时或连接中断，host 可能
  /// 已经执行完；非幂等请求（制卡 POST 之类）换地址重发就是重复执行，所以原样交回那条
  /// 5xx（交给调用方按失败处理）。流式请求体已经写出也不换（流不重放）。其余地址都没
  /// 给出别的回答时，把最后一条 5xx 原样交回。
  Future<InterconnectChannelResponse> send(
    String method,
    String path, {
    Map<String, String> query = const <String, String>{},
    InterconnectRequestBody? body,
    required Duration? timeout,
    bool? idempotent,
    Map<String, String> headers = const <String, String>{},
  }) async {
    if (_closed || _retired) throw _cancelled;
    _inFlight++;
    try {
      final _Dispatched out = await _dispatch(
        method,
        path,
        query: query,
        body: body,
        timeout: timeout,
        idempotent: idempotent,
        headers: headers,
        buffered: true,
      );
      return out.buffered!;
    } finally {
      _releaseInFlight();
    }
  }

  /// 发一次请求，响应头到了就返回，响应体交调用方流式读（包下载、Range 读）。
  ///
  /// [firstByteTimeout] 覆盖「建连 → 响应头」（跨候选共用，null = 不设）；响应体的
  /// 停滞由调用方把关。选路、凭据、钉扎、换地址规则与 [send] 相同：响应头到达之前
  /// 失败的地址照常换下一条，401 换下一条。[abort] 完成时中止在途的建连 / 等响应头，
  /// 以 [InterconnectChannelFailure.cancelled] 收尾；响应头到了之后的取消由调用方
  /// 取消订阅完成。
  Future<InterconnectChannelStream> open(
    String method,
    String path, {
    Map<String, String> query = const <String, String>{},
    InterconnectRequestBody? body,
    Duration? firstByteTimeout,
    Map<String, String> headers = const <String, String>{},
    Future<void>? abort,
  }) async {
    if (_closed || _retired) throw _cancelled;
    _inFlight++;
    bool handedOff = false;
    try {
      final _Dispatched out = await _dispatch(
        method,
        path,
        query: query,
        body: body,
        timeout: firstByteTimeout,
        idempotent: null,
        headers: headers,
        buffered: false,
        abort: abort,
      );
      final InterconnectChannelStream res = out.streamed!;
      handedOff = true;
      return InterconnectChannelStream(
        statusCode: res.statusCode,
        headers: res.headers,
        via: res.via,
        stream: _trackStream(res.stream),
        contentLength: res.contentLength,
      );
    } finally {
      if (!handedOff) _releaseInFlight();
    }
  }

  /// 把交出去的响应体流记进在途数：读完 / 出错收尾 / 调用方取消订阅才算结束；通道
  /// 硬关时流以 cancelled 收尾并断开底层连接（明文 client 是共享的，不能靠关 client
  /// 断流）。
  Stream<List<int>> _trackStream(Stream<List<int>> source) {
    late final StreamController<List<int>> out;
    // 订阅在下面的 onClose / onCancel 闭包里取消。
    // ignore: cancel_subscriptions
    StreamSubscription<List<int>>? sub;
    bool finished = false;
    late final void Function() onClose;
    void finish() {
      if (finished) return;
      finished = true;
      _onClose.remove(onClose);
      _releaseInFlight();
    }

    onClose = () {
      final StreamSubscription<List<int>>? active = sub;
      if (active != null) {
        active.cancel().ignore();
      } else {
        source.listen(null).cancel().ignore();
      }
      finish();
      if (!out.isClosed) {
        out.addError(_cancelled);
        out.close().ignore();
      }
    };
    out = StreamController<List<int>>(
      sync: true,
      onListen: () {
        if (finished) return;
        sub = source.listen(
          out.add,
          onError: out.addError,
          onDone: () {
            finish();
            out.close().ignore();
          },
        );
      },
      onPause: () => sub?.pause(),
      onResume: () => sub?.resume(),
      onCancel: () async {
        final StreamSubscription<List<int>>? active = sub;
        if (active == null && !finished) {
          source.listen(null).cancel().ignore();
        }
        finish();
        await active?.cancel();
      },
    );
    _onClose.add(onClose);
    return out.stream;
  }

  Future<_Dispatched> _dispatch(
    String method,
    String path, {
    required Map<String, String> query,
    required InterconnectRequestBody? body,
    required Duration? timeout,
    required bool? idempotent,
    required Map<String, String> headers,
    required bool buffered,
    Future<void>? abort,
  }) async {
    final Stopwatch clock = Stopwatch()..start();
    final String upper = method.toUpperCase();
    final bool isIdempotent = idempotent ?? (upper == 'GET' || upper == 'HEAD');

    final InterconnectHostBinding? binding = _binding;
    final InterconnectCandidateSelection ranked =
        await interconnectRankedCandidates(
          _repo,
          member: (FushiClientUrl u, HostIdentityBook<FushiClientUrl> book) =>
              host.matches(u, book) &&
              (_rowFilter == null || _rowFilter(u, book)) &&
              (binding == null ||
                  (book.credentialOf(u) == binding.token &&
                      (host.resolve(book) is HostIdIdentity ||
                          u.fingerprintSha256 == binding.fingerprint))),
          probe: _probe,
          skipUnreachableRoutes: skipUnreachableRoutes,
        );
    if (_closed) throw _cancelled;
    final List<FushiClientUrl> members = ranked.members;
    if (members.isEmpty) {
      throw const InterconnectChannelException(
        InterconnectChannelFailure.notPaired,
      );
    }
    // 会话绑定了指纹时以它为准（会话开始时配对的那张证书）：同组学到的另一张
    // 证书的地址一律本地拒绝，不能借选路换掉会话的钉扎。
    String? pin = binding?.fingerprint;
    if (pin == null || pin.isEmpty) {
      pin = null;
      for (final FushiClientUrl u in members) {
        final String? fp = u.fingerprintSha256;
        if (fp != null && fp.isNotEmpty) {
          pin = fp;
          break;
        }
      }
    }

    bool hadCredential = false;
    bool authRejected = false;
    // 有地址只是传输失败（连不上 / 断开 / 超时 / 没轮到就没时间了）：结局是
    // unreachable 而不是证书不符——被钉扎闸拒掉的那条说明不了其余地址的情况。
    bool transportFailed = false;
    // 幂等请求换过地址：之前某次尝试的请求体已经开始写出。
    bool mayHaveDelivered = false;
    int certMismatch = 0;
    int localPinRefusal = 0;
    // 最后一次传输层失败 / 最后一条 401：随异常带给调用方做错误分型。
    Object? lastTransportError;
    InterconnectChannelResponse? lastRejection;
    bool externallyAborted = false;
    if (abort != null) {
      unawaited(
        abort.then((_) {}, onError: (Object _) {}).then((_) {
          externallyAborted = true;
        }),
      );
    }
    final bool streaming = body is _StreamBody;
    // 流式请求体一旦打开就不再换地址（见 [InterconnectRequestBody.stream]）。
    bool streamOpened = false;
    // 回过 5xx 的地址与那条应答：别的地址给出了回答就作废它们的选路胜出资格；全部
    // 地址都没有更好的回答时把最后一条 5xx 原样交回。
    final List<FushiClientUrl> serverErrorVia = <FushiClientUrl>[];
    _Dispatched? serverError;
    bool retriesServerError(int status) =>
        status >= 500 && isIdempotent && !streamOpened;
    void noteAnswered(FushiClientUrl winner) {
      for (final FushiClientUrl failed in serverErrorVia) {
        reportInterconnectCandidateUnreachable(failed);
      }
      reportInterconnectCandidateReached(winner);
    }

    for (final FushiClientUrl c in ranked.ranked) {
      if (_closed || externallyAborted) throw _cancelled;
      final Duration? remaining = timeout == null
          ? null
          : timeout - clock.elapsed;
      if (remaining != null && remaining <= Duration.zero) {
        transportFailed = true;
        lastTransportError ??= TimeoutException(
          'interconnect request',
          timeout,
        );
        break;
      }
      final Uri? uri = interconnectRequestUri(c.url, path, query);
      final String? token = interconnectTokenFor(c);
      if (uri == null || token == null) continue;
      hadCredential = true;

      // 本地钉扎闸：不发出任何字节。
      final String? fp = c.fingerprintSha256;
      final http.Client client;
      if (uri.isScheme('https') && fp != null && fp.isNotEmpty) {
        if (pin != null && !fingerprintEquals(fp, pin)) {
          localPinRefusal++;
          continue;
        }
        client = _pinnedClientFor(fp);
      } else {
        if (!interconnectPlaintextAllowed(uri, pin: pin)) {
          localPinRefusal++;
          continue;
        }
        client = _plain;
      }

      final _Attempt attempt = _Attempt(Completer<void>());
      final http.BaseRequest req = _buildRequest(
        upper,
        uri,
        token,
        body,
        attempt,
        headers,
      );

      final http.StreamedResponse streamed;
      try {
        final InterconnectDebugTransport? wrap = _debugTransport;
        streamed = await _guard(
          (wrap == null ? client : wrap(client, c, token)).send(req),
          remaining,
          attempt.abort,
          cancel: abort,
        );
      } on Exception catch (e) {
        // 只接传输层异常（建连 / TLS / 超时 / 断开）；Error 是本机程序错误，照常冲出。
        attempt.abandoned = true;
        if (streaming && attempt.bodyStarted) streamOpened = true;
        if (_closed || externallyAborted) throw _cancelled;
        lastTransportError = e;
        final String endpoint = '${uri.host}:${uri.port}';
        if (e is InterconnectPinRefused ||
            (e is TlsException && _certRejected.remove(endpoint))) {
          // 握手阶段被拒：一个请求字节都没发出，幂等与否都可以换下一条。
          certMismatch++;
          if (streamOpened) break;
          continue;
        }
        // 传输失败：这条若是选路缓存的胜者就作废，下一次请求重新竞速。
        reportInterconnectCandidateUnreachable(c);
        if (attempt.bodyStarted) {
          // 请求体已开始写出：host 可能已收到并执行。非幂等请求不重发，流式
          // 请求体不重放。
          if (!isIdempotent || streaming) {
            throw InterconnectChannelException(
              InterconnectChannelFailure.unreachable,
              mayHaveDelivered: true,
              cause: e,
            );
          }
          mayHaveDelivered = true;
        }
        // 没开始写请求体（建连被拒 / 建连超时 / DNS）：确定没送到，换下一条。
        transportFailed = true;
        continue;
      }
      if (streaming && attempt.bodyStarted) streamOpened = true;

      if (!buffered) {
        // 流式应答：响应头到了就交出去。401 在处理器之前就拒绝了，换下一条。
        if (streamed.statusCode == 401) {
          noteAnswered(c);
          streamed.stream.listen(null).cancel().ignore();
          authRejected = true;
          if (streamOpened) break;
          continue;
        }
        if (retriesServerError(streamed.statusCode)) {
          // 5xx：把（很小的）错误体读下来留作兜底回答，换下一条地址。
          Uint8List errorBody;
          try {
            errorBody = await _readBody(
              streamed.stream,
              timeout == null ? null : timeout - clock.elapsed,
            );
          } on Exception {
            // 错误体读不下来（断开 / 超时）只是没有兜底正文；Error 照常冲出。
            if (_closed) throw _cancelled;
            errorBody = Uint8List(0);
          }
          serverErrorVia.add(c);
          serverError = (
            buffered: null,
            streamed: InterconnectChannelStream(
              statusCode: streamed.statusCode,
              headers: _streamHeaders(streamed.headers),
              via: c,
              stream: Stream<List<int>>.value(errorBody),
              contentLength: errorBody.length,
            ),
          );
          continue;
        }
        noteAnswered(c);
        return (
          buffered: null,
          streamed: InterconnectChannelStream(
            statusCode: streamed.statusCode,
            headers: _streamHeaders(streamed.headers),
            via: c,
            stream: streamed.stream,
            contentLength: streamed.contentLength,
          ),
        );
      }

      final Uint8List bytes;
      try {
        bytes = await _readBody(
          streamed.stream,
          timeout == null ? null : timeout - clock.elapsed,
        );
      } on Exception catch (e) {
        attempt.abandoned = true;
        if (!attempt.abort.isCompleted) attempt.abort.complete();
        if (_closed) throw _cancelled;
        lastTransportError = e;
        // 传输失败：这条若是选路缓存的胜者就作废，下一次请求重新竞速。
        reportInterconnectCandidateUnreachable(c);
        // 响应头已经到了：请求已送达。
        if (!isIdempotent || streamOpened) {
          throw InterconnectChannelException(
            InterconnectChannelFailure.unreachable,
            mayHaveDelivered: true,
            cause: e,
          );
        }
        mayHaveDelivered = true;
        transportFailed = true;
        continue;
      }
      attempt.abandoned = true;
      if (_closed) throw _cancelled;

      final InterconnectChannelResponse response = InterconnectChannelResponse(
        statusCode: streamed.statusCode,
        bodyBytes: bytes,
        headers: streamed.headers,
        via: c,
      );
      if (retriesServerError(streamed.statusCode)) {
        serverErrorVia.add(c);
        serverError = (buffered: response, streamed: null);
        continue;
      }
      // 拿到了 host 的应答（含 401）：缓存刚作废时记它为胜者，后续请求不必再
      // 探一轮死地址（BUG-4278）。
      noteAnswered(c);
      if (streamed.statusCode == 401) {
        // 401 在处理器之前就拒绝了：非幂等也可以换下一条（per-peer 凭据）。
        authRejected = true;
        lastRejection = response;
        if (streamOpened) break;
        continue;
      }
      return (buffered: response, streamed: null);
    }

    if (authRejected) {
      throw InterconnectChannelException(
        InterconnectChannelFailure.authRejected,
        rejection: lastRejection,
      );
    }
    final _Dispatched? answered = serverError;
    if (answered != null) {
      // 没有别的地址给出回答：5xx 就是这台 host 此刻的回答，那条地址照常算可达。
      reportInterconnectCandidateReached(serverErrorVia.last);
      return answered;
    }
    if (!transportFailed && certMismatch + localPinRefusal > 0) {
      throw InterconnectChannelException(
        InterconnectChannelFailure.certificateMismatch,
        cause: lastTransportError,
      );
    }
    if (!transportFailed && !hadCredential && ranked.withheld == 0) {
      // 有成员但没有一条带得出凭据 / 拼得出地址：等同未配对。选路吃光了整段
      // 超时（冷启动 P2P 隧道）时一条都没轮到，说明不了凭据，按 unreachable
      // （临时失败）处理，不能报成永久的 notPaired。
      throw const InterconnectChannelException(
        InterconnectChannelFailure.notPaired,
      );
    }
    throw InterconnectChannelException(
      InterconnectChannelFailure.unreachable,
      mayHaveDelivered: mayHaveDelivered,
      cause: lastTransportError,
    );
  }

  /// 流式应答交给调用方的响应头。client 自动解压了 gzip 时流里是解码后的字节，而
  /// `Content-Length` 描述的是线上（压缩后）长度：交出去会被下载器当成声明总长做截断
  /// 校验，所以连同 `Content-Encoding` 一起去掉。
  static Map<String, String> _streamHeaders(Map<String, String> headers) {
    final String encoding = (headers['content-encoding'] ?? '').toLowerCase();
    if (encoding.isEmpty || encoding == 'identity') return headers;
    return <String, String>{
      for (final MapEntry<String, String> e in headers.entries)
        if (e.key != 'content-length' && e.key != 'content-encoding')
          e.key: e.value,
    };
  }

  http.BaseRequest _buildRequest(
    String method,
    Uri uri,
    String token,
    InterconnectRequestBody? body,
    _Attempt attempt,
    Map<String, String> headers,
  ) {
    final Stream<List<int>> Function() open;
    final int? contentLength;
    final String? contentType;
    switch (body) {
      case _StreamBody(
        open: final Stream<List<int>> Function() streamOpen,
        contentLength: final int? length,
        contentType: final String type,
      ):
        open = streamOpen;
        contentLength = length;
        contentType = type;
      case _JsonBody(:final Object? value):
        final Uint8List bytes = utf8.encode(jsonEncode(value));
        open = () => Stream<List<int>>.value(bytes);
        contentLength = bytes.length;
        // 与 http.Request 设 body 时补的 charset 一致（线上形状不变）。
        contentType = 'application/json; charset=utf-8';
      case _BytesBody(:final Uint8List bytes, contentType: final String type):
        open = () => Stream<List<int>>.value(bytes);
        contentLength = bytes.length;
        contentType = type;
      case null:
        open = () => const Stream<List<int>>.empty();
        contentLength = 0;
        contentType = null;
    }
    final _ChannelRequest req =
        _ChannelRequest(method, uri, attempt: attempt, open: open)
          ..followRedirects = false
          ..contentLength = contentLength
          ..headers.addAll(headers)
          ..headers['Authorization'] =
              'Basic ${base64Encode(utf8.encode('hibiki:$token'))}';
    if (contentType != null) req.headers['Content-Type'] = contentType;
    return req;
  }

  /// [future] 限时 [remaining]，并与通道关闭赛跑。超时 / 关闭时触发 [abort]
  /// （支持 Abortable 的 client 会真的中止连接），被丢下的 future 的错误吞掉不外溢。
  Future<T> _guard<T>(
    Future<T> future,
    Duration? remaining,
    Completer<void> abort, {
    Future<void>? cancel,
  }) {
    final Completer<T> out = Completer<T>();
    Timer? timer;
    late final void Function() onClose;
    void settle(void Function() complete) {
      if (out.isCompleted) return;
      timer?.cancel();
      _onClose.remove(onClose);
      complete();
    }

    void interrupt(Object error) => settle(() {
      if (!abort.isCompleted) abort.complete();
      out.completeError(error);
    });

    onClose = () => interrupt(_cancelled);
    _onClose.add(onClose);
    if (remaining != null) {
      timer = Timer(
        remaining,
        () => interrupt(TimeoutException('interconnect request', remaining)),
      );
    }
    if (cancel != null) {
      unawaited(
        cancel
            .then((_) {}, onError: (Object _) {})
            .then((_) => interrupt(_cancelled)),
      );
    }
    future.then(
      (T value) {
        if (out.isCompleted) {
          // 已超时 / 已取消后才到的响应：丢掉它的响应体，释放连接。
          if (value is http.StreamedResponse) {
            value.stream.listen(null).cancel().ignore();
          }
          return;
        }
        settle(() => out.complete(value));
      },
      onError: (Object e, StackTrace st) =>
          settle(() => out.completeError(e, st)),
    );
    return out.future;
  }

  /// 读完响应体，受剩余 deadline 与通道关闭约束；超时 / 关闭时取消订阅释放连接。
  Future<Uint8List> _readBody(Stream<List<int>> stream, Duration? remaining) {
    if (remaining != null && remaining <= Duration.zero) {
      stream.listen(null).cancel().ignore();
      return Future<Uint8List>.error(
        TimeoutException('interconnect response body', remaining),
      );
    }
    final Completer<Uint8List> out = Completer<Uint8List>();
    final BytesBuilder builder = BytesBuilder(copy: false);
    late final StreamSubscription<List<int>> sub;
    Timer? timer;
    late final void Function() onClose;
    void settle(void Function() complete) {
      if (out.isCompleted) return;
      timer?.cancel();
      _onClose.remove(onClose);
      complete();
    }

    void fail(Object error, [StackTrace? st]) => settle(() {
      sub.cancel().ignore();
      out.completeError(error, st);
    });

    onClose = () => fail(_cancelled);
    _onClose.add(onClose);
    if (remaining != null) {
      timer = Timer(
        remaining,
        () => fail(TimeoutException('interconnect response body', remaining)),
      );
    }
    sub = stream.listen(
      builder.add,
      onError: fail,
      onDone: () => settle(() => out.complete(builder.takeBytes())),
    );
    return out.future;
  }
}

/// 进程级共享的明文 client：互联的明文出口只有这一份（[createAppHttpClient]：应用
/// 代理裁决与 app 其余流量同一份——明文地址可能是公网地址；建连超时让死地址在整段
/// deadline 之前让出，同组下一条地址才来得及试）。各通道首次发明文请求时租用，
/// 关闭时归还；最后一个租约归还就关掉，不留空闲连接。钉扎 https 不走这里（不经
/// 代理，证书只认配对指纹，client 按通道建）。
abstract final class _SharedPlainClient {
  static http.Client? _client;
  static int _leases = 0;

  static http.Client acquire() {
    _leases++;
    return _client ??= IOClient(
      createAppHttpClient(connectionTimeout: kInterconnectConnectTimeout),
    );
  }

  static void release() {
    _leases--;
    if (_leases > 0) return;
    _leases = 0;
    _client?.close();
    _client = null;
  }
}

/// 进程级共享明文 client 当前的租约数（测试核对「通道关了就归还」）。
@visibleForTesting
int get debugInterconnectSharedPlainLeases => _SharedPlainClient._leases;

/// 测试缝适配：把测试手里的 [client] 包成通道的明文 client 工厂。通道关闭时不关
/// [client]（同一个假 client 常被多条通道、多次调用共用）。[client] 为 null → null
/// （走生产默认的共享明文 client）。
http.Client Function()? interconnectTestPlainClientFactory(
  http.Client? client,
) => client == null ? null : () => _UnownedClient(client);

final class _UnownedClient extends http.BaseClient {
  _UnownedClient(this._inner);
  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _inner.send(request);

  @override
  void close() {}
}

/// [InterconnectHostChannel._dispatch] 的结局：缓冲应答与流式应答二选一。
typedef _Dispatched = ({
  InterconnectChannelResponse? buffered,
  InterconnectChannelStream? streamed,
});

/// 一次尝试（一条地址）的请求体状态。
final class _Attempt {
  _Attempt(this.abort);

  /// 超时 / 关闭时触发：支持 Abortable 的 client 会真的中止连接。
  final Completer<void> abort;

  /// client 开始读请求体：连接已建立，请求可能已到达 host。
  bool bodyStarted = false;

  /// 通道已放弃这次尝试：之后 client 才来读请求体也不再打开（流不重放）。
  bool abandoned = false;

  bool get isAbandoned => abandoned || abort.isCompleted;
}

/// 请求体在 client 真正开始写出时才取流：握手被拒 / 建连失败的尝试不会打开流，
/// 并据此记下「请求体是否开始写出」（区分「确定没送到」与「可能已送到」）。
final class _ChannelRequest extends http.BaseRequest with http.Abortable {
  _ChannelRequest(
    super.method,
    super.url, {
    required _Attempt attempt,
    required Stream<List<int>> Function() open,
  }) : _attempt = attempt,
       _open = open;

  final _Attempt _attempt;
  final Stream<List<int>> Function() _open;

  @override
  Future<void>? get abortTrigger => _attempt.abort.future;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(_deferred());
  }

  Stream<List<int>> _deferred() async* {
    if (_attempt.isAbandoned) {
      throw http.ClientException('interconnect attempt abandoned', url);
    }
    _attempt.bodyStarted = true;
    yield* _open();
  }
}

/// host 上某项能力的探测失败原因。
enum InterconnectHostFailure {
  notPaired,
  unreachable,
  authRejected,
  certificateMismatch,

  /// host 没宣告该能力（老 host / 能力关着）。
  unsupported,

  /// host 回了非 200 / 非 JSON 的能力表。
  httpError,
}

sealed class InterconnectCapabilityOutcome<T> {
  const InterconnectCapabilityOutcome({
    required this.host,
    required this.label,
  });
  final InterconnectHostRef host;
  final String label;
}

final class InterconnectCapabilityAvailable<T>
    extends InterconnectCapabilityOutcome<T> {
  const InterconnectCapabilityAvailable({
    required super.host,
    required super.label,
    required this.target,
  });
  final T target;
}

final class InterconnectCapabilityUnavailable<T>
    extends InterconnectCapabilityOutcome<T> {
  const InterconnectCapabilityUnavailable({
    required super.host,
    required super.label,
    required this.failure,
    this.statusCode,
  });
  final InterconnectHostFailure failure;
  final int? statusCode;
}

/// 一组功能 client 复用的通道池：按 [InterconnectHostRef.key] 缓存到每台已配对 host 的
/// [InterconnectHostChannel]，关闭后拒绝新建并统一关掉在途通道。
final class InterconnectHostChannelPool {
  InterconnectHostChannelPool({
    required SyncRepository repo,
    http.Client? borrowedPlainClient,
    http.Client Function(String expectedFingerprint)? pinnedClientFactory,
  }) : _repo = repo,
       _borrowedPlain = borrowedPlainClient,
       _pinnedClientFactory = pinnedClientFactory;

  final SyncRepository _repo;
  final http.Client? _borrowedPlain;
  final http.Client Function(String expectedFingerprint)? _pinnedClientFactory;
  final Map<String, InterconnectHostChannel> _channels =
      <String, InterconnectHostChannel>{};
  bool _closed = false;

  /// 取（或按需创建）[host] 对应的通道；池已关闭时抛 [InterconnectChannelFailure.cancelled]。
  InterconnectHostChannel channelFor(InterconnectHostRef host) {
    if (_closed) {
      throw const InterconnectChannelException(
        InterconnectChannelFailure.cancelled,
      );
    }
    return _channels.putIfAbsent(
      host.key,
      () => InterconnectHostChannel(
        repo: _repo,
        host: host,
        plainClientFactory: interconnectTestPlainClientFactory(_borrowedPlain),
        pinnedClientFactory: _pinnedClientFactory,
      ),
    );
  }

  /// 关掉全部已建通道；幂等。
  void close() {
    if (_closed) return;
    _closed = true;
    for (final InterconnectHostChannel c in _channels.values) {
      c.close();
    }
    _channels.clear();
  }
}

/// 汇总 [host] 在 [book] 所有同组候选行上的首个非空证书指纹与设备名。
({String? fingerprintSha256, String? deviceName}) interconnectHostGroupMeta(
  HostIdentityBook<FushiClientUrl> book,
  InterconnectHostRef host,
) {
  String? pin;
  String? name;
  for (final FushiClientUrl u in book.rows) {
    if (!host.matches(u, book)) continue;
    final String? fp = u.fingerprintSha256;
    if (pin == null && fp != null && fp.isNotEmpty) pin = fp;
    final String? device = u.deviceName;
    if (name == null && device != null && device.isNotEmpty) name = device;
  }
  return (fingerprintSha256: pin, deviceName: name);
}

/// `GET /api/capabilities`（经 [InterconnectHostChannel.capabilities] 的条件请求重验，
/// 拿到的总是 host 此刻的能力表）；[parse] 返回 null = host 没宣告该能力 → unsupported。
/// 通道已关闭（cancelled）原样重抛。
Future<InterconnectCapabilityOutcome<T>> probeInterconnectCapability<T>(
  InterconnectHostChannel channel, {
  required String label,
  required T? Function(Map<String, dynamic> caps, FushiClientUrl via) parse,
  required Duration timeout,
}) async {
  InterconnectCapabilityOutcome<T> unavailable(
    InterconnectHostFailure failure, [
    int? statusCode,
  ]) => InterconnectCapabilityUnavailable<T>(
    host: channel.host,
    label: label,
    failure: failure,
    statusCode: statusCode,
  );

  final InterconnectChannelResponse response;
  try {
    response = await channel.capabilities(timeout: timeout);
  } on InterconnectChannelException catch (e) {
    return switch (e.kind) {
      InterconnectChannelFailure.cancelled => throw e,
      InterconnectChannelFailure.notPaired => unavailable(
        InterconnectHostFailure.notPaired,
      ),
      InterconnectChannelFailure.unreachable => unavailable(
        InterconnectHostFailure.unreachable,
      ),
      InterconnectChannelFailure.authRejected => unavailable(
        InterconnectHostFailure.authRejected,
      ),
      InterconnectChannelFailure.certificateMismatch => unavailable(
        InterconnectHostFailure.certificateMismatch,
      ),
    };
  }
  final int status = response.statusCode;
  if (status == 404 || status == 405) {
    return unavailable(InterconnectHostFailure.unsupported);
  }
  if (status != 200) {
    return unavailable(InterconnectHostFailure.httpError, status);
  }
  final Map<String, dynamic>? caps = response.jsonObject;
  if (caps == null) return unavailable(InterconnectHostFailure.httpError, 200);
  final T? target = parse(caps, response.via);
  if (target == null) return unavailable(InterconnectHostFailure.unsupported);
  return InterconnectCapabilityAvailable<T>(
    host: channel.host,
    label: label,
    target: target,
  );
}

// ── 数据面：已选定地址上的直连 ────────────────────────────────────────────────
//
// 控制面（带配对凭据的 API 请求）一律经 [InterconnectHostChannel]。下面这组是它的
// 数据面补充，只做「在**一条已经选定的地址**上建连」这一件事，不选路、不重试、不换
// 地址：
// - 后台 isolate 里的包下载（isolate 里拿不到 [SyncRepository]，建不了通道）；
// - 配对前「测试连接」对用户填的那一条地址的探测（此时还没有配对，建不了通道）。
// 互联 client 里新建 `HttpClient` / 钉扎 client 的地方只有本文件
// （`sync_remote_channel_guard_test.dart`）。

/// 一条已选定的互联地址：基址 + 这条地址的配对凭据 + 钉扎指纹（明文为 null）。
/// 字段都是可跨 isolate 传递的值。
@immutable
final class InterconnectRoute {
  const InterconnectRoute({
    required this.baseUrl,
    required this.token,
    this.fingerprint,
  });

  /// [WebDavOps.normalizeUrl] 之后的基址。
  final String baseUrl;
  final String token;
  final String? fingerprint;

  bool get pinned => fingerprint != null && fingerprint!.isNotEmpty;

  String get authorization =>
      'Basic ${base64Encode(utf8.encode('hibiki:$token'))}';

  /// 这条地址的专用 client：钉了指纹走钉扎 client（只认配对那张自签证书），否则走
  /// app 出站 client。调用方负责关闭。
  HttpClient openClient({Duration? connectionTimeout}) => pinned
      ? createPinnedHttpClient(
          expectedFingerprint: fingerprint!,
          connectionTimeout: connectionTimeout,
        )
      : createAppHttpClient(connectionTimeout: connectionTimeout);

  /// 在 [client] 上开一条带配对凭据的请求（不跟随重定向）。
  Future<HttpClientRequest> openRequest(
    HttpClient client,
    String method,
    Uri uri,
  ) async {
    final HttpClientRequest request = await client.openUrl(method, uri);
    request.followRedirects = false;
    request.headers.set('Authorization', authorization);
    return request;
  }
}

/// 在 [route] 上做一次带凭据的连接测试（`PROPFIND` 基址，`Depth: 0`），整段限时
/// [timeout]。通过 → 正常返回；凭据被拒（401）→ [SyncAuthError]
/// （[SyncAuthFailureKind.pairingRejected]）；403 → 带 host 原文的 [SyncAuthError]；
/// 其余失败 → [SyncBackendError]。
Future<void> testInterconnectRoute(
  InterconnectRoute route, {
  required Duration timeout,
}) async {
  // 连接超时与整段限时同值：外层 `.timeout` 管不住底层 connect，不设的话每探一次
  // 死地址就泄漏一个最长 60s 的挂起 socket。
  final HttpClient client = route.openClient(connectionTimeout: timeout);
  try {
    await () async {
      final HttpClientRequest request = await route.openRequest(
        client,
        'PROPFIND',
        Uri.parse(route.baseUrl),
      );
      request.headers.set('Depth', '0');
      request.headers.set('Content-Type', 'application/xml; charset=utf-8');
      request.add(utf8.encode(WebDavOps.propfindBody));
      final HttpClientResponse response = await request.close();
      if (response.statusCode == 403) {
        // BUG-1323：403 是服务端的策略拒绝，把 host 的原文带给用户。
        checkSyncHttpStatus(
          403,
          'PROPFIND ${route.baseUrl}',
          serverReason: await readSyncErrorBody(response),
          // BUG-2377：互联的凭据是配对 token，不是登录会话。
          unauthorizedKind: SyncAuthFailureKind.pairingRejected,
        );
      }
      await response.drain<void>();
      if (response.statusCode == 401) {
        throw SyncAuthError(
          'Authentication failed',
          kind: SyncAuthFailureKind.pairingRejected,
        );
      }
      if (response.statusCode >= 400) {
        throw SyncBackendError('Server returned ${response.statusCode}');
      }
    }().timeout(timeout);
  } on SyncAuthError {
    rethrow;
  } on SyncBackendError {
    rethrow;
  } on TimeoutException {
    rethrow;
  } on Exception catch (e) {
    throw SyncBackendError('Connection failed: $e');
  } finally {
    // force：普通 close 不会取消卡在 connect 上的 socket。
    client.close(force: true);
  }
}

/// 配对签发前取证（拍板台 `design-b5-host-repair-evidence` a，v1 老 host 路径）：在
/// [route] 这一条地址上用它的凭据问一次（[probeInterconnectCredential]），host 接受
/// 即证明它是这份凭据的签发者。此时新凭据还没签发、建不了通道，所以和「测试连接」
/// 一样走单地址数据面：client 由 [InterconnectRoute.openClient] 建（钉了指纹走钉扎
/// client），用完即关。
Future<bool> probeInterconnectRouteCredential(
  InterconnectRoute route, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final http.Client client = IOClient(
    route.openClient(connectionTimeout: timeout),
  );
  try {
    return await probeInterconnectCredential(
      client: client,
      baseUrl: route.baseUrl,
      credential: route.token,
      timeout: timeout,
    );
  } finally {
    client.close();
  }
}
