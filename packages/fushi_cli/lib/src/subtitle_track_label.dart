import 'package:fushi_subtitle_ref/fushi_subtitle_ref.dart';

/// CLI 人读标签：把 wire 里的字幕选择值（`null` / 字符串）渲染成一行中文。
/// 两个 CLI 命令（`online` 播放状态、`video player` 字幕状态）共用这一份。
String subtitleTrackLabel(Object? source) {
  if (source is! String) return source == null ? '未选' : '$source';
  return switch (SubtitleTrackRef.parse(source)) {
    null => '未选',
    SubtitleTrackOff() => '关闭',
    SubtitleTrackEmbedded(:final int streamIndex) => '内嵌轨 $streamIndex',
    SubtitleTrackHostSidecar(:final String fileName) => '互联外挂 $fileName',
    SubtitleTrackFile(:final String path) => path,
    SubtitleTrackUnrecognized(:final String raw) => raw,
  };
}
