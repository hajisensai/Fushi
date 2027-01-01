import 'package:fushi/src/media/music/analysis/music_audio_analysis_service.dart'
    show MusicAudioAnalysisTarget;
import 'package:fushi/src/media/music/music_output_backend.dart'
    show MusicPlayItem;
import 'package:fushi/src/media/music/music_remote_media.dart'
    show musicItemResolvesStream;

/// 播放项 → 整首音频分析的目标；本机没有这个文件的（插件 / 网络来源 / 服务器曲库 / 试听片段）
/// 为 null（全屏歌词动画退回歌词包络，智能衔接退回普通交叉淡入）。
MusicAudioAnalysisTarget? musicAudioAnalysisTargetOf(MusicPlayItem? item) {
  if (item == null || item.isPreview || item.path.isEmpty) return null;
  if (musicItemResolvesStream(item) || item.path.contains('://')) return null;
  final int? start = item.startMs;
  final int? end = item.endMs;
  return MusicAudioAnalysisTarget(
    trackUid: item.trackUid,
    path: item.path,
    cueStartMs: start,
    durationMs: start != null && end != null && end > start
        ? end - start
        : null,
  );
}
