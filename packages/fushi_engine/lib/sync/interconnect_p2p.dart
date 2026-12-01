import 'dart:async';
import 'dart:io' show InternetAddress, InternetAddressType;

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_p2p/fushi_p2p.dart';
import 'package:meta/meta.dart';

export 'package:fushi_p2p/fushi_p2p.dart'
    show
        FushiP2pConnStatus,
        FushiP2pException,
        FushiP2pInfo,
        FushiP2pPathKind,
        NativeLibraryUnavailableError;

/// 互联 P2P 隧道（iroh，dumbpipe 形态）的进程级运行时
/// （docs/specs/2026-09-28-interconnect-remote-reach.md §5 / §6）。
///
/// 一个进程一个 iroh 端点：host 用它接受入站隧道，client 用它开本地转发口。
/// 原生库（fushi_p2p）是硬依赖：加载不了是部署缺陷，[InterconnectP2pRuntime.ensure] 原样抛出。

/// host 侧「允许经 P2P 隧道远程连接」（默认关：开启后会连 iroh 公共中继与发现
/// 服务，对端 / 中继能看到本机 IP，属于隐私选择）。app 与无头服务端同一个键。
const String kInterconnectP2pEnabledPref = 'interconnect_p2p_enabled';

/// 本机 iroh 私钥（hex）。**设备本地**：随备份外带会让两台设备同一个 NodeId。
const String kInterconnectP2pSecretPref = 'interconnect_p2p_secret_key';

/// 自建 iroh-relay 地址（JSON 字符串数组）；空 = iroh 默认公共中继。
const String kInterconnectP2pRelayUrlsPref = 'interconnect_p2p_relay_urls';

/// 地址集里的 P2P 地址：`p2p://<nodeId>`，host 开着 TLS 时带 `tls=1`（隧道里
/// 跑的仍是自签 TLS，client 据此用 https + 钉扎指纹访问本地转发口）。
///
/// 另捎 host 的 home relay（`relay=`）与当前直连地址（`addr=`，可多个）作拨号
/// 提示：client 按提示直接拨，不依赖 n0 DNS / DHT 发现——发现服务在某些网络里
/// 解析不了时隧道照样建得起来。提示随地址集刷新，旧的会被 learned 更新替换。
String interconnectP2pUrl(
  String nodeId, {
  required bool tls,
  String? relayUrl,
  List<String> directAddrs = const <String>[],
}) {
  final List<String> q = <String>[
    if (tls) 'tls=1',
    if (relayUrl != null && relayUrl.isNotEmpty)
      'relay=${Uri.encodeQueryComponent(relayUrl)}',
    for (final String a in directAddrs) 'addr=${Uri.encodeQueryComponent(a)}',
  ];
  return 'p2p://$nodeId${q.isEmpty ? '' : '?${q.join('&')}'}';
}

/// NodeId 的合法形态，与原生 `EndpointId::from_str`（iroh-base 1.2
/// `decode_base32_hex`）同口径：64 位十六进制，或 52 位 RFC4648 base32（无填充、
/// 不区分大小写）。[Uri.host] 已转成小写，原生 hex 分支也只认小写。
///
/// 这是必要条件：形态合法但不在曲线上的公钥仍会在原生侧被拒，调用方照旧要接住
/// [FushiP2pException]。
final RegExp _nodeIdPattern = RegExp(r'^(?:[0-9a-f]{64}|[a-z2-7]{52})$');

/// 解析 [interconnectP2pUrl]；不是 P2P 地址、或 NodeId 形态不合法 → null。
///
/// NodeId 在解析阶段就校验：畸形链接里的 `p2p://xyz` 不会被当成 P2P 地址一路
/// 传到原生 `conn_status` / `client_forward` 才抛。
({String nodeId, bool tls, String? relayUrl, List<String> directAddrs})?
parseInterconnectP2pUrl(String url) {
  final Uri? uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'p2p') return null;
  if (!_nodeIdPattern.hasMatch(uri.host)) return null;
  final Map<String, List<String>> q = uri.queryParametersAll;
  final String? relay = q['relay']?.first;
  return (
    nodeId: uri.host,
    tls: q['tls']?.first == '1',
    relayUrl: (relay == null || relay.isEmpty) ? null : relay,
    directAddrs: q['addr'] ?? const <String>[],
  );
}

