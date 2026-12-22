/// 「整理文件名」的下载引擎侧实现（[VideoFilenameTorrentPort]）。
library;

import 'package:fushi_engine/media/torrent/routed_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/video/library/video_download_path_mapping.dart';
import 'package:fushi_engine/media/video/organize/video_filename_organize_service.dart';
import 'package:fushi_engine/media/video/video_path_migration.dart';
import 'package:path/path.dart' as p;

/// 核对问的是 [RoutedTorrentBackend]：全部持有者的种子合并核对，每台按它自己配置档的路径映射换
/// 坐标，改名分派到种子所在的那台。
class RoutedVideoFilenameTorrentPort implements VideoFilenameTorrentPort {
  RoutedVideoFilenameTorrentPort(
    this._backend, {
    Future<List<VideoDownloadPathMapping>> Function(String backend)?
    pathMappings,
  }) : _pathMappings = pathMappings;

  final RoutedTorrentBackend _backend;

  /// 某台后端（具体后端名）配置档的显式下载路径映射；种子的坐标只能用它所在那台的。
  final Future<List<VideoDownloadPathMapping>> Function(String backend)?
  _pathMappings;

  /// 向配置容得下的全部持有者核对 [sources] 里哪些文件属于种子。
  @override
  Future<VideoFilenameTorrentScan> scan(List<String> sources) async {
    final Set<String> wanted = <String>{
      for (final String source in sources) platformPathKey(source),
    };
    final Map<String, VideoFilenameTorrentSeed> links =
        <String, VideoFilenameTorrentSeed>{};
    final List<String> unmapped = <String>[];
    final List<String> unreachable = <String>[];
    try {
      if (_backend.holders.isEmpty && _backend.unreachable.isEmpty) {
        return const VideoFilenameTorrentScan(
          VideoFilenameTorrentCheck.noBackend,
        );
      }
      if (sources.isEmpty) {
        return const VideoFilenameTorrentScan(
          VideoFilenameTorrentCheck.verified,
        );
      }
      unreachable.addAll(_backend.unreachable);
      final RoutedTorrentListing listing = await _backend
          .listTorrentsByBackend();
      // 连不上的那台不能替自己作证：它上面有没有做种的文件是未知的。
      for (final RoutedTorrentUnreachable miss in listing.unreachable) {
        unreachable.add('${miss.backend} (${miss.reason})');
      }
      final Map<String, List<VideoDownloadPathMapping>> configuredFor =
          <String, List<VideoDownloadPathMapping>>{};
      for (final RoutedTorrentSnapshot entry in listing.torrents) {
        final TorrentSnapshot torrent = entry.torrent;
        final String remote = torrent.savePath.trim();
        if (remote.isEmpty) continue;
        final List<VideoDownloadPathMapping> configured =
            configuredFor[entry.backend] ??=
                await _pathMappings?.call(entry.backend) ??
                const <VideoDownloadPathMapping>[];
        final String? local = videoDownloadRemoteToLocal(
          effectiveVideoDownloadPathMappings(
            configured,
            sameMachineAnchors: <String?>[remote],
          ),
          remote,
        );
        if (local == null) {
          unmapped.add(torrent.name.isEmpty ? torrent.hash : torrent.name);
          continue;
        }
        final String root = p.normalize(p.absolute(local));
        if (!sources.any((String s) => p.isWithin(root, s))) {
          continue;
        }
        for (final TorrentFileEntry file in await _backend.listFiles(
          torrent.hash,
        )) {
          final String relative = file.name.replaceAll(r'\', '/');
          final String key = platformPathKey(
            p.joinAll(<String>[root, ...p.posix.split(relative)]),
          );
          if (wanted.contains(key)) {
            links[key] = VideoFilenameTorrentSeed(
              torrent.hash,
              file.index,
              relative,
              root,
            );
          }
        }
      }
    } catch (e) {
      return VideoFilenameTorrentScan(
        VideoFilenameTorrentCheck.unverified,
        error: '$e',
        links: links,
      );
    }
    if (unreachable.isNotEmpty) {
      return VideoFilenameTorrentScan(
        VideoFilenameTorrentCheck.unverified,
        error: 'download backend unavailable: ${unreachable.join(', ')}',
        links: links,
      );
    }
    if (unmapped.isNotEmpty) {
      return VideoFilenameTorrentScan(
        VideoFilenameTorrentCheck.unverified,
        error: 'not reachable on this device: ${unmapped.join(', ')}',
        links: links,
      );
    }
    return VideoFilenameTorrentScan(
      VideoFilenameTorrentCheck.verified,
      links: links,
    );
  }

  @override
  Future<String?> renameFile(
    String infoHash,
    int fileIndex,
    String newRelativePath,
  ) async {
    final TorrentStorageResult result = await _backend.renameFile(
      infoHash,
      fileIndex,
      newRelativePath,
    );
    return result.ok ? null : (result.error ?? 'backend refused the rename');
  }

  @override
  void close() => _backend.close();
}
