/// 在线音源插件的 app 侧装配（docs/specs/2026-10-28-music-plugins.md §5）：播放路径、
/// 播放身份、取流解析，以及 mpv 后端用的全局装配点。
///
/// 插件曲目的播放项路径是 `fushi-music-plugin://<插件 id>/<曲目 id>`——一个只认身份、不带
/// 地址的占位：真正的流地址在 mpv 后端打开这一首（[resolveMusicPluginMedia]）时才向插件要，
/// 平台给的短时效地址随每次重开自然刷新。
library;

import 'package:fushi_engine/media/music/music_plugin_identity.dart';
import 'package:fushi_music/fushi_music.dart';

import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/server/interconnect_music_client.dart';

export 'package:fushi_engine/media/music/music_plugin_identity.dart';

/// 插件曲目 → 播放项。源属性（编码 / 采样率）此时未知，取流后由信号路径面板按 mpv 实测显示。
MusicPlayItem musicPluginPlayItem(
  String pluginId,
  MusicPluginTrack track, {
  String? albumTitle,
  String? coverUrl,
}) => MusicPlayItem(
  trackUid: _playbackUid(pluginId, track.id),
  path: musicPluginTrackPath(pluginId, track.id),
  title: track.title,
  artist: track.artists.isEmpty ? null : track.artistText,
  album: track.albumTitle ?? albumTitle,
  albumUid: track.albumId == null
      ? null
      : musicPluginAlbumUid(pluginId, track.albumId!),
  discNo: track.discNo,
  trackNo: track.trackNo,
  durationMs: track.durationMs,
  coverPath: track.coverUrl ?? coverUrl,
  artistRefs: <MusicPlayArtistRef>[
    for (final MusicPluginArtistRef a in track.artists)
      MusicPlayArtistRef(id: a.id, name: a.name),
  ],
  sourceAlbumId: track.albumId,
);

/// 播放身份；借用的上锁插件顺手记成不留痕的（按 uid 落库的地方认得出来）。
String _playbackUid(String pluginId, String trackId) {
  final String uid = musicPluginTrackUid(pluginId, trackId);
  InterconnectMusicHosts.instance?.noteGuestTrack(pluginId, uid);
  return uid;
}

/// 凭媒体口令向别的设备临时借用的上锁插件：不下载、不入库、不留痕。
bool isGuestMusicPlugin(String pluginId) =>
    InterconnectMusicHosts.instance?.isGuestPlugin(pluginId) ?? false;

/// 服务器码率上限（kbps，0 = 原样）→ 插件取流音质档。只用于「在线插件音质」没单独设过时的
/// 缺省值（`MusicHost.musicPluginQuality`）：在它独立出来之前两者共用一个设置，升级后听到的不变。
MusicPluginQuality musicPluginQualityForBitrate(int maxKbps) =>
    switch (maxKbps) {
      <= 0 => MusicPluginQuality.lossless,
      >= 320 => MusicPluginQuality.high,
      _ => MusicPluginQuality.standard,
    };

/// 取流失败（插件报错 / 只给试听 / 地址越权）：消息直接给用户看。
final class MusicPluginStreamUnavailable implements Exception {
  const MusicPluginStreamUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 插件曲目路径 → 流（mpv 后端取流用；缺省 [resolveMusicPluginStream]，测试注入替身）。
/// 失败抛 [MusicPluginStreamUnavailable]。
typedef MusicPluginStreamResolver =
    Future<MusicPluginStream> Function(String path);

/// 插件给的流地址提前多久视为过期：预排的下一首在到期前这么久重取，免得放到它（或长暂停
/// 后续播）时拿着已失效的地址。
const Duration kMusicPluginStreamRefreshMargin = Duration(seconds: 60);

/// mpv 后端用的全局装配点：`AppModel` 建音乐会话时装上（合规门没过 / 未装配时为 null，
/// 插件曲目按不可播放处理）。管理器按需懒建：重启后从队列恢复的插件曲目也能取流。
class MusicPluginPlaybackHost {
  const MusicPluginPlaybackHost({required this.manager, required this.quality});

  final MusicPluginManager Function() manager;

  /// 这首（插件占位路径）按哪一档取流：播放器里「只对这首」的临时选择优先，其次是默认档。
  final MusicPluginQuality Function(String path) quality;
}

MusicPluginPlaybackHost? musicPluginPlaybackHost;

/// 插件曲目 → 可交给 mpv 的流（URL + 请求头）。失败抛 [MusicPluginStreamUnavailable]。
Future<MusicPluginStream> resolveMusicPluginStream(String path) async {
  final ({String pluginId, String trackId})? ref = parseMusicPluginTrackPath(
    path,
  );
  final MusicPluginPlaybackHost? host = musicPluginPlaybackHost;
  if (ref == null || host == null) {
    throw const MusicPluginStreamUnavailable('插件音源不可用');
  }
  return fetchFullMusicPluginStream(
    host.manager().source(ref.pluginId),
    ref.trackId,
    quality: host.quality(path),
  );
}

/// 只给了试听片段的曲目：播放、转写、下载都拒绝（下载入口据此提示，见
/// music_plugin_download.dart）。
final class MusicPluginTrialOnly extends MusicPluginStreamUnavailable {
  const MusicPluginTrialOnly() : super('该曲目只能试听片段');
}

/// 向插件取一首的完整流（播放 [resolveMusicPluginStream] 与下载共用这一条判据）：插件报错
/// 抛 [MusicPluginStreamUnavailable]，只给试听片段抛 [MusicPluginTrialOnly]。
Future<MusicPluginStream> fetchFullMusicPluginStream(
  MusicPluginSource source,
  String trackId, {
  required MusicPluginQuality quality,
}) async {
  try {
    final MusicPluginStream s = await source.stream(trackId, quality: quality);
    if (s.isTrial) throw const MusicPluginTrialOnly();
    return s;
  } on MusicPluginException catch (e) {
    throw MusicPluginStreamUnavailable(e.message);
  }
}
