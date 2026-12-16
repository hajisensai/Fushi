import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 插件曲目播放路径的 scheme。
const String kMusicPluginScheme = 'fushi-music-plugin';

/// 插件曲目 → 播放路径。
String musicPluginTrackPath(String pluginId, String trackId) => Uri(
  scheme: kMusicPluginScheme,
  host: pluginId,
  pathSegments: <String>[trackId],
).toString();

/// 播放路径 → (插件 id, 曲目 id)；不是插件曲目返回 null。
({String pluginId, String trackId})? parseMusicPluginTrackPath(String path) {
  if (!path.startsWith('$kMusicPluginScheme://')) return null;
  final Uri? uri = Uri.tryParse(path);
  if (uri == null || uri.host.isEmpty || uri.pathSegments.length != 1) {
    return null;
  }
  return (pluginId: uri.host, trackId: uri.pathSegments.single);
}

bool isMusicPluginPath(String path) => parseMusicPluginTrackPath(path) != null;

String _uid(String prefix, String domain, String pluginId, String id) {
  final List<int> d = sha1
      .convert(utf8.encode('$domain\u0000$pluginId\u0000$id'))
      .bytes;
  final StringBuffer b = StringBuffer(prefix);
  for (int i = 0; i < 15; i++) {
    b.write(d[i].toRadixString(16).padLeft(2, '0'));
  }
  return b.toString();
}

/// 插件曲目在本机的播放身份（与本地曲库 / 服务器曲目的 uid 命名空间不同）。
String musicPluginTrackUid(String pluginId, String trackId) =>
    _uid('plg', 'fushi-music-plugin-track-v1', pluginId, trackId);

String musicPluginAlbumUid(String pluginId, String albumId) =>
    _uid('plga', 'fushi-music-plugin-album-v1', pluginId, albumId);
