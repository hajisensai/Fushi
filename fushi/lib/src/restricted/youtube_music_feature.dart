import 'package:fushi_engine/media/music/server/music_server.dart';

import 'package:fushi/src/restricted/restricted_slot.dart';

/// 一首 YouTube 曲目此刻可播的地址、请求头与过期时刻（epoch 毫秒，未知为 null）。
typedef MusicYoutubeStream = ({
  String url,
  Map<String, String> headers,
  int? expiresAt,
});

/// 音乐模块的 YouTube 内置音源：浏览器本体与起播期取流。
abstract interface class YoutubeMusicFeature {
  MusicServerBrowser createBrowser();

  /// 视频 id → 最高码率 audio-only 流；取不到抛（原样上抛，调用方折成「这一首拿不到流」）。
  Future<MusicYoutubeStream> resolveStream(String videoId);
}

final RestrictedSlot<YoutubeMusicFeature> youtubeMusicFeature =
    RestrictedSlot<YoutubeMusicFeature>('YouTube music source');
