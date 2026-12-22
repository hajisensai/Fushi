/// 互联服务器只按**接口**认识的那几个 host 功能（代下载、订阅、出借 BT 引擎）：实现各在自己的目录，
/// 由装配方把模块对象交进来，服务器不 import 它们。没装配时由 [AbsentInterconnectModule] 占住路径。
library;

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:shelf/shelf.dart' as shelf;

/// `/api/capabilities` 里本能力的键。
const String kTorrentEngineCapability = 'torrentEngine';

/// 路由前缀。
const String kTorrentEngineRoutePrefix = '/api/torrent-engine';

/// 此刻全部已配对设备的「凭据指纹 → peerId」：v1 租约文件换算 owner 用
/// （`PeerTorrentLeaseStore.resolveLegacyOwners`）。
typedef PairedPeerIdsByCredentialFingerprint =
    Future<Map<String, String>> Function();

/// 出借 BT 引擎的模块要服务器的配对表才能建，所以装配方给的是工厂。
typedef PeerTorrentEngineModuleFactory =
    InterconnectHostModule Function(
      PairedPeerIdsByCredentialFingerprint pairedPeerIds,
    );

/// 没装配的功能：不宣告能力位，路径照样占住、回 404（不会落进 WebDAV 文件树）。
final class AbsentInterconnectModule extends InterconnectHostModule {
  AbsentInterconnectModule(this.name, this._route);

  AbsentInterconnectModule.downloads()
    : this('downloads', _absent('downloads', DownloadOps.interconnectRoot));

  AbsentInterconnectModule.subscriptions()
    : this(
        'subscriptions',
        _absent('subscriptions', SubscriptionOps.interconnectRoot),
      );

  /// 与装配了时同一种门：只认已配对设备自己的凭据。
  AbsentInterconnectModule.torrentEngine()
    : this(
        kTorrentEngineCapability,
        InterconnectRoute.on<InterconnectPairedCaller, Object>(
          const InterconnectPath.subtree(kTorrentEngineRoutePrefix),
          feature: InterconnectFeature<Object>(
            kTorrentEngineCapability,
            () => null,
          ),
          gate: InterconnectGate.pairedPeer(),
          handler: _unreachable,
        ),
      );

  static InterconnectRoute<Object?> _absent(String name, String root) =>
      InterconnectRoute.on<InterconnectCaller, Object>(
        InterconnectPath.subtree(root),
        feature: InterconnectFeature<Object>(name, () => null),
        gate: InterconnectGate.credential(),
        handler: _unreachable,
      );

  /// 功能对象恒为 null，由端点表按 [InterconnectFeature] 回 404；走到这里是表坏了。
  static Future<shelf.Response> _unreachable(
    InterconnectRequest request,
    InterconnectCaller caller,
    Object host,
  ) => throw StateError(
    'absent interconnect module must be answered by the table',
  );

  @override
  final String name;

  final InterconnectRoute<Object?> _route;

  @override
  List<InterconnectRoute<Object?>> get routes => <InterconnectRoute<Object?>>[
    _route,
  ];
}
