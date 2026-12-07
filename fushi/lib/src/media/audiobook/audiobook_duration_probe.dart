import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/tts/studio/tts_render_mix.dart'
    show readMp4PresentationDurationMs;
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// app 里读有声书音频文件时长的唯一实现（BUG-5957）：导入时给 cue 归文件
/// （[AudiobookStorage.audioDurationProbeMs]，见 [probeAudiobookAudioDurationMs]）与
/// M4B / 字幕导出（`tts_audiobook_export.dart`）共用同一套 ffmpeg 时长判据
/// （[audioDurationMsFromFfmpegProbe]），不再各写一份。

/// `ffmpeg -i <file>` 输出里的时长与第一条音频流参数。
({int? durationMs, String? codec, int? sampleRate, String? channels})
parseFfmpegInputInfo(String output) {
  final RegExpMatch? d = RegExp(
    r'Duration:\s*(\d+):(\d{2}):(\d{2})\.(\d+)',
  ).firstMatch(output);
  int? durationMs;
  if (d != null) {
    final String frac = d.group(4)!;
    durationMs =
        (int.parse(d.group(1)!) * 3600 +
                int.parse(d.group(2)!) * 60 +
                int.parse(d.group(3)!)) *
            1000 +
        (int.parse(frac) * 1000 / _pow10(frac.length)).round();
  }
  final RegExpMatch? a = RegExp(
    r'Stream #\d+:\d+[^:]*:\s*Audio:\s*([A-Za-z0-9_]+)[^\n]*?,\s*(\d+) Hz,\s*([^,\n]+)',
  ).firstMatch(output);
  return (
    durationMs: durationMs,
    codec: a?.group(1),
    sampleRate: a == null ? null : int.parse(a.group(2)!),
    channels: a?.group(3)?.trim(),
  );
}

int _pow10(int n) {
  int v = 1;
  for (int i = 0; i < n; i++) {
    v *= 10;
  }
  return v;
}

const Set<String> _mp4FamilyExtensions = <String>{
  '.m4a',
  '.m4b',
  '.mp4',
  '.mov',
};

/// [path] 的时长（毫秒）：MP4 系取容器里的精确呈现时长（`ffmpeg -i` 的 Duration 只到
/// 10 毫秒且含编码器延迟），其余取 [ffmpegInputOutput]（同一文件 `ffmpeg -i` 的输出）
/// 里的 Duration。读不出返回 null。
Future<int?> audioDurationMsFromFfmpegProbe(
  String path,
  String ffmpegInputOutput,
) async {
  final int? exact =
      _mp4FamilyExtensions.contains(p.extension(path).toLowerCase())
      ? await readMp4PresentationDurationMs(path)
      : null;
  return exact ?? parseFfmpegInputInfo(ffmpegInputOutput).durationMs;
}

/// 跑一次 `ffmpeg -i <path>` 读时长（[audioDurationMsFromFfmpegProbe]）；读不出
/// 返回 null。ffmpeg 起不来（后端不可用）时抛，由调用方决定怎么报。
Future<int?> ffmpegAudioDurationMs(
  String path, {
  FfmpegBackend? backend,
}) async {
  final FfmpegRunResult probe = await (backend ?? resolveFfmpegBackend())
      .runQuery(<String>[
        '-hide_banner',
        '-i',
        path,
      ], const Duration(seconds: 30));
  return audioDurationMsFromFfmpegProbe(path, probe.output);
}

/// 一次性 just_audio [AudioPlayer] 读时长（探完即释放）。探不出（损坏 / 解码不支持 /
/// 插件在本平台不可用）返回 0。构造本身也在 try 里：插件不可用时 [AudioPlayer] 的构造
/// 就会抛（例如没有 Flutter binding 的上下文），那同样是「探不出」。
Future<int> justAudioDurationProbeMs(String path) async {
  AudioPlayer? player;
  try {
    player = AudioPlayer();
    final Duration? dur = await player.setFilePath(path);
    return dur?.inMilliseconds ?? 0;
  } catch (_) {
    return 0;
  } finally {
    await player?.dispose();
  }
}

/// 导入时的单文件时长探测（装进 [AudiobookStorage.audioDurationProbeMs]）：先用
/// just_audio（[primary]），它探不出（0）再用 ffmpeg（[fallback]，与导出同一判据）。
/// 两个都探不出返回 0，引擎据此报「cue 没能分到各文件」而不是猜。
///
/// ffmpeg 起不来时记进错误日志再按探不出处理：时长探测失败不该让整次导入失败，
/// 失败本身由引擎的 `CueFileSplitFailed` 报给用户。
Future<int> probeAudiobookAudioDurationMs(
  String path, {
  Future<int> Function(String path) primary = justAudioDurationProbeMs,
  Future<int?> Function(String path) fallback = ffmpegAudioDurationMs,
}) async {
  final int first = await primary(path);
  if (first > 0) return first;
  try {
    final int? second = await fallback(path);
    return second != null && second > 0 ? second : 0;
  } on Exception catch (e, stack) {
    ErrorLogService.instance.log('AudiobookDurationProbe.ffmpeg', e, stack);
    return 0;
  }
}