/// iroh 建连总是先走中继、几秒内打洞成功再升级直连；持续这么久仍只有中继路径，
/// 才算「打洞失败」。
const Duration kInterconnectRelayOnlyAfter = Duration(seconds: 20);

/// 跟踪到某个对端的路径，判断是否「一直走中继」。最常见的原因是任一端开着
/// Clash TUN / 全局 VPN 等改写 UDP 源端口的工具（对称 NAT 化），打洞必败——
/// 连得上但慢，用户完全不知道为什么，所以要在界面上说出来。
class InterconnectP2pPathTracker {
  DateTime? _relaySince;

  /// 喂一次状态，返回此刻是否已持续走中继满 [kInterconnectRelayOnlyAfter]。
  /// 断开 / 直连 / 混合路径都会重新计时。
  bool observe(FushiP2pConnStatus status, DateTime now) {
    if (!status.connected || status.path != FushiP2pPathKind.relay) {
      _relaySince = null;
      return false;
    }
    final DateTime since = _relaySince ??= now;
    return now.difference(since) >= kInterconnectRelayOnlyAfter;
  }
}

/// 当前进程开着的本地转发口（`127.0.0.1:<port>`）。这些口在字面上是回环地址，
/// 但背后是跨公网的隧道——按「局域网」给原画直传会把中继带宽打爆。画质判断等
/// 「是不是局域网」的判据必须先问这里。
///
/// 值是该口代表的持久 `p2p://` 地址（列表里存的那一行）。映射与转发口同生命
/// 周期：换提示撤口、关端点时随口一起回收，旧口不会再被当成隧道。
final Map<int, String> _tunnelPorts = <int, String>{};

bool _isLoopbackHost(String host) => host == '127.0.0.1' || host == 'localhost';

/// [host]:[port] 是否是本进程的 P2P 本地转发口。
bool isInterconnectTunnelOrigin(String host, int port) =>
    _isLoopbackHost(host) && _tunnelPorts.containsKey(port);

/// [host]:[port] 是本进程**仍存活**的转发口时，返回它代表的持久 `p2p://`
/// 地址；否则 null。
String? interconnectTunnelOriginUrl(String host, int port) =>
    _isLoopbackHost(host) ? _tunnelPorts[port] : null;

/// [InterconnectP2pNode] 用到的端点能力（窄接口：真实实现包 [FushiP2pEndpoint]，
/// 测试注入假端点）。
abstract interface class InterconnectP2pEndpointPort {
  int clientForward(
    String nodeId, {
    List<String> directAddrs,
    String? relayUrl,
  });
  bool stopForward(int port);
  FushiP2pConnStatus status(String nodeId);
  FushiP2pInfo info();
  void hostListen(int port);
  void hostStop();
  String? hostPeer(int port);

  /// 系统默认网络变了，让 iroh 重新探测路径。原生库没有这项能力 → false。
  bool networkChange();
  Future<void> closeAsync();
}

final class _FfiEndpointPort implements InterconnectP2pEndpointPort {
  _FfiEndpointPort(this._endpoint);

  final FushiP2pEndpoint _endpoint;

  @override
  int clientForward(
    String nodeId, {
    List<String> directAddrs = const <String>[],
    String? relayUrl,
  }) => _endpoint.clientForward(
    nodeId,
    directAddrs: directAddrs,
    relayUrl: relayUrl,
  );

  @override
  bool stopForward(int port) => _endpoint.stopForward(port);

  @override
  FushiP2pConnStatus status(String nodeId) => _endpoint.status(nodeId);

