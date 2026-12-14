/// app 给引擎后端工厂（`TorrentBackendFactory`）的两个来源端口：内置引擎（懒建的
/// 共享会话）与互联设备（借已配对 host 的 BT 引擎）。选择规则与构造都在引擎
/// `torrent_backend_selection.dart`，这里只回答「本机怎么拿到它」。
///
/// 与设计系统无关的装配层。
library;

import 'package:fushi/src/sync/interconnect_host_channel.dart'
    show InterconnectHostRef;
import 'package:fushi/src/sync/interconnect_torrent_engine_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host_client.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_backend_selection.dart';
import 'package:fushi_engine/media/torrent/tracker_subscription.dart';

/// app 的内置引擎来源：本平台支持、DLL 能力与懒建入口都由 AppModel 现取。
final class AppEmbeddedTorrentBackendSource
    implements EmbeddedTorrentBackendSource {
  AppEmbeddedTorrentBackendSource({
    required bool Function() supported,
    required EmbeddedTorrentHostCapabilities? Function() capabilities,
    required Future<EmbeddedTorrentHostClient?> Function() ensure,
    required bool Function() holdsTorrents,
  }) : _supported = supported,
       _capabilities = capabilities,
       _ensure = ensure,
       _holdsTorrents = holdsTorrents;

  final bool Function() _supported;
  final EmbeddedTorrentHostCapabilities? Function() _capabilities;
  final Future<EmbeddedTorrentHostClient?> Function() _ensure;
  final bool Function() _holdsTorrents;

  @override
  bool get supported => _supported();

  @override
  EmbeddedTorrentHostCapabilities? get capabilities => _capabilities();

  @override
  Future<EmbeddedTorrentHostClient?> ensure() => _ensure();

  @override
  bool get holdsTorrents => _holdsTorrents();
}

/// app 的互联设备来源：按配置里选定的那台 host 建 [RemoteFushiTorrentBackend]。
final class AppRemoteTorrentBackendSource
    implements RemoteTorrentBackendSource {
  AppRemoteTorrentBackendSource(this._repository);

  /// 配对记录所在的库（现取：换库后用新一代的连接）。
  final SyncRepository Function() _repository;

  @override
  TorrentBackend open(
    QbConnectionConfig config,
    TrackerSubscriptionService trackers,
  ) => RemoteFushiTorrentBackend(
    repo: _repository(),
    host: InterconnectHostRef.persisted(
      hostId: config.remoteHostId,
      anchorUrl: config.remoteHostUrl,
    ),
    trackerSubscriptionService: trackers,
    autoAddTrackerSubscription: config.autoAddTrackerSubscription,
    trackerSubscriptionUrl: config.trackerSubscriptionUrl,
  );
}
