import 'dart:io';
import 'dart:math' as math;

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_timing_check.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart';
import 'package:fushi_engine/media/video/video_subtitle_source.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/video/audio_energy_probe.dart';
import 'package:fushi/src/media/video/subtitle_auto_align.dart';

/// 这么久没有一句字幕就列出来，供人跳过去看是不是缺了（片头片尾曲约 90 秒）。
const int kSubtitleCheckGapMs = 60 * 1000;

/// 最多列几段，长的优先。
const int kSubtitleCheckMaxGaps = 12;

/// 整体偏移在这以内算对得上；声音能量的起点本来就比说话早晚一点。
const int kSubtitleCheckOffsetToleranceMs = 500;

typedef SubtitleCheckRunner =
    Future<Map<String, Object?>> Function({
      required String bookUid,
      required String videoPath,
      required String subtitlePath,
      required bool withAudio,
    });

/// 核对一份字幕文件。[withAudio] 时才抽声音比对时间轴（要几十秒）。
Future<Map<String, Object?>> checkVideoSubtitle({
  required String bookUid,
  required String videoPath,
  required String subtitlePath,
  required bool withAudio,
}) async {
  final SubtitleFormat? format = subtitleFormatForPath(subtitlePath);
  if (format == null) return const <String, Object?>{'status': 'unreadable'};
  final String content;
  final List<AudioCue> cues;
  try {
    content = await readTextWithEncoding(File(subtitlePath));
    cues = await parseSubtitleContentAsync(
      format,
      content: content,
      bookUid: bookUid,
    );
  } on Exception {
    return const <String, Object?>{'status': 'unreadable'};
  }
  if (cues.isEmpty) return const <String, Object?>{'status': 'unreadable'};
  final int? videoMs = (await probeVideoFacts(videoPath)).durationMs;
  final SubtitleTimingCheck length = checkSubtitleTiming(
    summarizeSubtitleTiming(content),
    video: videoMs == null ? null : KnownVideoDuration.probed(videoMs),
  );
  return <String, Object?>{
    'status': 'ok',
    'file': p.basename(subtitlePath),
    'format': p.extension(subtitlePath).replaceFirst('.', '').toLowerCase(),
    'lines': cues.length,
    'firstMs': cues.map((AudioCue c) => c.startMs).reduce(math.min),
    'lastMs': cues.map((AudioCue c) => c.endMs).reduce(math.max),
    'videoMs': ?videoMs,
    if (length.rejected) 'problem': length.detail ?? length.verdict.name,
    'gaps': <Map<String, Object?>>[
      for (final ({int startMs, int endMs}) gap in subtitleGaps(cues, videoMs))
        <String, Object?>{'startMs': gap.startMs, 'endMs': gap.endMs},
    ],
    if (withAudio) 'timing': await _timing(cues, videoPath, videoMs),
  };
}

/// 长时间没有字幕的时段（含开头与结尾），按先后排。
List<({int startMs, int endMs})> subtitleGaps(
  List<AudioCue> cues,
  int? videoMs,
) {
  final List<AudioCue> sorted = <AudioCue>[...cues]
    ..sort((AudioCue a, AudioCue b) => a.startMs.compareTo(b.startMs));
  final List<({int startMs, int endMs})> gaps = <({int startMs, int endMs})>[];
  int covered = 0;
  void add(int until) {
    if (until - covered >= kSubtitleCheckGapMs) {
      gaps.add((startMs: covered, endMs: until));
    }
  }

  for (final AudioCue cue in sorted) {
    add(cue.startMs);
    covered = math.max(covered, cue.endMs);
  }
  if (videoMs != null) add(videoMs);
  if (gaps.length <= kSubtitleCheckMaxGaps) return gaps;
  gaps.sort(
    (({int startMs, int endMs}) a, ({int startMs, int endMs}) b) =>
        (b.endMs - b.startMs).compareTo(a.endMs - a.startMs),
  );
  return gaps.sublist(0, kSubtitleCheckMaxGaps)..sort(
    (({int startMs, int endMs}) a, ({int startMs, int endMs}) b) =>
        a.startMs.compareTo(b.startMs),
  );
}

Future<Map<String, Object?>> _timing(
  List<AudioCue> cues,
  String videoPath,
  int? videoMs,
) async {
  final int durationMs = math.min(
    videoMs ?? cues.last.endMs,
    kSubtitleAutoAlignProbeLimitMs,
  );
  final List<double> audio = normalizeAudioEnergyEnvelope(
    await extractAudioEnergyEnvelope(
      videoPath: videoPath,
      windowMs: kSubtitleAutoAlignBinMs,
    ),
  );
  return subtitleTimingVerdict(
    audio,
    buildCueActivityEnvelope(cues, durationMs),
  );
}

/// 整段和前后两半各测一次偏移：整段偏 = 平移就能修；两半不一样 = 帧率或版本不对。
Map<String, Object?> subtitleTimingVerdict(
  List<double> audio,
  List<double> lines,
) {
  final int n = math.min(audio.length, lines.length);
  SubtitleAutoAlignResult measure(int from, int to) =>
      bestOffsetMsByCrossCorrelation(
        audio.sublist(from, to),
        lines.sublist(from, to),
      );
  const Map<String, Object?> unknown = <String, Object?>{'verdict': 'unknown'};
  if (n == 0) return unknown;
  final SubtitleAutoAlignResult whole = measure(0, n);
  final SubtitleAutoAlignResult first = measure(0, n ~/ 2);
  final SubtitleAutoAlignResult second = measure(n ~/ 2, n);
  if (first.status == SubtitleAutoAlignStatus.aligned &&
      second.status == SubtitleAutoAlignStatus.aligned &&
      (first.offsetMs - second.offsetMs).abs() >
          kSubtitleCheckOffsetToleranceMs) {
    return <String, Object?>{
      'verdict': 'drifts',
      'firstHalfMs': first.offsetMs,
      'secondHalfMs': second.offsetMs,
    };
  }
  if (whole.status != SubtitleAutoAlignStatus.aligned) return unknown;
  return <String, Object?>{
    'verdict': whole.offsetMs.abs() <= kSubtitleCheckOffsetToleranceMs
        ? 'aligned'
        : 'shifted',
    'offsetMs': whole.offsetMs,
    'confidence': double.parse(whole.confidence.toStringAsFixed(2)),
  };
}
