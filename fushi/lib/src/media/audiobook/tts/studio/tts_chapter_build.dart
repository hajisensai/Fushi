/// 编一章：能沿用的句段从现有成品里取，只编真正变了的句子，再拼成章文件。
///
/// 一句的来源按顺序找（[TtsChapterBuilder.open]）：
/// 1. 这次任务已经编好的句段（续跑）；
/// 2. 这一章现有的成品里同键的那几帧（不解码、不重编）；
/// 3. 旧章（整章一次编码、没有句段）：合成缓存里还有就用缓存，没有就按清单时间切出来编成
///    一段——只多一次有损编码，不重跑模型；
/// 4. 都没有才由制作流程合成，交给 [TtsChapterBuilder.encodeVoiced] 编码。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/media/audio/mp4_audio_frames.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_segments.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';

/// 工作目录里放句段的子目录（一章拼好就清掉那一章的）。
const String kTtsSegmentDirName = 'segments';

/// 同时编几句。编一句是几十毫秒的小进程，再多只是互相抢核。
int ttsSegmentEncodeParallel(int processors) => (processors ~/ 2).clamp(1, 6);

/// 旧章里的一句：在哪个文件的哪一段。
typedef TtsLegacyLine = ({String path, int startMs, int durationMs});

/// 一次制作的拼章器：静音素材、各声音的增益在章之间共用。
class TtsChapterBuilder {
  TtsChapterBuilder({
    required this.backend,
    required this.workDir,
    required this.normalize,
    required this.cancel,
    int? parallel,
  }) : _parallel =
           parallel ?? ttsSegmentEncodeParallel(Platform.numberOfProcessors);

  final FfmpegBackend backend;
  final Directory workDir;

  /// 做不做响度归一化。
  final bool normalize;
  final TtsRenderCancelToken cancel;
  final int _parallel;

  /// 量得够久、可以给别的章用的增益（声音身份摘要 → 增益）。
  final Map<String, TtsVoiceGain> _stable = <String, TtsVoiceGain>{};
  final Map<TtsChapterCodec, Mp4AudioTrack> _silence =
      <TtsChapterCodec, Mp4AudioTrack>{};

  Directory get _segmentDir =>
      Directory(p.join(workDir.path, kTtsSegmentDirName));

  /// 收下已有各章记着的增益：同一个声音在整本书里音量一致。
  void learnGains(Iterable<TtsChapterManifest> manifests) {
    for (final TtsChapterManifest m in manifests) {
      m.segments?.voiceGains.forEach(_learn);
    }
  }

  void _learn(String voice, TtsVoiceGain gain) {
    if (!gain.stable) return;
    final TtsVoiceGain? have = _stable[voice];
    if (have == null || gain.measuredMs > have.measuredMs) {
      _stable[voice] = gain;
    }
  }

  /// 打开一章。[work] / [persisted] = 任务工作目录 / 库里这一章现有的成品（可能过期，但里面
  /// 没变的句子仍可用）；[regenerate] = 被点名重新生成的句子的键，不取库里的旧声音。
  /// [opus] = 任务选的编码；现有成品有句段可用时沿用它的编码，否则没变的句子也得重编。
  Future<TtsChapterBuild> open({
    required int section,
    required Set<String> keys,
    required TtsStoredChapter? work,
    required TtsStoredChapter? persisted,
    required Set<String> regenerate,
    required bool opus,
    required void Function(String summary) onFailure,
  }) async {
    final List<({TtsStoredChapter chapter, Set<String> keys})> sources =
        <({TtsStoredChapter chapter, Set<String> keys})>[
          if (work != null) (chapter: work, keys: keys),
          if (persisted != null)
            (chapter: persisted, keys: keys.difference(regenerate)),
        ];
    TtsChapterCodec codec = TtsChapterCodec.of(opus: opus);
    for (final ({TtsStoredChapter chapter, Set<String> keys}) s in sources) {
      if (s.chapter.manifest.segments != null &&
          s.chapter.manifest.keys.any(s.keys.contains)) {
        codec = TtsChapterCodec.of(opus: s.chapter.manifest.opus);
        break;
      }
    }

    final Map<String, TtsSegment> segments = <String, TtsSegment>{};
    final Map<String, TtsLegacyLine> legacy = <String, TtsLegacyLine>{};
    final Map<String, CueTokenTiming> timings = <String, CueTokenTiming>{};
    final Map<String, TtsVoiceGain> gains = await _readChapterGains(section);
    for (final String key in keys) {
      final TtsSegment? done = await readTtsSegment(
        _segmentPath(key, codec),
        codec,
      );
      if (done != null) segments[key] = done;
    }
    for (final ({TtsStoredChapter chapter, Set<String> keys}) s in sources) {
      final TtsChapterManifest m = s.chapter.manifest;
      final TtsChapterSegments? layout = m.segments;
      // 只有同一档响度设置下编的句子才能混在一章里。
      if (m.loudnorm != normalize) continue;
      final List<int>? starts = m.startsMs;
      Mp4AudioTrack? track;
      if (layout != null && m.opus == (codec == TtsChapterCodec.opus)) {
        try {
          track = await readMp4AudioTrack(s.chapter.audioPath);
        } on FormatException {
          track = null;
        }
        layout.voiceGains.forEach(
          (String voice, TtsVoiceGain gain) =>
              gains.putIfAbsent(voice, () => gain),
        );
      }
      for (int k = 0; k < m.keys.length; k++) {
        final String key = m.keys[k];
        if (!s.keys.contains(key)) continue;
        if (m.timings?[k] case final CueTokenTiming timing) {
          timings.putIfAbsent(key, () => timing);
        }
        if (segments.containsKey(key)) continue;
        final TtsSegment? segment = track == null
            ? null
            : ttsSegmentFromChapter(
                track: track,
                layout: layout!,
                k: k,
                durationMs: m.durationsMs[k],
              );
        if (segment != null) {
          segments[key] = segment;
        } else if (starts != null) {
          legacy.putIfAbsent(
            key,
            () => (
              path: s.chapter.audioPath,
              startMs: starts[k],
              durationMs: m.durationsMs[k],
            ),
          );
        }
      }
    }
    legacy.removeWhere((String key, _) => segments.containsKey(key));
    return TtsChapterBuild._(
      builder: this,
      section: section,
      codec: codec,
      segments: segments,
      legacy: legacy,
      timings: timings,
      gains: gains,
      onFailure: onFailure,
    );
  }

