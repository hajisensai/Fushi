/// 章文件里的句段：每句独立编码、占整数个编码帧，改一句只换掉它那几帧。
///
/// 格式与实测见 `docs/specs/2026-12-24-audiobook-sentence-storage-and-package.md` §2。
/// 这里管：句段怎么编（[encodeTtsSegment]）、响度增益怎么定（[ttsVoiceGain]）、停顿怎么
/// 换成静音帧（[planTtsChapterLayout]）、怎么从现有的章里取回一句
/// （[ttsSegmentFromChapter]）、怎么拼成章文件（[assembleTtsChapter]）。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:fushi_engine/media/audio/mp4_audio_frames.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/media/video/ffmpeg_watched_run.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_silence.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/music/music_loudness_scanner.dart'
    show MusicLoudnessMeasurement, parseEbur128Summary;

/// 章音频的编码参数。每本书每章都一样：句段才能在章之间、成品才能在 M4B 导出时直接拼。
enum TtsChapterCodec {
  /// 44.1 kHz 单声道是 ACX 接受的有声书格式。
  aac(encoder: 'aac', bitrate: '96k', sampleRate: 44100, frame: 1024),
  opus(encoder: 'libopus', bitrate: '48k', sampleRate: 48000, frame: 960);

  const TtsChapterCodec({
    required this.encoder,
    required this.bitrate,
    required this.sampleRate,
    required this.frame,
  });

  final String encoder;
  final String bitrate;
  final int sampleRate;

  /// 每帧样本数。
  final int frame;

  static TtsChapterCodec of({required bool opus}) =>
      opus ? TtsChapterCodec.opus : TtsChapterCodec.aac;
}

/// 句段前后各垫几帧静音：接缝两侧都是静音帧，重叠相加不会带出上一句的尾巴。
const int kTtsSegmentPadFrames = 1;

/// 响度目标（ACX 口径：RMS −23..−18 dB、峰值 ≤ −3 dB）。
const double kTtsLoudnessTargetLufs = -19;
const double kTtsPeakCeilingDb = -3;

/// 一个声音最多调这么多：再离谱的测量值（一声短促的喊）也不把整章推爆。
const double kTtsMaxGainDb = 15;

/// 一个声音累计量过这么久，它的增益才拿去给别的章用。
const int kTtsStableGainMs = 10000;

/// 一个声音的响度增益，[measuredMs] 是据以算出它的音频长度。
class TtsVoiceGain {
  const TtsVoiceGain({required this.gainDb, required this.measuredMs});

  final double gainDb;
  final int measuredMs;

  bool get stable => measuredMs >= kTtsStableGainMs;

  Map<String, Object?> toJson() => <String, Object?>{
    'gain': gainDb,
    'ms': measuredMs,
  };

  static TtsVoiceGain? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? gain = raw['gain'], ms = raw['ms'];
    if (gain is! num || !gain.isFinite || ms is! int || ms < 0) return null;
    return TtsVoiceGain(gainDb: gain.toDouble(), measuredMs: ms);
  }
}

/// 一章的帧布局（清单 `seg`）：各句、各处停顿占几帧。
///
/// `句 k 的起点 = (前面全部帧数 + 前垫) × 每帧样本数`。编码器前导不进这个式子：文件的编辑
/// 列表扣掉了它。
class TtsChapterSegments {
  const TtsChapterSegments({
    required this.sampleRate,
    required this.samplesPerFrame,
    required this.primingSamples,
    required this.sentenceFrames,
    required this.gapFrames,
    this.voiceGains = const <String, TtsVoiceGain>{},
  });

  final int sampleRate;
  final int samplesPerFrame;
  final int primingSamples;
  final List<int> sentenceFrames;

  /// 长度 = 句数 + 1：章首、各句之后。
  final List<int> gapFrames;

  /// 声音身份摘要 → 增益（没做响度归一化时为空）。
  final Map<String, TtsVoiceGain> voiceGains;

