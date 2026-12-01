/// 下载后端的**选择规则**与**构造工厂**：app 与 fushi_server 共用这一处。
///
/// 以前「该用哪个后端」在 app 写了四份（`_torrentBackendFor` 静默退到 qB、
/// `_createExactTorrentBackend` 返回 null、就绪判据 `readyVideoDownloadBackend`、
/// 可借出判据），服务端又写一份（`_resolveEngine`），构造 qB 客户端时服务端还漏挂
/// tracker 订阅。现在规则只有下面三个纯函数，构造只有 [TorrentBackendFactory]：
///
/// - [resolveTorrentBackendForEnqueue]：投递新任务 / 打开任务面板时用哪个后端。
///   选中内置引擎而它此刻不可用（DLL 缺失、下载服务还没备好路径）→ 外接 qB；
///   选中互联设备却没选定设备 → 外接 qB（qB 的探测会如实报「没配置」）。
/// - [readyTorrentBackend]：上面那个后端是否**真的配好了**（qB 要有合法地址、互联
///   设备要已选定）；没配好 → null。就绪判据、能力位、服务端启动都看它。
/// - [resolveTorrentBackendExact]：认领**已有**任务（旧任务迁移、借给已配对设备）
///   时只认配置解析出的那个后端，不回退——回退会把任务认领到另一台后端上。
///
/// 与设计系统无关的纯 Dart 层（引擎包，不依赖 Flutter）。
library;

import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host_client.dart';
import 'package:fushi_engine/media/torrent/qb_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/qbittorrent_client.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/tracker_subscription.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart'
    show normalizeQbBackendAddress;

/// 选择后端时的本机能力快照。
final class TorrentBackendAvailability {
  const TorrentBackendAvailability({
    required this.embeddedSupported,
    required this.embeddedReady,
  });

  /// 本平台具备内置引擎（桌面 + Android + 服务端；iOS 没有）。
  final bool embeddedSupported;

  /// 内置引擎此刻能接任务（运行库可加载、落盘路径已备好，或会话已经开着）。
  final bool embeddedReady;
}

/// 投递新任务用哪个后端（`embedded` / `qbittorrent` / `fushi_host`），见库注释。
String resolveTorrentBackendForEnqueue(
  QbConnectionConfig config,
  TorrentBackendAvailability availability,
) {
  final String kind = config.resolveBackend(
    embeddedSupported: availability.embeddedSupported,
  );
  if (kind == QbConnectionConfig.backendEmbedded &&
      !availability.embeddedReady) {
    return QbConnectionConfig.backendQbittorrent;
  }
  if (kind == QbConnectionConfig.backendFushiHost && !config.isConfigured) {
    return QbConnectionConfig.backendQbittorrent;
  }
  return kind;
}

/// [kind] 在 [config] 下是否配好了：内置引擎恒为真（可用性由
/// [TorrentBackendAvailability] 管），互联设备要已选定，qB 要有合法地址
/// （[normalizeQbBackendAddress]：要求 http/https scheme + 非空 host，与后端身份
/// 解析同一判据——两套一松一严时会放行一个随后解析身份就抛错的配置）。
bool torrentBackendConfigured(String kind, QbConnectionConfig config) =>
    switch (kind) {
      QbConnectionConfig.backendEmbedded => true,
      QbConnectionConfig.backendFushiHost => config.isConfigured,
      _ => normalizeQbBackendAddress(config.baseUrl).isNotEmpty,
    };

/// 就绪的后端名；null = 本机没配好任何能接任务的后端。
///
/// 选了互联设备就只认它：没选定设备 = 没配好，不悄悄退回本机后端（构造时的
/// [resolveTorrentBackendForEnqueue] 会退到 qB，那只是为了让面板有个如实报
/// 「没配置」的后端可问）。
String? readyTorrentBackend(
  QbConnectionConfig config,
  TorrentBackendAvailability availability,
) {
  if (config.backend == QbConnectionConfig.backendFushiHost) {
    return config.isConfigured ? QbConnectionConfig.backendFushiHost : null;
  }
  final String kind = resolveTorrentBackendForEnqueue(config, availability);
  return torrentBackendConfigured(kind, config) ? kind : null;
}

/// 认领已有任务用的后端：配置解析出的那一个，没配好 / 内置引擎不可用 → null，
/// 不回退。
String? resolveTorrentBackendExact(
  QbConnectionConfig config,
  TorrentBackendAvailability availability,
) {
  final String kind = config.resolveBackend(
    embeddedSupported: availability.embeddedSupported,
  );
  if (kind == QbConnectionConfig.backendEmbedded &&
      !availability.embeddedReady) {
    return null;
  }
  return torrentBackendConfigured(kind, config) ? kind : null;
}

