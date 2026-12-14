/// Chapter structure of a subtitle book's audio files (embedded chapter
/// markers, title tag, duration), read with ffprobe. Feeds [planCueChapters]
/// when a body is generated from cues.
///
/// Runs through the engine's [FfmpegBackend] (`runProbe`), the host-injected
/// tool seam every other media probe uses: desktop and the headless server run
/// the ffprobe CLI (bundled / configured), Android and iOS the in-process
/// ffmpeg-kit backend the app installs. No probe available (no ffprobe, kit
/// not installed) = no markers and no duration: chapters then follow the
/// audio-file boundaries recorded on the cues, or the fixed-size fallback.
library;

import 'dart:convert';
import 'dart:io' show ProcessException;

import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// Files probed at the same time (one ffprobe process / kit session each).
const int kChapterProbeConcurrency = 4;

/// Per-file ffprobe budget; a container header read does not take longer.
const Duration kChapterProbeTimeout = Duration(seconds: 30);

/// Probes [audioPaths] (book order = [AudioCue.audioFileIndex] order). Never
/// throws: a file that cannot be probed yields its file name only.
Future<List<AudioFileChapterSource>> probeAudioFileChapterSources(
  List<String> audioPaths, {
  @visibleForTesting FfmpegBackend? backend,
}) async {
  final List<AudioFileChapterSource> out = <AudioFileChapterSource>[
    for (final String path in audioPaths)
      AudioFileChapterSource(fileName: p.basename(path)),
  ];
  if (audioPaths.isEmpty) return out;
  final FfmpegBackend tool = backend ?? resolveFfmpegBackend();
  int next = 0;
  Future<void> worker() async {
    while (next < audioPaths.length) {
      final int i = next++;
      out[i] = await _probeOne(tool, audioPaths[i]);
    }
  }

  await Future.wait<void>(<Future<void>>[
    for (int w = 0; w < kChapterProbeConcurrency && w < audioPaths.length; w++)
      worker(),
  ]);
  final int markers = out.fold<int>(
    0,
    (int n, AudioFileChapterSource f) => n + f.markers.length,
  );
  fushiDebugPrint(
    '[fushi-import] chapter probe: files=${audioPaths.length} '
    'markers=$markers',
  );
  return out;
}

Future<AudioFileChapterSource> _probeOne(
  FfmpegBackend tool,
  String path,
) async {
  final String fileName = p.basename(path);
  try {
    final FfmpegRunResult result = await tool.runProbe(<String>[
      '-v',
      'error',
      '-print_format',
      'json',
      '-show_chapters',
      '-show_format',
      path,
    ], kChapterProbeTimeout);
    if (!result.isSuccess) {
      fushiDebugPrint(
        '[fushi-import] chapter probe failed for "$fileName": '
        '${result.failureSummary}',
      );
      return AudioFileChapterSource(fileName: fileName);
    }
    return parseFfprobeChapterSource(result.output, fileName: fileName);
  } on ProcessException catch (e) {
    // No ffprobe (not bundled / not on PATH) is a normal degradation, not a
    // failed import: chapters fall back to file boundaries.
    fushiDebugPrint('[fushi-import] chapter probe unavailable: $e');
    return AudioFileChapterSource(fileName: fileName);
  } catch (e, stack) {
    engineLog.log('probeAudioFileChapterSources', e, stack);
    return AudioFileChapterSource(fileName: fileName);
  }
}

/// Parses ffprobe `-print_format json -show_chapters -show_format` stdout.
/// Tolerant: anything missing or malformed only drops that item.
AudioFileChapterSource parseFfprobeChapterSource(
  String stdout, {
  required String fileName,
}) {
  Object? decoded;
  try {
    decoded = jsonDecode(stdout.trim());
  } on FormatException {
    return AudioFileChapterSource(fileName: fileName);
  }
  if (decoded is! Map<String, Object?>) {
    return AudioFileChapterSource(fileName: fileName);
  }
  final Object? format = decoded['format'];
  final Object? chapters = decoded['chapters'];
  return AudioFileChapterSource(
    fileName: fileName,
    titleTag: format is Map<String, Object?> ? _tag(format, 'title') : null,
    durationMs: format is Map<String, Object?>
        ? _secondsToMs(format['duration'])
        : null,
    markers: <AudioChapterMarker>[
      if (chapters is List<Object?>)
        for (final Object? c in chapters)
          if (c is Map<String, Object?> &&
              _secondsToMs(c['start_time']) != null)
            AudioChapterMarker(
              startMs: _secondsToMs(c['start_time'])!,
              title: _tag(c, 'title'),
            ),
    ],
  );
}

/// Tag lookup ignoring key case (Vorbis comments / Matroska write `TITLE`).
String? _tag(Map<String, Object?> section, String key) {
  final Object? tags = section['tags'];
  if (tags is! Map<String, Object?>) return null;
  for (final MapEntry<String, Object?> e in tags.entries) {
    if (e.key.toLowerCase() == key && e.value is String) {
      final String value = (e.value! as String).trim();
      return value.isEmpty ? null : value;
    }
  }
  return null;
}

int? _secondsToMs(Object? raw) {
  final double? seconds = switch (raw) {
    final num v => v.toDouble(),
    final String v => double.tryParse(v),
    _ => null,
  };
  if (seconds == null || !seconds.isFinite || seconds < 0) return null;
  return (seconds * 1000).round();
}
