import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/foundation/engine_paths.dart'
    show appScratchDirectory;
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/mining/sentence_audio_format.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show MiningMediaCompression;
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/delegating_anki_repository.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// A single snapshot covers both audio fields, even if preferences change
/// while ffmpeg is measuring the first one.
final class MiningAudioPolicy {
  const MiningAudioPolicy({
    required this.target,
    required this.format,
    required this.tier,
  });
  final int target;
  final SentenceAudioFormat format;
  final int tier;
}

/// FFmpeg emits -inf for silence and intervals shorter than the 400 ms
/// integrated loudness measurement window. Do not amplify either.
double? miningLoudnessGainDb(String report, int target) {
  double measure(String key) {
    final String? value = RegExp(
      '"$key"'
      r'\s*:\s*"([^"]+)"',
    ).firstMatch(report)?.group(1);
    if (value == '-inf') return double.negativeInfinity;
    final double? parsed = double.tryParse(value ?? '');
    if (parsed == null || !parsed.isFinite) {
      throw const FormatException('Missing loudness measurement');
    }
    return parsed;
  }

  final double integrated = measure('input_i');
  final double peak = measure('input_tp');
  if (!integrated.isFinite || !peak.isFinite) return null;
  // Apply one linear gain to the whole clip. Preserve dynamics, reserving
  // 2 dB of true-peak headroom before the final lossy encode.
  return math.min(target - integrated, -2.0 - peak);
}

Future<String> _normalize(String path, MiningAudioPolicy policy) async {
  final FfmpegBackend backend = resolveFfmpegBackend();
  const Duration timeout = Duration(minutes: 2);
  final List<String> input = <String>[
    '-hide_banner',
    '-nostats',
    '-protocol_whitelist',
    'file',
    '-i',
    path,
    '-map',
    '0:a:0',
    '-vn',
  ];
  final FfmpegRunResult probe = await backend.run(<String>[
    ...input,
    '-af',
    'loudnorm=print_format=json',
    '-f',
    'null',
    '-',
  ], timeout);
  if (!probe.isSuccess) throw const FormatException('Cannot measure audio');
  final double? gain = miningLoudnessGainDb(probe.output, policy.target);
  if (gain == null || gain.abs() < 0.05) return path;
  final Directory scratch = appScratchDirectory(AppStorageArea.wordAudioTemp);
  await scratch.create(recursive: true);
  final Directory work = await scratch.createTemp('normalize-');
  try {
    final String ext = policy.format.extension;
    final File output = File(p.join(work.path, 'clip.$ext'));
    final ({int channels, String bitrate}) quality =
        MiningMediaCompression.audioTiers[policy.tier];
    final FfmpegRunResult result = await backend.run(<String>[
      ...input,
      '-af',
      'volume=${gain.toStringAsFixed(3)}dB',
      ...sentenceAudioCodecArgs(
        outputPath: output.path,
        channels: quality.channels,
        bitrate: quality.bitrate,
      ),
      output.path,
    ], timeout);
    if (!result.isSuccess || await output.length() == 0) {
      throw const FormatException('Cannot normalize audio');
    }
    final List<int> bytes = await output.readAsBytes();
    final String name = await fushiAnkiMediaFilenameForBytesAsync(
      prefix: 'fushi_audio_',
      bytes: bytes,
      sourceName: output.path,
      fallbackExtension: ext,
    );
    return (await writeAnkiMediaStagingFile(name, bytes: bytes)).path;
  } finally {
    await work.delete(recursive: true);
  }
}

/// Normalize before dispatch to review, Anki or the offline queue. Staged
/// files are content-addressed and outlive asynchronous consumers.
final class MiningLoudnessRepository extends DelegatingAnkiRepository {
  MiningLoudnessRepository({required super.inner, required this.policy});
  final MiningAudioPolicy Function() policy;

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    final MiningAudioPolicy settings =
        (AnkiMiningSettings.forLayer(this) as MiningAudioPolicy?) ?? policy();
    if (settings.target == 0) {
      return inner.mineEntry(rawPayloadJson: rawPayloadJson, context: context);
    }
    String payload = rawPayloadJson;
    AnkiMiningContext prepared = context;
    try {
      final String? sentence = context.sentenceAudioPath;
      if (!context.synchronizedVideo &&
          sentence != null &&
          sentence.isNotEmpty) {
        prepared = context.withMediaRefs(
          coverRef: context.coverPath,
          sentenceAudioRef: await _normalize(sentence, settings),
        );
      }
      final Object? decoded = jsonDecode(rawPayloadJson);
      if (decoded is Map<String, dynamic> &&
          decoded['audio'] is String &&
          (decoded['audio'] as String).isNotEmpty) {
        final String ref = decoded['audio'] as String;
        final AnkiLocalAudio word = await materializeAnkiWordAudio(
          ref,
          httpFailureReason: (int status, String url) => status.toString(),
          errorReason: (Object error, String url) =>
              error.runtimeType.toString(),
        );
        // Keep unresolved references for the offline queue's existing retry path.
        final File? file = word.file;
        if (file != null) {
          decoded['audio'] = await _normalize(file.path, settings);
          payload = jsonEncode(decoded);
        }
      }
    } on Exception catch (e, stack) {
      return MineOutcome.failure(
        t.mining_target_lufs_failure,
        error: e,
        stackTrace: stack,
      );
    }
    return inner.mineEntry(rawPayloadJson: payload, context: prepared);
  }
}
