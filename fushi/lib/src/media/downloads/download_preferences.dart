import 'dart:convert';

import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/foundation/installation_id.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/torznab_client.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/download/video_resource_prefs.dart';

/// [PreferencesRepository] 上只有下载中心用的配置（下载后端、Torznab 索引器、内置下载器身份）。
/// 下载中心是商店受限能力，这些模型与编码不进公共代码，所以不是仓库类自己的成员。
extension DownloadPreferences on PreferencesRepository {
  /// qBittorrent WebUI 连接配置（地址/账密/分类，JSON；见 [QbConnectionConfig]）。
  /// 番剧下载走外部 qb 实例，本配置为空视为功能未启用。
  QbConnectionConfig? get qbConnectionConfig =>
      decodeQbConnectionConfig(prefOf<String>(kQbConnectionConfigPrefKey, ''));

  Future<void> setQbConnectionConfig(QbConnectionConfig? config) async {
    await setPref(
      kQbConnectionConfigPrefKey,
      config == null ? '' : encodeQbConnectionConfig(config),
    );
    notifyPreferenceListeners();
  }

  /// 多个 Torznab indexer 的设备本地配置。API key 与 endpoint 分栏保存，读取旧
  /// Jackett/Prowlarr `?apikey=` URL 时由 codec 拆开，避免含密钥 URL 流出本机。
  List<TorznabIndexerConfig> get videoResourceTorznabConfigs =>
      readTorznabIndexerConfigs(
        this,
        onDecodeError: (Object error, StackTrace stack) =>
            ErrorLogService.instance.log(
              'PreferencesRepository.videoResourceTorznabConfigs.decode',
              error,
              stack,
            ),
      );

  Future<void> setVideoResourceTorznabConfigs(
    Iterable<TorznabIndexerConfig> configs,
  ) async {
    await setPref(
      kVideoResourceTorznabConfigPref,
      jsonEncode(encodeTorznabIndexerConfigs(configs)),
    );
    notifyPreferenceListeners();
  }

  /// 内置下载器的本机安装身份。第一次读取时生成并持久化，之后只读复用；旧任务据此
  /// 判断是否仍由同一个内置实例管理，不能被另一台机器的引擎隐式接管。
  Future<String> ensureVideoDownloadEmbeddedInstallationId() async {
    final String existing = prefOf<String>(
      kVideoDownloadEmbeddedInstallationIdPrefKey,
      '',
    );
    if (existing.trim().isNotEmpty) return existing.trim();
    final String created = generateInstallationUuid();
    await setPref(kVideoDownloadEmbeddedInstallationIdPrefKey, created);
    return created;
  }
}
