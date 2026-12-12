import 'dart:async';

import 'package:fushi/src/sync/interconnect_role.dart'
    show loadInterconnectRoles;
import 'package:fushi/src/sync/interconnect_peer_addresses.dart'
    show interconnectPeerRepresentatives;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/video_remote_client.dart';
import 'package:fushi_engine/sync/host_identity.dart';

/// 一台可以从本机操作的互联主机（不限是电脑还是手机 / 平板）：已配对、此刻可达、
/// `/api/capabilities` 声明了所要的能力（视频遥控 `videoRemoteControlV1`、远程复习库
/// `srsRemoteStoreV1`）。[peer] 已补好凭据与证书指纹，可直接交给 [VideoRemoteClient] /
/// `SrsRemoteHostClient`。
class InterconnectHostTarget {
  const InterconnectHostTarget({
    required this.hostId,
    required this.displayName,
    required this.peer,
  });

  /// host 的稳定设备 id（[HostIdentity.of] 判出的 hostId：同一台主机的多条地址、被
  /// 认领到它的老地址共用）。记住上次选择用它。
  final String hostId;

  /// 给用户看的名字：配对时记下的设备名，没有就用地址的主机部分。
  final String displayName;

  /// 遥控固定的对端（凭据按 BUG-1550 规则取、指纹按同 host 配对指纹补齐）。
  final FushiClientUrl peer;
}

/// 视频遥控的目标电脑。
typedef VideoRemoteTarget = InterconnectHostTarget;

/// 探一台对端是否声明某项能力。null = 没有应答（视为不可用）。
typedef InterconnectCapabilityProbe =
    Future<bool?> Function(
      SyncRepository repository,
      InterconnectHostTarget target,
    );

/// 视频遥控的能力探测。
typedef VideoRemoteCapabilityProbe = InterconnectCapabilityProbe;

/// 一次性 client，探完关掉它的连接。
Future<bool?> _defaultProbe(
  SyncRepository repository,
  InterconnectHostTarget target,
) async {
  final VideoRemoteClient client = VideoRemoteClient(
    repository: repository,
    peer: target.peer,
    hostKey: target.hostId,
  );
  try {
    return await client.supportsVideoRemote();
  } finally {
    client.cancelPending();
  }
}

/// 固定的对端：凭据按 BUG-1550 规则取；本行没有指纹（P2P 明文转发口等）且属于一台
/// 带 hostId 的 host（[HostIdentity.of]）时沿用那台 host 的配对指纹，客户端据此拒绝
/// 任何不符的证书。
FushiClientUrl interconnectHostPeerFor(
  HostIdentityBook<FushiClientUrl> book,
  FushiClientUrl u,
) {
  String? pin = u.fingerprintSha256;
  final HostIdentity? identity = book.identityOf(u);
  if ((pin == null || pin.isEmpty) && identity is HostIdIdentity) {
    for (final FushiClientUrl other in book.membersOf(identity)) {
      final String? fp = other.fingerprintSha256;
      if (fp != null && fp.isNotEmpty) {
        pin = fp;
        break;
      }
    }
  }
  return u.copyWith(token: book.credentialOf(u), fingerprintSha256: pin);
}

/// 列出此刻可以遥控的电脑（[probeInterconnectHostTargets] 按视频遥控能力探）。
Future<List<VideoRemoteTarget>> probeVideoRemoteTargets({
  required SyncRepository repository,
  VideoRemoteCapabilityProbe? probe,
  Duration timeout = const Duration(seconds: 6),
}) => probeInterconnectHostTargets(
  repository: repository,
  probe: probe ?? _defaultProbe,
  timeout: timeout,
);

/// 列出此刻声明了某项能力（[probe]）的互联主机（每台 host 只一条，顺序同配对清单）：
/// [configuredInterconnectHostTargets] 读本机配置，[filterInterconnectHostTargets] 逐台探能力。
Future<List<InterconnectHostTarget>> probeInterconnectHostTargets({
  required SyncRepository repository,
  required InterconnectCapabilityProbe probe,
  Duration timeout = const Duration(seconds: 6),
}) async => filterInterconnectHostTargets(
  repository: repository,
  candidates: await configuredInterconnectHostTargets(repository),
  probe: probe,
  timeout: timeout,
);

/// 本机互联配置此刻允许连的主机（纯本地读库，不走网络；每台 host 只一条，顺序同配对清单）。
///
/// 本机不是互联 client（互联未启用 / 没有已配对的 host，`interconnect_role.dart`）时返回
/// 空；本机同时当主机不影响它连出去（角色可并存）。只列启用的、有凭据、身份是 hostId 的主机（[HostIdentity.of]：
/// 被认领到某台 hostId 的老地址算那台）；认不出 hostId 的老条目（凭据作用域）不列——
/// 调用方按 hostId 记住所选主机。缓存了主机列表的调用方每次复用前都要用它重新对账：
/// 请求层只按 hostId + 凭据挑地址，不看总开关与服务端模式。
Future<List<InterconnectHostTarget>> configuredInterconnectHostTargets(
  SyncRepository repository,
) async {
  if (!(await loadInterconnectRoles(repository)).client) {
    return const <InterconnectHostTarget>[];
  }
  final HostIdentityBook<FushiClientUrl> book = await repository
      .getHostIdentityBook();
  return <InterconnectHostTarget>[
    for (final FushiClientUrl u in interconnectPeerRepresentatives(
      book,
      book.rows.where((FushiClientUrl u) => u.enabled),
    ))
      if (book.identityOf(u) case HostIdIdentity(
        :final String hostId,
      ) when book.credentialOf(u) != null)
        InterconnectHostTarget(
          hostId: hostId,
          displayName: _displayNameOf(u),
          peer: interconnectHostPeerFor(book, u),
        ),
  ];
}

/// [candidates] 里此刻声明了 [probe] 能力的那些（顺序不变）。各 host 并发探测，单台超过
/// [timeout] 或探测抛错都静默视为不可用——入口只在确认可用时出现，不报错。
Future<List<InterconnectHostTarget>> filterInterconnectHostTargets({
  required SyncRepository repository,
  required List<InterconnectHostTarget> candidates,
  required InterconnectCapabilityProbe probe,
  Duration timeout = const Duration(seconds: 6),
}) async {
  Future<bool> supported(InterconnectHostTarget target) async {
    try {
      return await probe(repository, target).timeout(timeout) == true;
    } catch (_) {
      return false;
    }
  }

  final List<bool> results = await Future.wait(candidates.map(supported));
  return <InterconnectHostTarget>[
    for (int i = 0; i < candidates.length; i++)
      if (results[i]) candidates[i],
  ];
}

String _displayNameOf(FushiClientUrl peer) {
  final String? name = peer.deviceName?.trim();
  if (name != null && name.isNotEmpty) return name;
  final String host = Uri.tryParse(peer.url)?.host ?? '';
  return host.isNotEmpty ? host : peer.url;
}
