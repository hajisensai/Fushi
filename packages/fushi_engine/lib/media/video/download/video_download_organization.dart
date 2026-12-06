/// 下载任务 / 订阅的内容形态：`organization_policy` 列的类型化视图。
///
/// 这一列决定一条任务下完之后走哪套处理：整理进受管视频来源（[LibraryVideoOrganization]）、
/// 旧 JSON 计划原地入库（[LegacyVideoOrganization]）、按域交给发现导入器
/// （[DiscoveryImportOrganization]，书 / 有声书 / 游戏 / 漫画）、或只下载不入库
/// （[DownloadOnlyOrganization]）。
///
/// 列里存的字符串是**冻结的持久格式**（`library` / `legacy` / `discovery-<kind>` /
/// `download-only-<kind>`），只在这里编解码一次；别处一律拿 [VideoDownloadOrganization]
/// 做穷尽 `switch` 或读它的能力位，不再比较字符串（守卫
/// `video_download_organization_guard_test.dart`）。下载管线按形态分派的处理器见
/// `VideoDownloadPipelineService` 的形态策略（`pipeline/*.part.dart`）。
library;

import 'package:fushi_core/fushi_core.dart'
    show VideoDownloadJobRow, VideoDownloadSubscriptionRow;

import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;

/// 一条下载任务（或订阅）的内容形态。
sealed class VideoDownloadOrganization {
  const VideoDownloadOrganization();

  /// 从持久值还原。认不出的值（不存在于任何版本的写入方）按受管视频处理——
  /// 与这一列的默认值（`library`）同口径。
  factory VideoDownloadOrganization.parse(String stored) {
    if (stored == LegacyVideoOrganization._stored) {
      return const LegacyVideoOrganization();
    }
    final DiscoveryMediaKind? discovery = _kindAfter(
      stored,
      DiscoveryImportOrganization._prefix,
    );
    if (discovery != null) return DiscoveryImportOrganization(discovery);
    final DiscoveryMediaKind? downloadOnly = _kindAfter(
      stored,
      DownloadOnlyOrganization._prefix,
    );
    if (downloadOnly != null) return DownloadOnlyOrganization(downloadOnly);
    return const LibraryVideoOrganization();
  }

  /// 落库的持久值（冻结格式）。
  String get stored;

  /// 整理进受管视频来源：下载落在来源的 incoming 目录、整理阶段改名搬进来源、
  /// 目标来源失效时可改绑、来源被删后种子算孤儿。只有 [LibraryVideoOrganization]。
  bool get usesManagedSource => switch (this) {
    LibraryVideoOrganization() => true,
    LegacyVideoOrganization() ||
    DiscoveryImportOrganization() ||
    DownloadOnlyOrganization() => false,
  };

  /// 下好的内容落进视频库（库侧路径迁移只认视频表的路径列）。按域入库 / 仅下载
  /// 的任务原地进各自的库表，搬了就断。
  bool get landsInVideoLibrary => switch (this) {
    LibraryVideoOrganization() || LegacyVideoOrganization() => true,
    DiscoveryImportOrganization() || DownloadOnlyOrganization() => false,
  };

  /// 完成时把种子从后端摘掉、让出同包的 torrent 槽位（只下载型手动任务）。
  bool get detachesTorrentOnCompletion => switch (this) {
    DownloadOnlyOrganization() => true,
    LibraryVideoOrganization() ||
    LegacyVideoOrganization() ||
    DiscoveryImportOrganization() => false,
  };

  /// 完成后种子仍归这条任务（续传 / 做种 / 指标跨重启延续）。旧 JSON 计划导入的
  /// 任务沿用历史契约：完成即不再续传。
  bool get keepsTorrentAfterCompletion => switch (this) {
    LegacyVideoOrganization() => false,
    LibraryVideoOrganization() ||
    DiscoveryImportOrganization() ||
    DownloadOnlyOrganization() => true,
  };

  static DiscoveryMediaKind? _kindAfter(String stored, String prefix) {
    if (!stored.startsWith(prefix)) return null;
    return DiscoveryMediaKind.values.asNameMap()[stored.substring(
      prefix.length,
    )];
  }
}

/// 整理进受管视频来源（v78 起新任务、新订阅的形态）。
final class LibraryVideoOrganization extends VideoDownloadOrganization {
  const LibraryVideoOrganization();

  static const String _stored = 'library';

  @override
  String get stored => _stored;

  @override
  bool operator ==(Object other) => other is LibraryVideoOrganization;

  @override
  int get hashCode => _stored.hashCode;
}

/// v78 之前的 JSON 计划导入的任务：原地入库，不改名、不搬存储。
final class LegacyVideoOrganization extends VideoDownloadOrganization {
  const LegacyVideoOrganization();

  static const String _stored = 'legacy';

  @override
  String get stored => _stored;

  @override
  bool operator ==(Object other) => other is LegacyVideoOrganization;

  @override
  int get hashCode => _stored.hashCode;
}

/// 手动「按域入库」：整包交给发现导入器（分类 → 需要时解压 → 各域导入原语）。
final class DiscoveryImportOrganization extends VideoDownloadOrganization {
  const DiscoveryImportOrganization(this.kind);

  static const String _prefix = 'discovery-';

  final DiscoveryMediaKind kind;

  @override
  String get stored => '$_prefix${kind.name}';

  @override
  bool operator ==(Object other) =>
      other is DiscoveryImportOrganization && other.kind == kind;

  @override
  int get hashCode => stored.hashCode;
}

/// 手动「只下载」：下完保留文件、正常结束任务，不进任何导入器。
final class DownloadOnlyOrganization extends VideoDownloadOrganization {
  const DownloadOnlyOrganization(this.kind);

  static const String _prefix = 'download-only-';

  final DiscoveryMediaKind kind;

  @override
  String get stored => '$_prefix${kind.name}';

  @override
  bool operator ==(Object other) =>
      other is DownloadOnlyOrganization && other.kind == kind;

  @override
  int get hashCode => stored.hashCode;
}

/// 任务行的内容形态。
extension VideoDownloadJobOrganization on VideoDownloadJobRow {
  VideoDownloadOrganization get organization =>
      VideoDownloadOrganization.parse(organizationPolicy);
}

/// 订阅行的内容形态（订阅只会是 [LibraryVideoOrganization] 或
/// [LegacyVideoOrganization]）。
extension VideoDownloadSubscriptionOrganization
    on VideoDownloadSubscriptionRow {
  VideoDownloadOrganization get organization =>
      VideoDownloadOrganization.parse(organizationPolicy);
}
