/// YouTube 内置音源曲目的身份：播放路径 ↔ 视频 id。只解析字符串、不联网；歌单 / 收藏 / 历史里
/// 存着这种路径的条目在每个平台都要能读出来，所以不和浏览器本体（`youtube/`，商店受限实现）
/// 放在一起。
library;

/// YouTube 音源曲目播放路径的 scheme。
const String kYoutubeMusicScheme = 'fushi-music-youtube';

/// 浏览器的 `MusicServerBrowser.serverId`（来源排序 / 启停偏好里的 key 由 app 侧派生）。
const String kYoutubeMusicServerId = 'youtube';

final RegExp _videoIdPattern = RegExp(r'^[A-Za-z0-9_-]{11}$');

/// YouTube 视频 id → 音乐播放路径（host 固定为 `video`：URI host 会被规范成小写，而 videoId
/// 区分大小写，所以 id 放在路径段里）。
String youtubeMusicTrackPath(String videoId) => Uri(
  scheme: kYoutubeMusicScheme,
  host: 'video',
  pathSegments: <String>[videoId],
).toString();

/// 音乐播放路径 → YouTube 视频 id；不是 YouTube 音源曲目返回 null。
String? youtubeMusicVideoIdFromPath(String path) {
  if (!path.startsWith('$kYoutubeMusicScheme://')) return null;
  final Uri? uri = Uri.tryParse(path);
  if (uri == null || uri.host != 'video' || uri.pathSegments.length != 1) {
    return null;
  }
  final String id = uri.pathSegments.single;
  return _videoIdPattern.hasMatch(id) ? id : null;
}

/// [id] 是不是合法的 YouTube 视频 id。
bool isYoutubeMusicVideoId(String id) => _videoIdPattern.hasMatch(id);

bool isYoutubeMusicTrackPath(String path) =>
    youtubeMusicVideoIdFromPath(path) != null;
