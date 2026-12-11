/// 互联「网络检测」：已配对设备逐地址连通性、局域网按设备 ID 找回新地址、本机网络
/// （局域网 IPv4 / IPv6 / 公网出口 / P2P 隧道）与「在外面能不能连回家」的结论。
///
/// 这里只放数据与判定（纯函数 + 一个可注入依赖的控制器），界面在
/// `pages/implementations/interconnect_network_check_page.dart`。
///
/// 「换成新地址」只处理**手输**地址（learned 地址由选路的局域网重新定位
/// [InterconnectLanRelocator] 自动补上新地址、由地址学习自动刷新）：手输地址永不
/// 自动改动（`FushiClientUrl.learned`），所以这里找到同一台设备的新地址后只**给出
/// 建议**，用户确认后才经 [replaceInterconnectManualAddress] 落库。身份核对与选路的
/// 重新定位同一标准：https 必须用本组已钉扎的证书指纹握手 + ping 回报的 hostId 一致；
/// 明文地址只在被替换的那条本来就是明文（用户自己选的明文）时才建议，靠 hostId 核对。
library;

import 'dart:async';

import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/sync/interconnect_lan_relocation.dart';
import 'package:fushi/src/sync/interconnect_network_probe.dart';
import 'package:fushi/src/sync/interconnect_p2p_app.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/lan_discovery_service.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_engine/sync/interconnect_p2p.dart';
import 'package:fushi_engine/sync/pairing/fushi_ping_client.dart';
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:meta/meta.dart';

/// 一条检测项的状态（界面上的点 / 图标颜色）。
enum InterconnectCheckTone { ok, warn, error, neutral }

// ───────────────────────────── 已配对设备 ─────────────────────────────

/// 一条地址的种类（显示用）：learned 行用 host 标注的种类，其余按 URL 推断。
enum InterconnectAddressLabel { lan, lanV6, ipv6, overlay, public, p2p }

InterconnectAddressLabel interconnectAddressLabelOf(FushiClientUrl row) {
  final String? kind = row.addressKind;
  if (kind != null) {
    for (final InterconnectAddressKind k in InterconnectAddressKind.values) {
      if (k.name == kind) return InterconnectAddressLabel.values.byName(k.name);
    }
  }
  final Uri? uri = Uri.tryParse(row.url);
  final String host = uri?.host ?? '';
  return switch (interconnectUrlRank(row.url)) {
    0 =>
      host.contains(':')
          ? InterconnectAddressLabel.lanV6
          : InterconnectAddressLabel.lan,
    1 => InterconnectAddressLabel.ipv6,
    2 => InterconnectAddressLabel.overlay,
    4 => InterconnectAddressLabel.p2p,
    _ => InterconnectAddressLabel.public,
  };
}

/// 一条地址的探测结果。
@immutable
class InterconnectAddressCheck {
  const InterconnectAddressCheck({
    required this.row,
    required this.reachable,
    this.latency,
    this.failure,
  });

  final FushiClientUrl row;
  final bool reachable;
  final Duration? latency;

  /// 不通的原因（null = 通，或原因未知）。
  final InterconnectAddressFailure? failure;

  InterconnectAddressLabel get label => interconnectAddressLabelOf(row);
}

/// 地址不通的原因（界面文案用）。
enum InterconnectAddressFailure {
  timeout,
  unreachable,
  tls,
  notFushi,

  /// 通了，但应答的不是这台设备（换了网络后同一地址是别人的机器）。
  otherDevice,

  /// P2P 隧道建不起来（运行时没装 / 端点起不来）。
  tunnelUnavailable,
}

/// 局域网里按设备 ID 找到、并已核对过身份的同一台设备的新地址：建议替换
/// [deadRow]（一条不通的手输地址）。
@immutable
class InterconnectRelocationSuggestion {
  const InterconnectRelocationSuggestion({
    required this.deadRow,
    required this.verified,
  });

  final FushiClientUrl deadRow;

  /// 新地址（带本组 hostId / 指纹 / 凭据，`learned` 恒 false——替换后仍是手输行）。
  final FushiClientUrl verified;

  String get newUrl => verified.url;
}

