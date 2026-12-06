import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'package:fushi_core/fushi_core.dart' show ContractError;
import 'package:fushi_engine/media/torrent/anime_download_config.dart';

/// 一个下载后端**实例**的身份。
///
/// 只包含「这是哪一台下载器」——内置引擎的安装 id，或 qBittorrent 的
/// 地址+账号。**分类不在其中，也永远不要加回来**：分类是「种子往哪个篮子
/// 放」的投放偏好，用户随时可以改，改了并不意味着换了一台下载器。
///
/// 曾经 `category` 是本类的字段并参与流水线的后端一致性守卫，导致用户在设置
/// 里改一次分类（或升级后默认分类漂移）就把全部在途任务判成「后端换了」并
/// 卡死在 needsAttention，重试还会再撞同一道门（BUG-1879）。任务自己的
/// 投放分类记录在 `VideoDownloadJobs.category` 一列里，由任务自己带着走。
class VideoDownloadBackendIdentity {
  const VideoDownloadBackendIdentity({
    required this.kind,
    required this.profileId,
    required this.fingerprint,
  });

  final String kind;
  final String profileId;
  final String fingerprint;

  /// 两个身份是否指向同一个后端实例。流水线守卫的唯一判据。
  bool matches(VideoDownloadBackendIdentity other) =>
      kind == other.kind &&
      profileId == other.profileId &&
      fingerprint == other.fingerprint;
}

/// 新任务/新订阅的落点：往**哪个后端实例**的**哪个分类**里投。
///
/// 只在创建任务时使用——创建那一刻的分类会被快照进任务行，之后任务始终用
/// 自己那一份，不再与当前设置比较。
class VideoDownloadBackendTarget {
  const VideoDownloadBackendTarget({
    required this.identity,
    required this.category,
  });

  final VideoDownloadBackendIdentity identity;

  /// 当前设置里的投放分类。
  final String category;

  String get kind => identity.kind;
  String get profileId => identity.profileId;
  String get fingerprint => identity.fingerprint;
}

