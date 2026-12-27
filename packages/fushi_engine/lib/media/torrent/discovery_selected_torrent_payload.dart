import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/torrent/torrent_metainfo.dart';

/// 已在 add 之前解析、并且只允许下载其中一部分文件的 `.torrent` payload。
///
/// 普通 Nyaa 搜索仍用 [DiscoveryTorrentPayload]；CoreAudio 的 TMW 合集必须用
/// 本类型，避免一个“卷”点击退化成整颗合集下载。选择意图与 metainfo 一起交给
/// durable 下载管线，重启后仍能重新应用文件优先级。
final class DiscoverySelectedTorrentPayload extends DiscoveryBackendPayload {
  DiscoverySelectedTorrentPayload({
    required this.metainfo,
    required Iterable<int> selectedFileIndexes,
    required this.resourceTitle,
    this.importAfterDownload = true,
  }) : selectedFileIndexes = Set<int>.unmodifiable(selectedFileIndexes);

  final InspectedTorrentMetainfo metainfo;
  final Set<int> selectedFileIndexes;

  /// 合集自身的展示名（例如 `TMW Part 7`），与条目的目标卷标题分开。
  final String resourceTitle;

  /// false = 文件完成后只结束下载任务、保留在下载目录，不冒充已自动入书架。
  final bool importAfterDownload;
}