/// 一台已配对设备的检测结果。
@immutable
class InterconnectPeerCheck {
  const InterconnectPeerCheck({
    required this.name,
    required this.rows,
    required this.addresses,
    this.suggestion,
  });

  final String name;

  /// 这台设备的全部地址行（含停用的）。
  final List<FushiClientUrl> rows;

  /// 已启用地址的逐条结果（列表顺序 = 选路优先顺序）。
  final List<InterconnectAddressCheck> addresses;
  final InterconnectRelocationSuggestion? suggestion;

  bool get reachable =>
      addresses.any((InterconnectAddressCheck a) => a.reachable);

  /// 最快的一条通的地址。
  InterconnectAddressCheck? get best {
    InterconnectAddressCheck? out;
    for (final InterconnectAddressCheck a in addresses) {
      if (!a.reachable) continue;
      if (out == null ||
          (a.latency ?? Duration.zero) < (out.latency ?? Duration.zero)) {
        out = a;
      }
    }
    return out;
  }

  /// [url] 是不是这台设备的地址。
  bool owns(String url) => rows.any((FushiClientUrl r) => r.url == url);

  /// 有没有「在外面也能用」的路径：P2P、全局 IPv6、公网 / DDNS、组网。
  bool get hasRemotePath => rows.any(
    (FushiClientUrl r) => switch (interconnectAddressLabelOf(r)) {
      InterconnectAddressLabel.p2p ||
      InterconnectAddressLabel.ipv6 ||
      InterconnectAddressLabel.public ||
      InterconnectAddressLabel.overlay => true,
      InterconnectAddressLabel.lan || InterconnectAddressLabel.lanV6 => false,
    },
  );

  InterconnectCheckTone get tone {
    if (addresses.isEmpty) return InterconnectCheckTone.neutral;
    if (!reachable) return InterconnectCheckTone.error;
    return suggestion != null
        ? InterconnectCheckTone.warn
        : InterconnectCheckTone.ok;
  }
}

/// 探一条地址：可达性、延迟、身份（[hostId] 非空时 ping 回报的必须相同）。
typedef InterconnectAddressPinger =
    Future<InterconnectAddressCheck> Function(
      FushiClientUrl row,
      String? hostId,
    );

/// 默认探测：`p2p://` 先经选路同一个隧道解析器换成本地转发口；其余直接 ping
/// （https 带本行钉扎指纹）。超时与选路一致取 2 秒，P2P 打洞给 6 秒。
Future<InterconnectAddressCheck> pingInterconnectAddress(
  FushiClientUrl row,
  String? hostId,
) async {
  FushiClientUrl dial = row;
  final bool tunnel = row.url.startsWith('p2p://');
  if (tunnel) {
    final FushiClientUrl? resolved;
    try {
      resolved = await resolveInterconnectTransport(row);
    } on Object {
      return InterconnectAddressCheck(
        row: row,
        reachable: false,
        failure: InterconnectAddressFailure.tunnelUnavailable,
      );
    }
    if (resolved == null) {
      return InterconnectAddressCheck(
        row: row,
        reachable: false,
        failure: InterconnectAddressFailure.tunnelUnavailable,
      );
    }
    dial = resolved;
  }
  final Stopwatch watch = Stopwatch()..start();
  final InterconnectIdentityPing ping = await pingInterconnectAddressIdentity(
    dial,
    hostId,
    timeout: tunnel ? const Duration(seconds: 6) : const Duration(seconds: 2),
  );
  watch.stop();
  final FushiPingOutcome outcome = ping.outcome;
  if (!outcome.isOk) {
    return InterconnectAddressCheck(
      row: row,
      reachable: false,
      failure: switch (outcome.failure!) {
        FushiPingFailure.timeout => InterconnectAddressFailure.timeout,
        FushiPingFailure.unreachable => InterconnectAddressFailure.unreachable,
        FushiPingFailure.tls => InterconnectAddressFailure.tls,
        FushiPingFailure.notFushi => InterconnectAddressFailure.notFushi,
      },
    );
  }
  if (ping.hostIdMismatch) {
    return InterconnectAddressCheck(
      row: row,
      reachable: false,
      failure: InterconnectAddressFailure.otherDevice,
    );
  }
  return InterconnectAddressCheck(
    row: row,
    reachable: true,
    latency: watch.elapsed,
  );
}

