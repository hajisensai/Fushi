import 'dart:io';
import 'dart:typed_data';

import 'package:fushi/src/asr_host/silero_vad_session.dart';
import 'package:fushi/src/mining/untimed_sentence_audio.dart';
import 'package:fushi_asr_core/asr_core.dart' as asr;
import 'package:fushi_core/fushi_core.dart' show createScratchTemp;
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:path/path.dart' as p;

/// 人声检测器：返回 [startMs] 起 [durationMs] 长那一段里的人声窗口（播放器轴毫秒，
/// 未外扩）。可替换（测试注入）。
///
/// [source] 可以是本地文件，也可以是网络流：网络流的连接参数（[httpHeaders] 防盗链头、
/// [tlsPinSha256] 互联钉扎；本机中继由调用方登记好再传改写后的地址）与制卡截音频同一份，
/// 由视频页的 `_ffmpegPlaybackInput` 给出。
abstract interface class UntimedVoiceSegmentDetector {
  Future<List<({int startMs, int endMs})>> detect({
    required String source,
    required int? audioStreamIndex,
    required int? audioStreamCount,
    required int startMs,
    required int durationMs,
    Map<String, String> httpHeaders,
    String? tlsPinSha256,
  });
}

/// 人声检测拿不到结果（模型下不来、ONNX 不可用、ffmpeg 解不出音频）。页面据此退回
/// 固定窗口并在来源小字里如实写「人声检测失败」。
class UntimedVoiceDetectionException implements Exception {
  const UntimedVoiceDetectionException(this.message);

  final String message;

  @override
  String toString() => 'UntimedVoiceDetectionException: $message';
}

/// 生产实现：ffmpeg 截出那一段 → Silero VAD（CPU，与有声书转写同一个切分状态机）。
class SileroUntimedVoiceSegmentDetector implements UntimedVoiceSegmentDetector {
  SileroUntimedVoiceSegmentDetector({FfmpegBackend Function()? backend})
    : _backend = backend ?? resolveFfmpegBackend;

  /// 全应用一份。模型与 ONNX 会话在 [SileroVadSessions]（模型经
  /// `SileroVadModelAsset` 单飞装，与 Galgame 回环人声检测共用）。
  static final SileroUntimedVoiceSegmentDetector shared =
      SileroUntimedVoiceSegmentDetector();

  final FfmpegBackend Function() _backend;

  @override
  Future<List<({int startMs, int endMs})>> detect({
    required String source,
    required int? audioStreamIndex,
    required int? audioStreamCount,
    required int startMs,
    required int durationMs,
    Map<String, String> httpHeaders = const <String, String>{},
    String? tlsPinSha256,
  }) async {
    if (!asr.isLocalOnnxRuntimeAvailable) {
      throw const UntimedVoiceDetectionException('ONNX runtime unavailable');
    }
    if (durationMs <= 0) return const <({int startMs, int endMs})>[];
    final asr.OnnxSession session;
    try {
      session = await SileroVadSessions.shared.open();
    } on Object catch (error) {
      throw UntimedVoiceDetectionException('VAD model unavailable: $error');
    }
    final Float32List pcm = await _decode(
      source: source,
      audioStreamIndex: audioStreamIndex,
      audioStreamCount: audioStreamCount,
      startMs: startMs,
      durationMs: durationMs,
      httpHeaders: httpHeaders,
      tlsPinSha256: tlsPinSha256,
    );
    final asr.AsrVadSegmenter segmenter = asr.AsrVadSegmenter(session: session);
    final List<asr.AsrSpeechSegment> segments = <asr.AsrSpeechSegment>[
      ...await segmenter.feed(asr.AsrPcmChunk(startSample: 0, samples: pcm)),
      ...await segmenter.flush(),
    ];
    return <({int startMs, int endMs})>[
      for (final asr.AsrSpeechSegment s in segments)
        (
          startMs: startMs + (s.rawStartMs ?? s.startMs),
          endMs: startMs + (s.rawEndMs ?? s.endMs),
        ),
    ];
  }

  Future<Float32List> _decode({
    required String source,
    required int? audioStreamIndex,
    required int? audioStreamCount,
    required int startMs,
    required int durationMs,
    required Map<String, String> httpHeaders,
    required String? tlsPinSha256,
  }) async {
    final Directory work = await createScratchTemp('fushi_untimed_vad_');
    try {
      final File out = File(p.join(work.path, 'window.wav'));
      final FfmpegRunResult result = await _backend().run(
        buildUntimedVoicePcmArgs(
          source: source,
          outputPath: out.path,
          startMs: startMs,
          durationMs: durationMs,
          audioStreamIndex: audioStreamIndex,
          audioStreamCount: audioStreamCount,
          httpHeaders: httpHeaders,
          tlsPinSha256: tlsPinSha256,
        ),
        const Duration(seconds: 30),
      );
      if (result.returnCode != 0 || !await out.exists()) {
        throw UntimedVoiceDetectionException(
          'ffmpeg exit ${result.returnCode}: ${result.output}',
        );
      }
      try {
        return decodeWavPcm16(await out.readAsBytes());
      } on FormatException catch (error) {
        throw UntimedVoiceDetectionException('bad WAV output: $error');
      }
    } finally {
      try {
        await work.delete(recursive: true);
      } on FileSystemException {
        // 临时目录删不掉（杀毒软件占用等）只是留一个小文件，不影响结果。
      }
    }
  }
}