  @override
  FushiP2pInfo info() => _endpoint.info();

  @override
  void hostListen(int port) => _endpoint.hostListen(port);

  @override
  void hostStop() => _endpoint.hostStop();

  @override
  String? hostPeer(int port) => _endpoint.hostPeer(port);

  @override
  bool networkChange() => _endpoint.networkChange();

  @override
  Future<void> closeAsync() => _endpoint.closeAsync();
}

/// 本进程的 iroh 端点。
class InterconnectP2pNode {
  InterconnectP2pNode._(this._endpoint, this.nodeId);

  /// 测试装置：用假端点建节点。
  @visibleForTesting
  InterconnectP2pNode.forTesting(
    InterconnectP2pEndpointPort port,
    String nodeId,
  ) : this._(port, nodeId);

  final InterconnectP2pEndpointPort _endpoint;

  /// 本机 NodeId（公钥）。
  final String nodeId;

  /// nodeId → 本地转发口（按对端缓存，一台 host 一个口，所有连接复用）。
  final Map<String, int> _forwards = <String, int>{};

  /// nodeId → 建口时用的拨号提示。提示变了（host 换了 home relay / 重启换了
  /// UDP 口）就重建：在发现服务解析不了的网络里，旧提示意味着隧道永远不通
  /// （审查问题 11）。
  final Map<String, String> _forwardHints = <String, String>{};

  bool _closed = false;

  /// 作为 host：入站隧道 → `127.0.0.1:[loopbackPort]`（信任区监听口，见
  /// `FushiSyncServer.startP2pListener`）。
  void hostListen(int loopbackPort) => _endpoint.hostListen(loopbackPort);

  void hostStop() => _endpoint.hostStop();

  /// 作为 host：信任区监听口上对端端口 [remotePort] 对应的隧道对端 NodeId
  /// （交给 `FushiSyncServer.startP2pListener` 的 `peerResolver`）。已关闭 → null。
  String? hostPeer(int remotePort) =>
      _closed ? null : _endpoint.hostPeer(remotePort);

  /// 本端点当前信息（home relay / 直连地址，供地址集捎带拨号提示）。
  FushiP2pInfo info() => _endpoint.info();

  /// 作为 client：确保到 [remoteNodeId] 的本地转发口并返回端口。[relayUrl] /
  /// [directAddrs] 是拨号提示（见 [interconnectP2pUrl]）。[originUrl] 是这个口
  /// 代表的持久 `p2p://` 地址，供 [interconnectTunnelOriginUrl] 反查；映射随口
  /// 撤销 / 端点关闭一起回收。
  int forwardTo(
    String remoteNodeId, {
    String? relayUrl,
    List<String> directAddrs = const <String>[],
    required String originUrl,
  }) {
    final String hints = '${relayUrl ?? ''}|${directAddrs.join(',')}';
    final int? existing = _forwards[remoteNodeId];
    if (existing != null) {
      if (_forwardHints[remoteNodeId] == hints) {
        _tunnelPorts[existing] = originUrl;
        return existing;
      }
      _endpoint.stopForward(existing);
      _tunnelPorts.remove(existing);
      _forwards.remove(remoteNodeId);
    }
    final int port = _endpoint.clientForward(
      remoteNodeId,
      relayUrl: relayUrl,
      directAddrs: directAddrs,
    );
    _forwards[remoteNodeId] = port;
    _forwardHints[remoteNodeId] = hints;
    _tunnelPorts[port] = originUrl;
    return port;
  }

  /// 到 [remoteNodeId] 的路径状态（direct / relay / mixed / none）。节点已关闭
  /// → null（与 [hostPeer] 同口径）；原生调用失败照旧抛 [FushiP2pException]。
  FushiP2pConnStatus? status(String remoteNodeId) =>
      _closed ? null : _endpoint.status(remoteNodeId);