/// 局域网里「自称是 [hostId]」的设备（mDNS TXT，无鉴权）。
typedef InterconnectLanDeviceLookup =
    Future<List<FushiDevice>> Function(String hostId);

/// 组内一致的钉扎指纹（与选路重新定位同一判据）：没有 / 不一致 → null。
String? _consistentPin(List<FushiClientUrl> group) {
  String? fp;
  for (final FushiClientUrl u in group) {
    final String? f = u.fingerprintSha256;
    if (f == null || f.isEmpty) continue;
    if (fp == null) {
      fp = f;
    } else if (!fingerprintEquals(fp, f)) {
      return null;
    }
  }
  return fp;
}

/// 给一台设备找「换成新地址」的建议：组里有不通的手输直连地址、有 hostId，且局域网
/// 里按设备 ID 找到的地址核对通过。[all] 是完整配对列表（新地址已归别的 host 时不建议）。
Future<InterconnectRelocationSuggestion?> findInterconnectRelocation({
  required List<FushiClientUrl> group,
  required List<InterconnectAddressCheck> checks,
  required List<FushiClientUrl> all,
  required InterconnectLanDeviceLookup lookup,
  required InterconnectAddressPinger pinger,
}) async {
  final String? hostId = _groupHostId(group);
  if (hostId == null) return null;
  final Set<String> deadManual = <String>{
    for (final InterconnectAddressCheck c in checks)
      if (!c.reachable && !c.row.learned && !c.row.url.startsWith('p2p://'))
        c.row.url,
  };
  if (deadManual.isEmpty) return null;
  final FushiClientUrl dead = group.firstWhere(
    (FushiClientUrl u) => deadManual.contains(u.url),
  );
  final List<FushiDevice> devices;
  try {
    devices = await lookup(hostId);
  } on Object {
    return null;
  }
  final String? pin = _consistentPin(group);
  final bool deadIsPlain = dead.url.toLowerCase().startsWith('http://');
  for (final FushiDevice d in devices) {
    if (d.deviceId != hostId) continue;
    final String url = Uri(
      scheme: d.tlsEnabled ? 'https' : 'http',
      host: d.host,
      port: d.port,
    ).toString();
    if (url == dead.url) continue;
    // 这条 URL 已归别的 host（地址归属闸，与配对写入同一判据）：不建议。
    if (interconnectAddressOwnerConflict(all, url, incomingHostId: hostId) !=
        null) {
      continue;
    }
    if (d.tlsEnabled && pin == null) continue;
    if (!d.tlsEnabled && !deadIsPlain) continue;
    final FushiClientUrl candidate = FushiClientUrl(
      url: url,
      enabled: dead.enabled,
      fingerprintSha256: d.tlsEnabled ? pin : null,
      deviceName: dead.deviceName,
      token: dead.token,
      hostId: hostId,
      lookupEnabled: dead.lookupEnabled,
    );
    final InterconnectAddressCheck probe = await pinger(candidate, hostId);
    if (probe.reachable) {
      return InterconnectRelocationSuggestion(
        deadRow: dead,
        verified: candidate,
      );
    }
  }
  return null;
}

String? _groupHostId(List<FushiClientUrl> group) {
  for (final FushiClientUrl u in group) {
    final String? id = HostIdentity.ownHostIdOf(u);
    if (id != null) return id;
  }
  return null;
}