  String _segmentPath(String key, TtsChapterCodec codec) =>
      p.join(_segmentDir.path, '$key.${codec.name}.m4a');

  File _gainsFile(int section) =>
      File(p.join(_segmentDir.path, 'gains_$section.json'));

  Future<Map<String, TtsVoiceGain>> _readChapterGains(int section) async {
    final File file = _gainsFile(section);
    if (!await file.exists()) return <String, TtsVoiceGain>{};
    try {
      final Object? raw = jsonDecode(await file.readAsString());
      return <String, TtsVoiceGain>{
        if (raw is Map)
          for (final MapEntry<Object?, Object?> e in raw.entries)
            if ((e.key, TtsVoiceGain.fromJson(e.value)) case (
              final String key,
              final TtsVoiceGain gain,
            ))
              key: gain,
      };
    } on FormatException {
      return <String, TtsVoiceGain>{};
    }
  }

  /// 并发跑 [items]，第一个失败就停止派新的、等在途的结束后抛出。
  Future<void> _pool<T>(
    Iterable<T> items,
    Future<void> Function(T item) run,
  ) async {
    final Iterator<T> queue = items.iterator;
    Object? error;
    StackTrace? stack;
    Future<void> worker() async {
      while (error == null && queue.moveNext()) {
        try {
          await run(queue.current);
        } catch (e, s) {
          error ??= e;
          stack ??= s;
        }
      }
    }

    await Future.wait(<Future<void>>[
      for (int i = 0; i < math.max(1, _parallel); i++) worker(),
    ]);
    if (error != null) Error.throwWithStackTrace(error!, stack!);
  }
}

/// 正在编的一章。
class TtsChapterBuild {
  TtsChapterBuild._({
    required TtsChapterBuilder builder,
    required this.section,
    required this.codec,
    required Map<String, TtsSegment> segments,
    required Map<String, TtsLegacyLine> legacy,
    required this.timings,
    required Map<String, TtsVoiceGain> gains,
    required void Function(String summary) onFailure,
  }) : _builder = builder,
       _segments = segments,
       _legacy = legacy,
       _gains = gains,
       _onFailure = onFailure;

  final TtsChapterBuilder _builder;
  final int section;
  final TtsChapterCodec codec;
  final Map<String, TtsSegment> _segments;
  final Map<String, TtsLegacyLine> _legacy;
  final Map<String, TtsVoiceGain> _gains;
  final void Function(String summary) _onFailure;

  /// 沿用的句子原来的逐字时间（键 → 时间）。
  final Map<String, CueTokenTiming> timings;

  /// 这句已经有编好的帧，不用合成。
  bool has(String key) => _segments.containsKey(key);

  /// 旧章里切得出来的句子（没有句段、要现编）。
  Set<String> get legacyKeys => _legacy.keys.toSet();

  /// 把 [keys]（[legacyKeys] 的子集）从旧章里切出来编成句段。旧章已经归一化过，不再加增益。
  Future<void> cutLegacy(Iterable<String> keys) =>
      _builder._pool(keys, (String key) async {
        final TtsLegacyLine line = _legacy[key]!;
        _segments[key] = await _encode(
          key,
          line.path,
          fromMs: line.startMs,
          lengthMs: line.durationMs,
        );
      });

