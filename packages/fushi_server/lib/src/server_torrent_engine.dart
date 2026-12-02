/// 服务端 torrent 后端的解析：`torrent.engine` 三态 → 实际后端。
///
/// 下载宿主（[ServerDownloadHost] 起后端）与宿主步骤 `d2/layout_server`（判断下载落盘根是不是
/// 由外接 qBittorrent 管着）共用这一份，两边对「这台服务端用的是哪个后端」不会各说各的。
library;

import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/native_libs.dart';

/// 内置引擎库：配置显式路径 > bundle/lib 随包 > 系统搜索路径（null = 裸名）。
String? serverTorrentLibraryPath(ServerConfig config) {
  final String? configured = config.torrentLibraryPath;
  if (configured != null && configured.trim().isNotEmpty) {
    return configured.trim();
  }
  return locateBundledLibrary(torrentLibraryName());
}

/// 配了外接 qBittorrent（`qbittorrent.url` 非空）。
bool serverQbittorrentConfigured(ServerConfig config) =>
    (config.qbittorrentUrl ?? '').trim().isNotEmpty;

/// `torrent.engine` 三态 → 实际后端（[ServerConfig.torrentEngineEmbedded] /
/// [ServerConfig.torrentEngineQbittorrent]；null = 都不可用）。
///
/// [embeddedAvailable] 是内置引擎可用性探测（只加载库、不建 session）；缺省按
/// [serverTorrentLibraryPath] 加载原生库判断。
String? resolveServerTorrentEngine(
  ServerConfig config, {
  bool Function()? embeddedAvailable,
}) {
  final bool qbConfigured = serverQbittorrentConfigured(config);
  final bool embeddedOk =
      embeddedAvailable?.call() ??
      EmbeddedTorrentHost.probeAvailable(
        libraryPath: serverTorrentLibraryPath(config),
      );
  switch (config.torrentEngine) {
    case ServerConfig.torrentEngineEmbedded:
      return embeddedOk ? ServerConfig.torrentEngineEmbedded : null;
    case ServerConfig.torrentEngineQbittorrent:
      return qbConfigured ? ServerConfig.torrentEngineQbittorrent : null;
    default:
      if (embeddedOk) return ServerConfig.torrentEngineEmbedded;
      return qbConfigured ? ServerConfig.torrentEngineQbittorrent : null;
  }
}