  /// 句 [k] 的第一帧。
  int firstFrameOf(int k) {
    int at = gapFrames[0];
    for (int i = 0; i < k; i++) {
      at += sentenceFrames[i] + gapFrames[i + 1];
    }
    return at;
  }

  int get totalFrames => firstFrameOf(sentenceFrames.length);

  int _ms(int samples) => (samples * 1000 / sampleRate).round();

  /// 各句声音（不含前垫）的开始时刻。
  List<int> get startsMs {
    final List<int> out = <int>[];
    int at = gapFrames[0];
    for (int i = 0; i < sentenceFrames.length; i++) {
      out.add(_ms((at + kTtsSegmentPadFrames) * samplesPerFrame));
      at += sentenceFrames[i] + gapFrames[i + 1];
    }
    return out;
  }

  int get fileDurationMs =>
      _ms(math.max(0, totalFrames * samplesPerFrame - primingSamples));

  Map<String, Object?> toJson() => <String, Object?>{
    'rate': sampleRate,
    'frame': samplesPerFrame,
    'prime': primingSamples,
    's': sentenceFrames,
    'g': gapFrames,
    if (voiceGains.isNotEmpty)
      'voice': <String, Object?>{
        for (final MapEntry<String, TtsVoiceGain> e in voiceGains.entries)
          e.key: e.value.toJson(),
      },
  };

  /// 形状不对返回 null。[sentences] = 这章的句数。
  static TtsChapterSegments? fromJson(Object? raw, {required int sentences}) {
    if (raw is! Map) return null;
    final Object? rate = raw['rate'], frame = raw['frame'];
    final Object? prime = raw['prime'];
    if (rate is! int || rate <= 0 || frame is! int || frame <= 0) return null;
    if (prime is! int || prime < 0) return null;
    List<int>? counts(Object? list, {required int length, required int min}) {
      if (list is! List || list.length != length) return null;
      final List<int> out = <int>[
        for (final Object? v in list)
          if (v is int && v >= min) v,
      ];
      return out.length == length ? List<int>.unmodifiable(out) : null;
    }

    final List<int>? s = counts(raw['s'], length: sentences, min: 1);
    final List<int>? g = counts(raw['g'], length: sentences + 1, min: 0);
    if (s == null || g == null) return null;
    final Object? voices = raw['voice'];
    return TtsChapterSegments(
      sampleRate: rate,
      samplesPerFrame: frame,
      primingSamples: prime,
      sentenceFrames: s,
      gapFrames: g,
      voiceGains: <String, TtsVoiceGain>{
        if (voices is Map)
          for (final MapEntry<Object?, Object?> e in voices.entries)
            if ((e.key, TtsVoiceGain.fromJson(e.value)) case (
              final String key,
              final TtsVoiceGain gain,
            ))
              key: gain,
      },
    );
  }
}

/// 一句编好的帧：[run] 为 null = 静音（没配上的句子 / 纯标点句），由拼章时补静音帧。
class TtsSegment {
  const TtsSegment.audio(Mp4FrameRun this.run, {required this.durationMs});

  const TtsSegment.silence({required this.durationMs}) : run = null;

  final Mp4FrameRun? run;

  /// 声音本身的长度（不含前后垫的静音）。
  final int durationMs;

  /// 占几帧。静音段与有声段同一算法：声音 + 前后垫 + 编码器前导，向上取整。
  int framesIn(TtsChapterCodec codec) =>
      run?.count ??
      (durationMs * codec.sampleRate / 1000 / codec.frame).ceil() +
          2 * kTtsSegmentPadFrames +
          1;
}