/// 用户确认「换成新地址」后改配对列表（纯函数）：[deadUrl] 那条手输行原位换成
/// [verified] 的地址（仍是手输行，凭据 / 名字 / 开关沿用原行）；新 URL 若已作为这台
/// host 的 learned 行存在（选路重新定位刚补进来的）就并掉它。[deadUrl] 不在 / 是
/// learned 行 / 新 URL 已归别的 host → 原样返回同一实例（不写盘）。
List<FushiClientUrl> replaceInterconnectManualAddress(
  List<FushiClientUrl> list, {
  required String deadUrl,
  required FushiClientUrl verified,
}) {
  final int at = list.indexWhere((FushiClientUrl u) => u.url == deadUrl);
  if (at < 0) return list;
  final FushiClientUrl dead = list[at];
  if (dead.learned) return list;
  final String? hostId = HostIdentity.ownHostIdOf(verified);
  if (interconnectAddressOwnerConflict(
        list,
        verified.url,
        incomingHostId: hostId,
      ) !=
      null) {
    return list;
  }
  final FushiClientUrl replaced = FushiClientUrl(
    url: verified.url,
    enabled: dead.enabled,
    fingerprintSha256: verified.fingerprintSha256 ?? dead.fingerprintSha256,
    deviceName: dead.deviceName,
    token: dead.token ?? verified.token,
    hostId: HostIdentity.ownHostIdOf(dead) ?? hostId,
    lookupEnabled: dead.lookupEnabled,
  );
  return <FushiClientUrl>[
    for (int i = 0; i < list.length; i++)
      if (i == at) replaced else if (list[i].url != verified.url) list[i],
  ];
}

/// 把 [suggestion] 落库：改配对列表，并把按 URL 存的「下载执行设备」偏好跟着改到新
/// 地址（偏好存的正是被替换的那条时）。返回是否真的改了。
Future<bool> applyInterconnectRelocation(
  SyncRepository repo,
  InterconnectRelocationSuggestion suggestion, {
  String Function()? readExecutionHostUrl,
  Future<void> Function(String url)? writeExecutionHostUrl,
}) async {
  bool changed = false;
  await repo.updateFushiClientUrls((List<FushiClientUrl> current) {
    final List<FushiClientUrl> next = replaceInterconnectManualAddress(
      current,
      deadUrl: suggestion.deadRow.url,
      verified: suggestion.verified,
    );
    changed = !identical(next, current);
    return next;
  });
  if (changed &&
      readExecutionHostUrl != null &&
      writeExecutionHostUrl != null &&
      readExecutionHostUrl() == suggestion.deadRow.url) {
    await writeExecutionHostUrl(suggestion.newUrl);
  }
  return changed;
}

/// 网络检测用到的域服务（配对列表仓库 + 偏好仓库）。app 里由 `app_model.dart` 的
/// `interconnectNetworkCheckServicesProvider` 按本代库会话装配，打开检测页 / 弹「连不上」
/// 提示的调用方读它注入——检测页不 import `AppModel`（否则它会被拖进大 import 环）。
@immutable
final class InterconnectNetworkCheckServices {
  const InterconnectNetworkCheckServices({
    required this.repo,
    required this.prefs,
  });

  final SyncRepository repo;
  final PreferencesRepository prefs;

  /// 检测的真实依赖。
  InterconnectNetworkCheckDeps get deps =>
      InterconnectNetworkCheckDeps.of(repo);

  /// 落库「换成新地址」：改配对列表，并把按 URL 存的「下载执行设备」偏好跟着改。
  Future<bool> applyRelocation(InterconnectRelocationSuggestion suggestion) =>
      applyInterconnectRelocation(
        repo,
        suggestion,
        readExecutionHostUrl: () => prefs.downloadExecutionHostUrl,
        writeExecutionHostUrl: prefs.setDownloadExecutionHostUrl,
      );
}

// ───────────────────────────── P2P ─────────────────────────────

/// 本机 P2P 隧道端点此刻能不能用（连上了中继 = 不在一个网络时也能经它互通）。
enum InterconnectP2pState { available, unavailable }