  /// 给合成好的句子编码。[audio] = 键 → 音频文件；[voiceOf] = 键 → 声音身份摘要（也会拿
  /// 沿用的句子的键来问）。
  Future<void> encodeVoiced(
    Map<String, ({String path, int durationMs})> audio, {
    required String Function(String key) voiceOf,
  }) async {
    final Map<String, TtsLoudness> loudness = <String, TtsLoudness>{};
    if (_builder.normalize) {
      await _builder._pool(audio.entries, (
        MapEntry<String, ({String path, int durationMs})> e,
      ) async {
        _builder.cancel.throwIfCancelled();
        loudness[e.key] = await measureTtsLoudness(
          backend: _builder.backend,
          path: e.value.path,
          durationMs: e.value.durationMs,
        );
      });
      await _settleGains(loudness, voiceOf);
    }
    await _builder._pool(audio.entries, (
      MapEntry<String, ({String path, int durationMs})> e,
    ) async {
      final TtsLoudness? measured = loudness[e.key];
      _segments[e.key] = await _encode(
        e.key,
        e.value.path,
        gainDb: measured == null
            ? 0
            : ttsSentenceGainDb(_gains[voiceOf(e.key)], measured),
      );
    });
  }

  /// 定下这章要用的各声音增益：这章还沿用着该声音的旧帧 → 那些帧当时用的；否则全书已经量稳
  /// 的 → 这章记着的 → 用这次的句子现算。同一章同一个声音只有一个增益，新旧句之间没有音量台阶。
  Future<void> _settleGains(
    Map<String, TtsLoudness> loudness,
    String Function(String key) voiceOf,
  ) async {
    final Map<String, List<TtsLoudness>> byVoice =
        <String, List<TtsLoudness>>{};
    loudness.forEach((String key, TtsLoudness l) {
      byVoice.putIfAbsent(voiceOf(key), () => <TtsLoudness>[]).add(l);
    });
    final Set<String> keptVoices = <String>{
      for (final String key in _segments.keys) voiceOf(key),
    };
    byVoice.forEach((String voice, List<TtsLoudness> lines) {
      final TtsVoiceGain? kept = keptVoices.contains(voice)
          ? _gains[voice]
          : null;
      final TtsVoiceGain? gain =
          kept ??
          _builder._stable[voice] ??
          _gains[voice] ??
          ttsVoiceGain(lines);
      if (gain == null) return;
      _gains[voice] = gain;
      _builder._learn(voice, gain);
    });
    // 编到一半被打断后续跑，剩下的句子要用同一个增益。
    final File file = _builder._gainsFile(section);
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode(<String, Object?>{
        for (final MapEntry<String, TtsVoiceGain> e in _gains.entries)
          e.key: e.value.toJson(),
      }),
      flush: true,
    );
  }

  Future<TtsSegment> _encode(
    String key,
    String inputPath, {
    double gainDb = 0,
    int? fromMs,
    int? lengthMs,
  }) => encodeTtsSegment(
    backend: _builder.backend,
    inputPath: inputPath,
    outputPath: _builder._segmentPath(key, codec),
    codec: codec,
    cancel: _builder.cancel,
    onFailure: _onFailure,
    gainDb: gainDb,
    fromMs: fromMs,
    lengthMs: lengthMs,
  );

  /// 拼成 [outputPath]。[lines] 按句序：键，以及没有声音的句子（占位 / 纯标点）放多久静音。
  Future<({List<int> durationsMs, TtsChapterSegments layout})> assemble({
    required String outputPath,
    required List<({String key, int? silenceMs})> lines,
    required List<int> gapsMs,
  }) async {
    final Mp4AudioTrack silence = _builder._silence[codec] ??=
        await ttsSilenceTrack(
          backend: _builder.backend,
          dir: _builder._segmentDir,
          codec: codec,
          cancel: _builder.cancel,
          onFailure: _onFailure,
        );
    final List<TtsSegment> segments = <TtsSegment>[
      for (final ({String key, int? silenceMs}) line in lines)
        if (line.silenceMs case final int ms)
          TtsSegment.silence(durationMs: ms)
        else
          _segments[line.key]!,
    ];
    final TtsChapterSegments layout = planTtsChapterLayout(
      codec: codec,
      primingSamples: silence.primingSamples,
      segments: segments,
      gapsMs: gapsMs,
      voiceGains: _gains,
    );
    await assembleTtsChapter(
      outputPath: outputPath,
      segments: segments,
      layout: layout,
      silence: silence,
    );
    return (
      durationsMs: <int>[for (final TtsSegment s in segments) s.durationMs],
      layout: layout,
    );
  }

  /// 章文件与清单都写好之后清掉这章的句段文件。
  Future<void> discardSegments() async {
    for (final String key in _segments.keys) {
      final File file = File(_builder._segmentPath(key, codec));
      if (await file.exists()) await file.delete();
    }
    final File gains = _builder._gainsFile(section);
    if (await gains.exists()) await gains.delete();
  }
}