/// 停顿（毫秒，长度 = 句数 + 1）换成静音帧数。
///
/// 句段自带的静音（后垫、补齐、下一段的前垫）已经在两句之间，先从停顿里扣掉；停顿比它还
/// 短时为 0 帧。
TtsChapterSegments planTtsChapterLayout({
  required TtsChapterCodec codec,
  required int primingSamples,
  required List<TtsSegment> segments,
  required List<int> gapsMs,
  Map<String, TtsVoiceGain> voiceGains = const <String, TtsVoiceGain>{},
}) {
  if (gapsMs.length != segments.length + 1) {
    throw ArgumentError.value(gapsMs.length, 'gapsMs');
  }
  int samplesOf(int ms) => (ms * codec.sampleRate / 1000).round();
  final int pad = kTtsSegmentPadFrames * codec.frame;
  int framesFor(int gapMs, int built) =>
      math.max(0, ((samplesOf(gapMs) - built) / codec.frame).round());

  final List<int> frames = <int>[
    for (final TtsSegment s in segments) s.framesIn(codec),
  ];
  final List<int> gaps = <int>[framesFor(gapsMs.first, pad)];
  for (int k = 0; k < segments.length; k++) {
    final int tail =
        frames[k] * codec.frame - pad - samplesOf(segments[k].durationMs);
    final bool last = k == segments.length - 1;
    // 章尾没有下一段的前垫，反而被编辑列表扣掉一份前导。
    gaps.add(framesFor(gapsMs[k + 1], tail + (last ? -primingSamples : pad)));
  }
  return TtsChapterSegments(
    sampleRate: codec.sampleRate,
    samplesPerFrame: codec.frame,
    primingSamples: primingSamples,
    sentenceFrames: frames,
    gapFrames: gaps,
    voiceGains: voiceGains,
  );
}

/// 现有的章 [track] 里第 [k] 句的帧（[layout] 是那一章的布局）。帧数对不上（文件被换过）
/// 返回 null，调用方当作没有。
TtsSegment? ttsSegmentFromChapter({
  required Mp4AudioTrack track,
  required TtsChapterSegments layout,
  required int k,
  required int durationMs,
}) {
  if (track.frameCount != layout.totalFrames ||
      track.sampleRate != layout.sampleRate ||
      track.samplesPerFrame != layout.samplesPerFrame) {
    return null;
  }
  return TtsSegment.audio(
    Mp4FrameRun(track, layout.firstFrameOf(k), layout.sentenceFrames[k]),
    durationMs: durationMs,
  );
}

/// 编一句的 ffmpeg 参数。[fromMs] / [lengthMs]：只取输入的这一段（从旧章里切一句）。
List<String> buildTtsSegmentEncodeArgs({
  required String inputPath,
  required String outputPath,
  required TtsChapterCodec codec,
  double gainDb = 0,
  int? fromMs,
  int? lengthMs,
}) {
  final int pad = kTtsSegmentPadFrames * codec.frame;
  return <String>[
    '-y',
    if (fromMs != null) ...<String>['-ss', (fromMs / 1000).toStringAsFixed(3)],
    if (lengthMs != null) ...<String>[
      '-t',
      (lengthMs / 1000).toStringAsFixed(3),
    ],
    '-i',
    inputPath,
    '-vn',
    '-af',
    <String>[
      'aresample=${codec.sampleRate}',
      'aformat=channel_layouts=mono',
      if (gainDb != 0) 'volume=${gainDb.toStringAsFixed(2)}dB',
      // 前垫：时间戳后移 [pad] 个样本，再让重采样器从 0 补静音（随包 ffmpeg 没有 adelay）。
      'asetpts=(N+$pad)/SR/TB',
      'aresample=async=1:first_pts=0',
      'apad=pad_len=$pad',
    ].join(','),
    '-c:a',
    codec.encoder,
    '-b:a',
    codec.bitrate,
    '-map_metadata',
    '-1',
    '-f',
    'mp4',
    outputPath,
  ];
}

/// 一次编码没进度多久算卡死。
const Duration kTtsEncodeStallTimeout = Duration(seconds: 90);