  /// 系统默认网络变了：通知 iroh 重新探测本机地址与到各对端的路径（连接没断、
  /// 路径已失效时只有它能让隧道换路）。已关闭 → 不调原生，返回 false；原生库
  /// 没有这项能力也是 false。原生调用失败照旧抛 [FushiP2pException]。
  bool networkChange() => _closed ? false : _endpoint.networkChange();

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _forwards.values.forEach(_tunnelPorts.remove);
    _forwards.clear();
    _forwardHints.clear();
    await _endpoint.closeAsync();
  }
}

/// 端点的单例 + 生命周期（单飞启动，配置变更后 [restart]）。
class InterconnectP2pRuntime {
  InterconnectP2pRuntime({
    required this.loadSecret,
    required this.saveSecret,
    required this.loadRelayUrls,
  });

  final Future<String?> Function() loadSecret;
  final Future<void> Function(String secretKeyHex) saveSecret;
  final Future<List<String>> Function() loadRelayUrls;

  InterconnectP2pNode? _node;
  Future<InterconnectP2pNode?>? _starting;

  /// 已启动的端点（未启动 → null，不触发启动）。
  InterconnectP2pNode? get current => _node;

  /// 测试装置：直接装入节点（[ensure] 随后原样返回它）。
  @visibleForTesting
  void debugInstall(InterconnectP2pNode? node) => _node = node;

