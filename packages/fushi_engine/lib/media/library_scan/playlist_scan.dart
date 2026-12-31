import 'package:fushi_engine/media/media_extensions.dart'
    show isAudioOnlyMediaPath;
import 'package:fushi_engine/media/video/intake/video_storage_presence.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart' show PlaylistEntry;
import 'package:fushi_engine/media/video/strm_file.dart'
    show isNetworkStreamUrl, isSourceLibrarySftpVideoPath;
import 'package:path/path.dart' as p;

/// 自动扫描只新增能确认的本地文件和网络流。盘离线时，清单中仍列着的老成员
/// 留在合集里，但不能仅凭旧盘符就新增一集。手动导入仍按用户明确选择的清单处理。
typedef ScannedPlaylist = ({
  List<PlaylistEntry> entries,
  Set<String> offlinePaths,
  bool audioOnly,
});

Future<ScannedPlaylist> scanPlaylistEntries(
  List<PlaylistEntry> parsed, {
  required bool local,
  Future<VideoRowFilePresence> Function(String) presence = videoRowFilePresence,
}) async {
  final List<PlaylistEntry> entries = <PlaylistEntry>[];
  final Set<String> offlinePaths = <String>{};
  bool audioOnly = parsed.isNotEmpty;
  for (final PlaylistEntry entry in parsed) {
    final String path = entry.path;
    // 只解析 URL。直播地址也可能在音频扩展名后面带查询串。
    final bool url = path.contains('://');
    final Uri? uri = url ? Uri.tryParse(path) : null;
    if (isAudioOnlyMediaPath(uri?.path ?? path)) continue;
    audioOnly = false;
    if (url && uri == null) continue;
    if (uri != null && !uri.isScheme('file')) {
      // 本地清单也能列出直播地址，不逐集连网，远端清单不探测本机文件。
      if (isNetworkStreamUrl(path) ||
          (isSourceLibrarySftpVideoPath(path) && uri.host.isNotEmpty)) {
        entries.add(entry);
      }
      continue;
    }
    if (!local) continue;
    final String? file = uri == null ? path : _localFile(uri);
    if (file == null) continue;
    switch (await presence(file)) {
      case VideoRowFilePresence.present:
        entries.add(entry);
      case VideoRowFilePresence.storageOffline:
        offlinePaths.add(path);
      case VideoRowFilePresence.missing:
        break;
    }
  }
  return (entries: entries, offlinePaths: offlinePaths, audioOnly: audioOnly);
}

// file URI 只在查文件时解码，保留清单原路径供旧成员对账。
String? _localFile(Uri uri) {
  try {
    final String file = uri.toFilePath();
    return p.isAbsolute(file) ? file : null;
  } on UnsupportedError {
    return null;
  } on FormatException {
    return null;
  }
}