class VideoDownloadBackendUnavailable implements Exception {
  const VideoDownloadBackendUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 平台中性：Android / macOS / Linux 也走这条（BUG-3284 的 Android 用户看到的是
/// 「恢复 Windows 运行库」，完全无从下手）。
const String videoDownloadEmbeddedBackendUnavailableMessage =
    'The built-in download engine runtime could not be loaded. Reinstall the '
    'complete package, or switch to external qBittorrent in download settings.';

/// 当前配置对应的后端**实例身份**（不含分类）。[resolvedBackend] 是已经按落点规则定下的
/// 具体后端（内置引擎此刻可不可用由调用方的 `TorrentBackendFactory.placement` 判过；没有
/// 落点时用 [throwNoVideoDownloadPlacement] 报原因）。
VideoDownloadBackendIdentity buildVideoDownloadBackendIdentity({
  required QbConnectionConfig config,
  required String resolvedBackend,
  required String embeddedInstallationId,
}) {
  if (resolvedBackend == QbConnectionConfig.backendEmbedded) {
    final String installationId = embeddedInstallationId.trim();
    if (installationId.isEmpty) {
      throw ContractError('embedded installation id must not be empty');
    }
    return VideoDownloadBackendIdentity(
      kind: QbConnectionConfig.backendEmbedded,
      profileId: 'embedded',
      fingerprint: _sha256('embedded|$installationId'),
    );
  }
  if (resolvedBackend == QbConnectionConfig.backendFushiHost) {
    // 身份 = 那台 host（hostId 优先：同一台 host 换地址不是换了下载器）。
    final String hostKey = config.remoteHostId.trim().isNotEmpty
        ? 'id:${config.remoteHostId.trim()}'
        : 'url:${config.remoteHostUrl.trim()}';
    if (config.remoteHostUrl.trim().isEmpty &&
        config.remoteHostId.trim().isEmpty) {
      // 设置里还没选下载设备：用户配置的运行期状态，不是调用方违约。
      throw const VideoDownloadBackendUnavailable(
        'download device must be chosen',
      );
    }
    final String identity = _sha256('fushi_host|$hostKey');
    return VideoDownloadBackendIdentity(
      kind: QbConnectionConfig.backendFushiHost,
      profileId: identity,
      fingerprint: identity,
    );
  }
  final String address = normalizeQbBackendAddress(config.baseUrl);
  if (address.isEmpty) {
    // 设置里还没填 qBittorrent 地址：用户配置的运行期状态，不是调用方违约。
    throw const VideoDownloadBackendUnavailable(
      'Set the qBittorrent address in download settings.',
    );
  }
  final String identity = _sha256(
    'qbittorrent|$address|${config.username.trim()}',
  );
  return VideoDownloadBackendIdentity(
    kind: QbConnectionConfig.backendQbittorrent,
    profileId: identity,
    fingerprint: identity,
  );
}

/// 本机没有落点后端（`TorrentBackendFactory.placement` 为 null）时如实抛出原因：配置
/// 解析到内置引擎 → [VideoDownloadBackendUnavailable]（运行库缺失 / 下载服务还没备好
/// 路径，`auto` 也没有配好的 qB 可退）；解析到互联设备 → 没选定设备；解析到 qB → 地址
/// 不合法。调用方据此区分「需要用户处理的不可用」与「没配置」。
Never throwNoVideoDownloadPlacement(
  QbConnectionConfig config, {
  required bool embeddedSupported,
}) {
  switch (config.resolveBackend(embeddedSupported: embeddedSupported)) {
    case QbConnectionConfig.backendEmbedded:
      throw const VideoDownloadBackendUnavailable(
        videoDownloadEmbeddedBackendUnavailableMessage,
      );
    // 没选下载设备 / qB 地址不合法：用户配置的运行期状态（与 [buildVideoDownloadBackendIdentity]
    // 同一口径），不是调用方违约。
    case QbConnectionConfig.backendFushiHost:
      throw const VideoDownloadBackendUnavailable(
        'download device must be chosen',
      );
    default:
      throw const VideoDownloadBackendUnavailable(
        'Set the qBittorrent address in download settings.',
      );
  }
}

/// 当前配置对应的新任务落点（实例身份 + 当前投放分类）。
VideoDownloadBackendTarget buildVideoDownloadBackendTarget({
  required QbConnectionConfig config,
  required String resolvedBackend,
  required String embeddedInstallationId,
}) => VideoDownloadBackendTarget(
  identity: buildVideoDownloadBackendIdentity(
    config: config,
    resolvedBackend: resolvedBackend,
    embeddedInstallationId: embeddedInstallationId,
  ),
  category: config.category,
);

String normalizeQbBackendAddress(String raw) {
  final Uri? parsed = Uri.tryParse(raw.trim());
  if (parsed == null ||
      (parsed.scheme != 'http' && parsed.scheme != 'https') ||
      parsed.host.isEmpty) {
    return '';
  }
  final String scheme = parsed.scheme.toLowerCase();
  final int defaultPort = scheme == 'https' ? 443 : 80;
  final String host = parsed.host.toLowerCase();
  final String authority = parsed.hasPort && parsed.port != defaultPort
      ? '$host:${parsed.port}'
      : host;
  String path = parsed.path.replaceFirst(RegExp(r'/+$'), '');
  if (path == '/') path = '';
  return '$scheme://$authority$path';
}

/// 内置下载器本机安装身份的偏好键（[generateVideoDownloadInstallationId] 生成的值；
/// 第一次需要时生成并持久化，之后只读复用）。键名冻结。
const String kVideoDownloadEmbeddedInstallationIdPrefKey =
    'video_download_embedded_installation_id';

String generateVideoDownloadInstallationId({Random? random}) {
  final Random source = random ?? Random.secure();
  final List<int> bytes = List<int>.generate(16, (_) => source.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final String hex = bytes
      .map((int value) => value.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
      '${hex.substring(20)}';
}

String _sha256(String value) => sha256.convert(utf8.encode(value)).toString();