  /// 确保端点已启动；启动失败 → null（已留痕）。原生库加载不了不算「启动失败」：
  /// fushi_p2p 是硬依赖，那是部署缺陷，[NativeLibraryUnavailableError] 原样抛给调用方。
  Future<InterconnectP2pNode?> ensure() {
    final InterconnectP2pNode? node = _node;
    if (node != null) return Future<InterconnectP2pNode?>.value(node);
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<InterconnectP2pNode?> _start() async {
    // 放在 try 之外：加载失败要带着库名与试过的路径抛出去，不并进下面的「启动失败 → null」。
    final FushiP2p library = FushiP2p.instance;
    try {
      final String? secret = await loadSecret();
      final FushiP2pEndpoint endpoint = FushiP2pEndpoint.create(
        library: library,
        secretKeyHex: (secret != null && secret.isNotEmpty) ? secret : null,
        relayUrls: await loadRelayUrls(),
      );
      final FushiP2pInfo info = endpoint.info();
      if (secret == null || secret.isEmpty) {
        await saveSecret(info.secretKeyHex);
      }
      final InterconnectP2pNode node = InterconnectP2pNode._(
        _FfiEndpointPort(endpoint),
        info.nodeId,
      );
      _node = node;
      return node;
    } on NativeLibraryUnavailableError {
      // 同上：哪一步触发的加载都不并进「启动失败 → null」。
      rethrow;
    } on Object catch (e, st) {
      engineLog.log('InterconnectP2p.start', e, st);
      return null;
    }
  }

  /// 中继配置变了：关掉旧端点，下次 [ensure] 按新配置重建。在飞的启动先落地
  /// 再关——否则它随后把按旧配置建的端点写回 [_node]（审查问题 11）。旧端点
  /// 关完（含等对端确认，最长数秒）才返回，新端点不会与它同 NodeId 双开。
  Future<void> restart() async {
    final Future<InterconnectP2pNode?>? starting = _starting;
    if (starting != null) await starting;
    final InterconnectP2pNode? node = _node;
    _node = null;
    await node?.close();
  }

  Future<void> dispose() => restart();

  /// 系统默认网络变了（平台信号 / 回到前台）。端点没启动就什么都不做——不为此
  /// 建端点，之后建的端点本来就从当前网络起步。原生失败只留痕：这是尽力而为的
  /// 提示，iroh 自己的周期探测仍在。
  void notifyNetworkChange() {
    final InterconnectP2pNode? node = _node;
    if (node == null) return;
    try {
      node.networkChange();
    } on Object catch (e, st) {
      engineLog.log('InterconnectP2p.networkChange', e, st);
    }
  }

  /// host 地址集里本机的 P2P 地址（端点未启动 / 还没有任何可用拨号提示 → 空）。
  List<InterconnectHostAddress> hostAddresses({required bool tls}) {
    final InterconnectP2pNode? node = _node;
    if (node == null) return const <InterconnectHostAddress>[];
    FushiP2pInfo? info;
    try {
      info = node.info();
    } on Object catch (e) {
      engineLog.logDiagnostic('InterconnectP2p.info', e);
    }
    final String? url = interconnectP2pPublishableUrl(
      node.nodeId,
      tls: tls,
      relayUrl: info?.relayUrl,
      directAddrs: info?.directAddrs ?? const <String>[],
    );
    if (url == null) return const <InterconnectHostAddress>[];
    return <InterconnectHostAddress>[
      InterconnectHostAddress(url: url, kind: InterconnectAddressKind.p2p),
    ];
  }
}

/// 把平台的「默认网络变了」信号流接到 [runtime]：每个事件转成一次
/// [InterconnectP2pRuntime.notifyNetworkChange]。取消返回的订阅即解绑。
/// 信号流报错（例如平台侧没注册这条通道）只留痕、订阅不断，之后的信号照常转。
StreamSubscription<void> bindInterconnectP2pNetworkSignals(
  InterconnectP2pRuntime runtime,
  Stream<void> signals,
) => signals.listen(
  (void _) => runtime.notifyNetworkChange(),
  onError: (Object e, StackTrace st) =>
      engineLog.log('InterconnectP2p.networkSignals', e, st),
);

/// host 该不该公布、公布成什么样的 `p2p://` 地址（纯函数，便于单测）。
///
/// 实测（docs/specs/2026-09-28-interconnect-remote-reach.md §9）：新上线的 host 要
/// 10–50 秒才能被 n0 DNS 发现，这段时间只凭 NodeId 拨号约一半失败；而端点连上
/// home relay 前（最长约 15 秒）`relayUrl` 为空。client 学到的地址要到下次学习才
/// 刷新，所以**只公布不经发现就能拨通的地址**：带中继，或至少一个可路由的直连
/// 地址。两样都没有 → null（先不公布，下次地址集请求时再算）。
String? interconnectP2pPublishableUrl(
  String nodeId, {
  required bool tls,
  required String? relayUrl,
  required List<String> directAddrs,
}) {
  final List<String> dialable = directAddrs
      .where(isInterconnectP2pDialableAddr)
      .toList(growable: false);
  final bool hasRelay = relayUrl != null && relayUrl.isNotEmpty;
  if (!hasRelay && dialable.isEmpty) return null;
  return interconnectP2pUrl(
    nodeId,
    tls: tls,
    relayUrl: relayUrl,
    directAddrs: dialable,
  );
}

/// iroh 报出的直连地址（`ip:port` / `[v6]:port`）对远端是否有拨号价值。
///
/// 剔除：`198.18.0.0/15`（RFC 2544 基准网段，Clash / FlClash 等 TUN 与 fake-ip
/// 恰好用它——实测 iroh 会把 TUN 网卡地址 198.18.0.1 当本机地址报出来）、回环、
/// 链路本地、未指定地址。这些发给对端只会白白多拨几次。
bool isInterconnectP2pDialableAddr(String hostPort) {
  final int colon = hostPort.lastIndexOf(':');
  if (colon <= 0) return false;
  String host = hostPort.substring(0, colon);
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  final InternetAddress? ip = InternetAddress.tryParse(host);
  if (ip == null || ip.isLoopback || ip.isLinkLocal) return false;
  final List<int> b = ip.rawAddress;
  if (b.every((int x) => x == 0)) return false;
  if (ip.type == InternetAddressType.IPv4) {
    if (b[0] == 198 && (b[1] == 18 || b[1] == 19)) return false;
  }
  return true;
}