/// 宿主的内置引擎来源（app：懒建 + 数据根迁移门；服务端：按 `torrent.library`
/// 探测）。
abstract interface class EmbeddedTorrentBackendSource {
  /// 本平台具备内置引擎。
  bool get supported;

  /// 内置宿主此刻**能**建出来时同步给出 DLL 能力（不建 session、不起 isolate）；
  /// 建不出来 → null。
  EmbeddedTorrentHostCapabilities? get capabilities;

  /// 要真会话时才建（幂等、并发去重）；建不出来 → null。
  Future<EmbeddedTorrentHostClient?> ensure();
}

/// 宿主借已配对设备 BT 引擎（`fushi_host`）的来源。没有这种能力的宿主（无头服务端
/// 不借别人的引擎）用 [UnsupportedRemoteTorrentBackendSource]。
abstract interface class RemoteTorrentBackendSource {
  /// 按已选定设备的 [config] 建后端；[trackers] 由工厂统一传入。
  TorrentBackend open(
    QbConnectionConfig config,
    TrackerSubscriptionService trackers,
  );
}

/// 不借远程引擎的宿主：配置里也不可能选到 `fushi_host`，被问到就是装配错误。
final class UnsupportedRemoteTorrentBackendSource
    implements RemoteTorrentBackendSource {
  const UnsupportedRemoteTorrentBackendSource();

  @override
  TorrentBackend open(
    QbConnectionConfig config,
    TrackerSubscriptionService trackers,
  ) =>
      throw UnsupportedError('this host cannot borrow a remote torrent engine');
}

/// 唯一的后端构造工厂：三种后端都挂同一份 tracker 订阅。
final class TorrentBackendFactory {
  TorrentBackendFactory({
    required this.embedded,
    required this.remote,
    required this.trackers,
  });

  final EmbeddedTorrentBackendSource embedded;
  final RemoteTorrentBackendSource remote;
  final TrackerSubscriptionService trackers;

  /// 此刻的本机能力快照（内置引擎能力只读一次，选择与构造用同一份）。
  TorrentBackendAvailability get availability =>
      _availability(embedded.supported ? embedded.capabilities : null);

  TorrentBackendAvailability _availability(
    EmbeddedTorrentHostCapabilities? capabilities,
  ) => TorrentBackendAvailability(
    embeddedSupported: embedded.supported,
    embeddedReady: capabilities != null,
  );

  /// 投递新任务 / 任务面板 / 改名移动用的后端（[resolveTorrentBackendForEnqueue]）。
  /// 恒有返回：没配好的 qB 也照建，它的探测与操作会如实报「没配置」。调用方用完
  /// `close()`（内置引擎的视图 close 不连累常驻会话）。
  TorrentBackend forEnqueue(QbConnectionConfig config) {
    final EmbeddedTorrentHostCapabilities? capabilities = embedded.supported
        ? embedded.capabilities
        : null;
    final String kind = resolveTorrentBackendForEnqueue(
      config,
      _availability(capabilities),
    );
    return _build(kind, config, capabilities);
  }

  /// 认领已有任务用的后端（[resolveTorrentBackendExact]）；没有 → null。
  TorrentBackend? exact(QbConnectionConfig config) {
    final EmbeddedTorrentHostCapabilities? capabilities = embedded.supported
        ? embedded.capabilities
        : null;
    final String? kind = resolveTorrentBackendExact(
      config,
      _availability(capabilities),
    );
    return kind == null ? null : _build(kind, config, capabilities);
  }

  TorrentBackend _build(
    String kind,
    QbConnectionConfig config,
    EmbeddedTorrentHostCapabilities? capabilities,
  ) {
    switch (kind) {
      case QbConnectionConfig.backendEmbedded:
        // 选择时已确认 capabilities 非空（embeddedReady）。
        return EmbeddedTorrentBackendProxy(
          host: embedded.ensure(),
          capabilities: capabilities!,
          trackerSubscriptionService: trackers,
          autoAddTrackerSubscription: config.autoAddTrackerSubscription,
          trackerSubscriptionUrl: config.trackerSubscriptionUrl,
        );
      case QbConnectionConfig.backendFushiHost:
        return remote.open(config, trackers);
      default:
        return QbTorrentBackend(
          QBittorrentClient(
            baseUrl: config.baseUrl,
            username: config.username,
            password: config.password,
          ),
          trackerSubscriptionService: trackers,
          autoAddTrackerSubscription: config.autoAddTrackerSubscription,
          trackerSubscriptionUrl: config.trackerSubscriptionUrl,
        );
    }
  }
}
