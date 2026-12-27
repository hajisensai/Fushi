import 'package:fushi_engine/media/music/server/music_server.dart';
import 'package:fushi_engine/media/music/youtube/youtube_music_client.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart';

import 'package:fushi/src/restricted/youtube_music_feature.dart';

/// 装上 YouTube 内置音源的实现。
void installYoutubeMusicFeature() =>
    youtubeMusicFeature.install(const _YoutubeMusicFeature());

final class _YoutubeMusicFeature implements YoutubeMusicFeature {
  const _YoutubeMusicFeature();

  @override
  MusicServerBrowser createBrowser() =>
      YoutubeMusicClient(displayName: 'YouTube');

  /// 经 `youtube_explode_dart` 取最高码率 audio-only 流。
  @override
  Future<MusicYoutubeStream> resolveStream(String videoId) async {
    final YoutubeAudioStream s = await resolveYoutubeAudioStream(videoId);
    return (url: s.url, headers: s.httpHeaders, expiresAt: s.expiresAt);
  }
}