/// 默认探测：取 app 的 P2P 运行时、确保端点启动，最多等 [wait] 看它连上中继。
Future<InterconnectP2pState> probeInterconnectP2p({
  Duration wait = const Duration(seconds: 4),
}) async {
  final InterconnectP2pRuntime? runtime = currentAppInterconnectP2pRuntime;
  if (runtime == null) return InterconnectP2pState.unavailable;
  try {
    final InterconnectP2pNode? node = await runtime.ensure().timeout(wait);
    if (node == null) return InterconnectP2pState.unavailable;
    final Stopwatch watch = Stopwatch()..start();
    while (true) {
      if (node.info().relayUrl != null) return InterconnectP2pState.available;
      if (watch.elapsed >= wait) return InterconnectP2pState.unavailable;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  } on Object {
    return InterconnectP2pState.unavailable;
  }
}

// ───────────────────────────── 报告与判定 ─────────────────────────────

/// 公网 IPv4 的判定。
enum InterconnectPublicV4Verdict {
  /// 本机网卡上直接就是公网 IPv4。
  onDevice,

  /// 路由器 WAN 口就是出口公网 IP（可做端口映射）。
  routerPublic,

  /// 运营商大内网（路由器 WAN 口 / 蜂窝网卡是 100.64/10 等非公网地址）。
  carrierNat,

  /// 有出口，但判断不了路由器是不是大内网（路由器没开 UPnP）。
  behindRouter,

  /// 连不出去 / 判断不了。
  unknown,
}

/// IP 是否固定的判定（只在读得到 MAC 的平台有意义）。
enum InterconnectMacVerdict {
  /// 本机正用随机（本地管理）MAC：路由器可能隔一阵给新 IP。
  randomized,

  /// 用的是硬件 MAC（还要在路由器上做 DHCP 保留才能固定 IP）。
  hardware,

  /// 这个平台读不到真实 MAC。
  unreadable,
}

/// IPv6 的判定。
enum InterconnectV6Verdict {
  /// 有全局单播地址，且经 IPv6 回显到了出口。
  global,

  /// 网卡上有全局单播地址，但经 IPv6 连不出去。
  globalNoRoute,

  /// 只有 ULA（fd00::）/ 链路本地（fe80::）。
  localOnly,

  /// 完全没有 IPv6。
  none,
}

/// 「在外面能连回家吗」。
enum InterconnectRemoteVerdict {
  /// 能直连（公网 IPv6 / 公网 IPv4）。
  direct,

  /// 能，经 P2P 隧道。
  p2p,

  /// 不能。
  no,

  /// 还没有可判断的对象（不是主机、也没有配对设备）。
  unknown,
}

/// 一次完整检测的结果。
@immutable
class InterconnectNetworkReport {
  const InterconnectNetworkReport({
    required this.checkedAt,
    required this.elapsed,
    required this.peers,
    required this.local,
    required this.mac,
    required this.macReadable,
    required this.publicV4,
    required this.publicV6,
    required this.upnpExternalV4,
    required this.p2p,
    required this.hosting,
    required this.port,
  });

  final DateTime checkedAt;
  final Duration elapsed;
  final List<InterconnectPeerCheck> peers;
  final InterconnectLocalNetwork local;

  /// 局域网 IPv4 所在网卡的 MAC（读不到 → null）。
  final InterconnectMacInfo? mac;
  final bool macReadable;
  final InterconnectPublicIpResult publicV4;
  final InterconnectPublicIpResult publicV6;

  /// 路由器经 UPnP 报的 WAN 口 IPv4（没开 / 不支持 → null）。
  final String? upnpExternalV4;
  final InterconnectP2pState p2p;

  /// 本机开着互联主机服务。
  final bool hosting;

  /// 本机互联端口（主机服务的监听端口）。
  final int port;

  InterconnectLocalAddress? get primaryLanV4 =>
      local.lanV4.isEmpty ? null : local.lanV4.first;

  InterconnectMacVerdict get macVerdict {
    final InterconnectMacInfo? m = mac;
    if (!macReadable || m == null) return InterconnectMacVerdict.unreadable;
    return m.locallyAdministered
        ? InterconnectMacVerdict.randomized
        : InterconnectMacVerdict.hardware;
  }

  InterconnectV6Verdict get v6Verdict {
    if (local.hasGlobalV6) {
      return publicV6.status == InterconnectPublicIpStatus.noRoute
          ? InterconnectV6Verdict.globalNoRoute
          : InterconnectV6Verdict.global;
    }
    if (local.ulaV6.isNotEmpty || local.linkLocalV6.isNotEmpty) {
      return InterconnectV6Verdict.localOnly;
    }
    return InterconnectV6Verdict.none;
  }

  InterconnectPublicV4Verdict get v4Verdict {
    final String? egress = publicV4.ip;
    if (local.cgnatV4.isNotEmpty) return InterconnectPublicV4Verdict.carrierNat;
    if (egress == null) return InterconnectPublicV4Verdict.unknown;
    if (local.publicV4.any((InterconnectLocalAddress a) => a.ip == egress)) {
      return InterconnectPublicV4Verdict.onDevice;
    }
    final String? wan = upnpExternalV4;
    if (wan != null) {
      if (wan == egress) return InterconnectPublicV4Verdict.routerPublic;
      if (isNonPublicIpv4(wan)) return InterconnectPublicV4Verdict.carrierNat;
    }
    return InterconnectPublicV4Verdict.behindRouter;
  }

  /// 本机作为「家」能否被直连。
  bool get _hostDirectlyReachable =>
      v6Verdict == InterconnectV6Verdict.global ||
      v4Verdict == InterconnectPublicV4Verdict.onDevice ||
      v4Verdict == InterconnectPublicV4Verdict.routerPublic;

  InterconnectRemoteVerdict get remoteVerdict {
    if (hosting) {
      if (_hostDirectlyReachable) return InterconnectRemoteVerdict.direct;
      return p2p == InterconnectP2pState.available
          ? InterconnectRemoteVerdict.p2p
          : InterconnectRemoteVerdict.no;
    }
    if (peers.isEmpty) return InterconnectRemoteVerdict.unknown;
    final bool anyDirect = peers.any(
      (InterconnectPeerCheck p) => p.rows.any((FushiClientUrl r) {
        final InterconnectAddressLabel l = interconnectAddressLabelOf(r);
        return l == InterconnectAddressLabel.ipv6 ||
            l == InterconnectAddressLabel.public;
      }),
    );
    final bool anyP2p = peers.any(
      (InterconnectPeerCheck p) => p.rows.any(
        (FushiClientUrl r) =>
            interconnectAddressLabelOf(r) == InterconnectAddressLabel.p2p,
      ),
    );
    if (anyDirect) return InterconnectRemoteVerdict.direct;
    if (anyP2p && p2p == InterconnectP2pState.available) {
      return InterconnectRemoteVerdict.p2p;
    }
    return InterconnectRemoteVerdict.no;
  }

  InterconnectCheckTone get lanTone => local.lanV4.isEmpty
      ? InterconnectCheckTone.neutral
      : InterconnectCheckTone.ok;

  InterconnectCheckTone get macTone => switch (macVerdict) {
    InterconnectMacVerdict.randomized => InterconnectCheckTone.warn,
    InterconnectMacVerdict.hardware => InterconnectCheckTone.ok,
    InterconnectMacVerdict.unreadable => InterconnectCheckTone.neutral,
  };

  InterconnectCheckTone get v6Tone => switch (v6Verdict) {
    InterconnectV6Verdict.global => InterconnectCheckTone.ok,
    InterconnectV6Verdict.globalNoRoute => InterconnectCheckTone.warn,
    InterconnectV6Verdict.localOnly ||
    InterconnectV6Verdict.none => InterconnectCheckTone.error,
  };

  InterconnectCheckTone get v4Tone => switch (v4Verdict) {
    InterconnectPublicV4Verdict.onDevice ||
    InterconnectPublicV4Verdict.routerPublic => InterconnectCheckTone.ok,
    InterconnectPublicV4Verdict.carrierNat ||
    InterconnectPublicV4Verdict.behindRouter ||
    InterconnectPublicV4Verdict.unknown => InterconnectCheckTone.neutral,
  };

  InterconnectCheckTone get p2pTone => p2p == InterconnectP2pState.available
      ? InterconnectCheckTone.ok
      : InterconnectCheckTone.error;

  InterconnectCheckTone get remoteTone => switch (remoteVerdict) {
    InterconnectRemoteVerdict.direct ||
    InterconnectRemoteVerdict.p2p => InterconnectCheckTone.ok,
    InterconnectRemoteVerdict.no => InterconnectCheckTone.error,
    InterconnectRemoteVerdict.unknown => InterconnectCheckTone.neutral,
  };

  /// 需要处理的项数（红 + 黄）。
  int get issueCount {
    int n = 0;
    void add(InterconnectCheckTone t) {
      if (t == InterconnectCheckTone.error || t == InterconnectCheckTone.warn) {
        n++;
      }
    }

    for (final InterconnectPeerCheck p in peers) {
      add(p.tone);
    }
    for (final InterconnectCheckTone t in <InterconnectCheckTone>[
      macTone,
      v6Tone,
      p2pTone,
      remoteTone,
    ]) {
      add(t);
    }
    return n;
  }

  /// 包含 [url] 的那台设备（error 处「检测网络」定位用）。
  InterconnectPeerCheck? peerOwning(String url) {
    final String persisted = interconnectPersistedUrl(url);
    for (final InterconnectPeerCheck p in peers) {
      if (p.owns(persisted)) return p;
    }
    return null;
  }
}

// ───────────────────────────── 控制器 ─────────────────────────────

/// 检测的全部外部依赖（测试注入假实现）。
@immutable
class InterconnectNetworkCheckDeps {
  const InterconnectNetworkCheckDeps({
    required this.readPeers,
    required this.isHosting,
    required this.readPort,
    this.readLocalNetwork = readInterconnectLocalNetwork,
    this.readMac = readInterconnectInterfaceMac,
    this.macReadable = _defaultMacReadable,
    this.probePublicIp = _defaultPublicIp,
    this.queryUpnp = _defaultUpnp,
    this.probeP2p = _defaultP2p,
    this.pinger = pingInterconnectAddress,
    this.lanLookup = _defaultLanLookup,
    this.now = DateTime.now,
  });

  /// 从仓库装配真实依赖。
  factory InterconnectNetworkCheckDeps.of(SyncRepository repo) =>
      InterconnectNetworkCheckDeps(
        readPeers: repo.getFushiClientUrls,
        isHosting: repo.isServerEnabled,
        readPort: repo.getServerPort,
      );

  final Future<List<FushiClientUrl>> Function() readPeers;
  final Future<bool> Function() isHosting;
  final Future<int> Function() readPort;
  final Future<InterconnectLocalNetwork> Function() readLocalNetwork;
  final Future<InterconnectMacInfo?> Function(String interfaceName) readMac;
  final bool Function() macReadable;
  final Future<InterconnectPublicIpResult> Function(InterconnectIpFamily)
  probePublicIp;
  final Future<String?> Function() queryUpnp;
  final Future<InterconnectP2pState> Function() probeP2p;
  final InterconnectAddressPinger pinger;
  final InterconnectLanDeviceLookup lanLookup;
  final DateTime Function() now;

  static bool _defaultMacReadable() => interconnectMacReadable;

  static Future<InterconnectPublicIpResult> _defaultPublicIp(
    InterconnectIpFamily f,
  ) => probeInterconnectPublicIp(f);

  static Future<String?> _defaultUpnp() => queryUpnpExternalIpv4();

  static Future<InterconnectP2pState> _defaultP2p() => probeInterconnectP2p();

  static Future<List<FushiDevice>> _defaultLanLookup(String hostId) async {
    final InterconnectLanRelocator? relocator = appInterconnectLanRelocator;
    if (relocator == null) return const <FushiDevice>[];
    return relocator.devicesFor(hostId);
  }
}

/// 检测一台设备（逐地址并发 ping + 必要时找新地址）。
Future<InterconnectPeerCheck> checkInterconnectPeer(
  HostIdentityBook<FushiClientUrl> book,
  List<FushiClientUrl> group, {
  required List<FushiClientUrl> all,
  required InterconnectAddressPinger pinger,
  required InterconnectLanDeviceLookup lanLookup,
}) async {
  final String? hostId = _groupHostId(group);
  final List<FushiClientUrl> enabled = interconnectUrlsToTest(group);
  final List<InterconnectAddressCheck> checks = await Future.wait(
    <Future<InterconnectAddressCheck>>[
      for (final FushiClientUrl row in enabled) pinger(row, hostId),
    ],
  );
  final InterconnectRelocationSuggestion? suggestion =
      await findInterconnectRelocation(
        group: group,
        checks: checks,
        all: all,
        lookup: lanLookup,
        pinger: pinger,
      );
  final String name =
      interconnectPeerRowName(book, group.first) ??
      Uri.tryParse(group.first.url)?.host ??
      group.first.url;
  return InterconnectPeerCheck(
    name: name,
    rows: group,
    addresses: checks,
    suggestion: suggestion,
  );
}

/// 只检测 [url] 所属的那一台设备（连不上的报错处用；不碰网卡 / 公网探测）。
/// [url] 不在配对列表 → null。
Future<InterconnectPeerCheck?> checkInterconnectPeerOwning(
  InterconnectNetworkCheckDeps deps,
  String url,
) async {
  final List<FushiClientUrl> all = await deps.readPeers();
  final HostIdentityBook<FushiClientUrl> book =
      HostIdentityBook<FushiClientUrl>(all);
  final List<FushiClientUrl> group = interconnectPeerAddressesOf(
    book,
    interconnectPersistedUrl(url),
  );
  if (group.isEmpty) return null;
  return checkInterconnectPeer(
    book,
    group,
    all: all,
    pinger: deps.pinger,
    lanLookup: deps.lanLookup,
  );
}

/// 跑一次完整检测（各项并发）。
Future<InterconnectNetworkReport> runInterconnectNetworkCheck(
  InterconnectNetworkCheckDeps deps,
) async {
  final DateTime started = deps.now();
  final Stopwatch watch = Stopwatch()..start();
  final List<FushiClientUrl> all = await deps.readPeers();
  final HostIdentityBook<FushiClientUrl> book =
      HostIdentityBook<FushiClientUrl>(all);
  final Future<List<InterconnectPeerCheck>> peers =
      Future.wait(<Future<InterconnectPeerCheck>>[
        for (final List<FushiClientUrl> g in interconnectHostGroups(book))
          checkInterconnectPeer(
            book,
            g,
            all: all,
            pinger: deps.pinger,
            lanLookup: deps.lanLookup,
          ),
      ]);
  final Future<InterconnectPublicIpResult> v4 = deps.probePublicIp(
    InterconnectIpFamily.v4,
  );
  final Future<InterconnectPublicIpResult> v6 = deps.probePublicIp(
    InterconnectIpFamily.v6,
  );
  final Future<String?> upnp = deps.queryUpnp();
  final Future<InterconnectP2pState> p2p = deps.probeP2p();
  final InterconnectLocalNetwork local = await deps.readLocalNetwork();
  final bool macReadable = deps.macReadable();
  final InterconnectLocalAddress? lan = local.lanV4.isEmpty
      ? null
      : local.lanV4.first;
  final InterconnectMacInfo? mac = macReadable && lan != null
      ? await deps.readMac(lan.interfaceName)
      : null;
  final bool hosting = await deps.isHosting();
  final int port = await deps.readPort();
  final List<InterconnectPeerCheck> peerResults = await peers;
  final InterconnectPublicIpResult v4Result = await v4;
  final InterconnectPublicIpResult v6Result = await v6;
  final String? upnpResult = await upnp;
  final InterconnectP2pState p2pResult = await p2p;
  watch.stop();
  return InterconnectNetworkReport(
    checkedAt: started,
    elapsed: watch.elapsed,
    peers: peerResults,
    local: local,
    mac: mac,
    macReadable: macReadable,
    publicV4: v4Result,
    publicV6: v6Result,
    upnpExternalV4: upnpResult,
    p2p: p2pResult,
    hosting: hosting,
    port: port,
  );
}

/// 检测页的状态：最近一次报告 + 是否在跑。并发的重测合进同一轮。
class InterconnectNetworkCheckController extends ChangeNotifier {
  InterconnectNetworkCheckController(this.deps);

  final InterconnectNetworkCheckDeps deps;

  InterconnectNetworkReport? _report;
  Future<void>? _running;
  bool _disposed = false;

  InterconnectNetworkReport? get report => _report;
  bool get running => _running != null;

  /// 跑一轮（已在跑 → 等那一轮）。
  Future<void> run() => _running ??= _run().whenComplete(() {
    _running = null;
    if (!_disposed) notifyListeners();
  });

  Future<void> _run() async {
    notifyListeners();
    final InterconnectNetworkReport report = await runInterconnectNetworkCheck(
      deps,
    );
    if (_disposed) return;
    _report = report;
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
