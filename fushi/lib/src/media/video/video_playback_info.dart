import 'package:fushi/src/diagnostics/video_diag_stats.dart';

/// 播放器当前打开的流。文件大小以字节计，码率取最近的视频包，缓存取前向时长。
class VideoPlaybackInfo {
  VideoPlaybackInfo.fromProperties(Map<String, Object?> raw)
    : stats = VideoMpvStatsSnapshot.fromProperties(raw),
      codec = VideoMpvStatsSnapshot.parseString(raw['video-format']),
      fileBytes = VideoMpvStatsSnapshot.parseInt(raw['file-size']);

  final VideoMpvStatsSnapshot stats;
  final String? codec;
  final int? fileBytes;

  static const List<String> properties = <String>[
    'width',
    'height',
    'video-format',
    'container-fps',
    'video-bitrate',
    'demuxer-cache-duration',
    'file-size',
  ];
}