/// 编一句（或静音素材）成 [outputPath]，返回它的帧。取消抛 [TtsRenderCancelled]；失败抛
/// `TtsRenderFailure('encode_failed')`，摘要先交给 [onFailure] 记日志。
Future<TtsSegment> encodeTtsSegment({
  required FfmpegBackend backend,
  required String inputPath,
  required String outputPath,
  required TtsChapterCodec codec,
  required TtsRenderCancelToken cancel,
  required void Function(String summary) onFailure,
  double gainDb = 0,
  int? fromMs,
  int? lengthMs,
}) async {
  cancel.throwIfCancelled();
  final File part = File('$outputPath.part');
  await part.parent.create(recursive: true);
  final Completer<void> cancelled = Completer<void>();
  cancel.onCancel(() {
    if (!cancelled.isCompleted) cancelled.complete();
  });
  final List<String> args = buildTtsSegmentEncodeArgs(
    inputPath: inputPath,
    outputPath: part.path,
    codec: codec,
    gainDb: gainDb,
    fromMs: fromMs,
    lengthMs: lengthMs,
  );
  try {
    final FfmpegRunResult result = switch (backend) {
      final FfmpegWatchedRunner watched => await watched.runWatched(
        args,
        FfmpegWatch(
          stallTimeout: kTtsEncodeStallTimeout,
          cancel: cancelled.future,
        ),
      ),
      // 不支持观察式运行的后端（测试替身 / 未知后端）。
      final FfmpegBackend plain => await plain.run(
        args,
        kTtsEncodeStallTimeout,
      ),
    };
    cancel.throwIfCancelled();
    final TtsSegment? segment = result.isSuccess
        ? await readTtsSegment(part.path, codec, as: outputPath)
        : null;
    if (segment == null) {
      onFailure(result.failureSummary);
      throw const TtsRenderFailure('encode_failed');
    }
    final File out = File(outputPath);
    if (await out.exists()) await out.delete();
    await part.rename(outputPath);
    return segment;
  } finally {
    if (await part.exists()) await part.delete();
  }
}

/// 读一个编好的句段文件；不在 / 读不出 / 不是这种编码返回 null。[as]：之后会改名成的路径。
Future<TtsSegment?> readTtsSegment(
  String path,
  TtsChapterCodec codec, {
  String? as,
}) async {
  if (!await File(path).exists()) return null;
  final Mp4AudioTrack track;
  try {
    track = await readMp4AudioTrack(path);
  } on FormatException {
    return null;
  }
  if (track.sampleRate != codec.sampleRate ||
      track.samplesPerFrame != codec.frame) {
    return null;
  }
  final int voiced =
      track.durationSamples - 2 * kTtsSegmentPadFrames * codec.frame;
  if (voiced <= 0) return null;
  return TtsSegment.audio(
    Mp4FrameRun.whole(as == null ? track : _trackAt(track, as)),
    durationMs: math.max(1, (voiced * 1000 / codec.sampleRate).round()),
  );
}

Mp4AudioTrack _trackAt(Mp4AudioTrack t, String path) => Mp4AudioTrack(
  path: path,
  sampleEntry: t.sampleEntry,
  sampleRate: t.sampleRate,
  samplesPerFrame: t.samplesPerFrame,
  primingSamples: t.primingSamples,
  durationSamples: t.durationSamples,
  offsets: t.offsets,
  sizes: t.sizes,
);

/// 静音素材的长度（帧由它反复取用）。
const int _kSilenceMs = 1000;

/// 这种编码的静音素材（[dir] 里只编一次）。
Future<Mp4AudioTrack> ttsSilenceTrack({
  required FfmpegBackend backend,
  required Directory dir,
  required TtsChapterCodec codec,
  required TtsRenderCancelToken cancel,
  required void Function(String summary) onFailure,
}) async {
  final String path = p.join(dir.path, 'silence_${codec.name}.m4a');
  final TtsSegment? existing = await readTtsSegment(path, codec);
  if (existing != null) return existing.run!.track;
  await dir.create(recursive: true);
  final File wav = File('$path.wav');
  await wav.writeAsBytes(
    buildTtsSilenceWav(
      ms: _kSilenceMs,
      sampleRate: codec.sampleRate,
      channels: 1,
    ),
    flush: true,
  );
  try {
    return (await encodeTtsSegment(
      backend: backend,
      inputPath: wav.path,
      outputPath: path,
      codec: codec,
      cancel: cancel,
      onFailure: onFailure,
    )).run!.track;
  } finally {
    await wav.delete();
  }
}

