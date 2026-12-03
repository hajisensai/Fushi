/// 服务端 torrent 后端的解析：`torrent.engine` 三态 → 实际后端。
///
/// 运行期「这台服务端此刻用哪个后端」的唯一判据（[ServerDownloadHost] 起后端、远程引擎能力位
/// 都按它）。v183 宿主步骤 `d2/layout_server` 判旧下载落盘根里的种子归谁**不用**它：那要看
/// v182 当时实际用的后端（下载任务行与远程租约的记录，见 `server_layout_step.dart`）。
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