/// [frames] 帧静音：避开素材首尾几帧（编码器起步与收尾），中间的反复用。
List<Mp4FrameRun> ttsSilenceRuns(Mp4AudioTrack silence, int frames) {
  const int edge = 4;
  final int usable = silence.frameCount - 2 * edge;
  return <Mp4FrameRun>[
    for (int left = frames; left > 0; left -= usable)
      Mp4FrameRun(silence, edge, math.min(left, usable)),
  ];
}

/// 按 [layout] 把 [segments] 与静音拼成章文件。
Future<void> assembleTtsChapter({
  required String outputPath,
  required List<TtsSegment> segments,
  required TtsChapterSegments layout,
  required Mp4AudioTrack silence,
}) => writeMp4AudioFrames(
  outputPath: outputPath,
  runs: <Mp4FrameRun>[
    ...ttsSilenceRuns(silence, layout.gapFrames.first),
    for (int k = 0; k < segments.length; k++) ...<Mp4FrameRun>[
      if (segments[k].run case final Mp4FrameRun run)
        run
      else
        ...ttsSilenceRuns(silence, layout.sentenceFrames[k]),
      ...ttsSilenceRuns(silence, layout.gapFrames[k + 1]),
    ],
  ],
);

/// 一句的响度测量；全静音 / 太短测不出时 [lufs] 为 null。
typedef TtsLoudness = ({double? lufs, double? peakDb, int durationMs});

/// 量 [path] 的综合响度与真峰值。
Future<TtsLoudness> measureTtsLoudness({
  required FfmpegBackend backend,
  required String path,
  required int durationMs,
}) async {
  final FfmpegRunResult result = await backend.runQuery(<String>[
    '-hide_banner',
    '-nostats',
    '-i',
    path,
    '-vn',
    '-af',
    'ebur128=peak=true:framelog=verbose',
    '-f',
    'null',
    '-',
  ], kTtsEncodeStallTimeout);
  final MusicLoudnessMeasurement? m = result.isSuccess
      ? parseEbur128Summary(result.output)
      : null;
  return (
    lufs: m == null || m.integratedLufs <= -70 ? null : m.integratedLufs,
    peakDb: m?.truePeakDbtp,
    durationMs: durationMs,
  );
}

/// 一个声音的增益：把 [lines]（它的各句）按时长做能量平均，对齐
/// [kTtsLoudnessTargetLufs]。整个声音一个增益，句与句之间原来的轻重不动。一句都测不出为 null。
TtsVoiceGain? ttsVoiceGain(Iterable<TtsLoudness> lines) {
  double energy = 0;
  int ms = 0;
  for (final TtsLoudness l in lines) {
    final double? lufs = l.lufs;
    if (lufs == null) continue;
    energy += l.durationMs * math.pow(10, lufs / 10);
    ms += l.durationMs;
  }
  if (ms == 0) return null;
  final double loudness = 10 * math.log(energy / ms) / math.ln10;
  return TtsVoiceGain(
    gainDb: (kTtsLoudnessTargetLufs - loudness).clamp(
      -kTtsMaxGainDb,
      kTtsMaxGainDb,
    ),
    measuredMs: ms,
  );
}

/// 这一句实际用的增益：声音的增益，但不让峰值越过 [kTtsPeakCeilingDb]（只会压低，不用限幅
/// 器，波形不变形）。
double ttsSentenceGainDb(TtsVoiceGain? voice, TtsLoudness loudness) {
  if (voice == null) return 0;
  final double? peak = loudness.peakDb;
  return peak == null
      ? voice.gainDb
      : math.min(voice.gainDb, kTtsPeakCeilingDb - peak);
}
