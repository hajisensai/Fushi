import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_audiobook_export.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_build.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_segments.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/media/audio/mp4_audio_frames.dart';
import 'package:fushi_engine/media/audio/mp4_presentation_duration.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_silence.dart';
import 'package:path/path.dart' as p;

/// [hz] 方波、[rate] Hz 单声道 16-bit WAV。
Uint8List _tone(int ms, {int amplitude = 6000, int rate = 24000}) {
  final Uint8List bytes = buildTtsSilenceWav(
    ms: ms,
    sampleRate: rate,
    channels: 1,
  );
  final ByteData b = ByteData.sublistView(bytes);
  for (int i = 0; 44 + i * 2 + 1 < bytes.length; i++) {
    b.setInt16(
      44 + i * 2,
      (i ~/ 10).isEven ? amplitude : -amplitude,
      Endian.little,
    );
  }
  return bytes;
}

/// 假 ffmpeg：输出一个帧数与输入时长相称的 M4A，每帧字节带着输入文件的指纹；`ebur128`
/// 查询按 [loudness] 报。
class _FakeFfmpeg implements FfmpegBackend {
  final List<List<String>> encodes = <List<String>>[];

  /// 输入文件名 → (LUFS, 峰值 dBFS)。
  final Map<String, (double, double)> loudness = <String, (double, double)>{};

  FfmpegRunResult _ok(String output) =>
      FfmpegRunResult(returnCode: 0, output: output);

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async {
    encodes.add(args);
    final String input = args[args.indexOf('-i') + 1];
    final TtsChapterCodec codec = args.contains('libopus')
        ? TtsChapterCodec.opus
        : TtsChapterCodec.aac;
    final int cut = args.indexOf('-t');
    final double seconds = cut >= 0
        ? double.parse(args[cut + 1])
        : (await File(input).length() - 44) / 2 / 24000;
    final int content = (seconds * codec.sampleRate).round();
    final int frames = ((content + 2 * codec.frame) / codec.frame).ceil() + 1;
    final int mark = p
        .basename(input)
        .codeUnits
        .fold(0, (int a, int b) => a + b);
    final File raw = File('${args.last}.raw');
    await raw.writeAsBytes(List<int>.filled(frames * 4, mark & 0xFF));
    await writeMp4AudioFrames(
      outputPath: args.last,
      runs: <Mp4FrameRun>[
        Mp4FrameRun.whole(
          Mp4AudioTrack(
            path: raw.path,
            sampleEntry: Uint8List.fromList(<int>[
              0, 0, 0, 8, //
              ...(codec == TtsChapterCodec.opus ? 'Opus' : 'mp4a').codeUnits,
            ]),
            sampleRate: codec.sampleRate,
            samplesPerFrame: codec.frame,
            primingSamples: codec == TtsChapterCodec.opus ? 312 : 1024,
            durationSamples: 0,
            offsets: <int>[for (int i = 0; i < frames; i++) i * 4],
            sizes: List<int>.filled(frames, 4),
          ),
        ),
      ],
    );
    await raw.delete();
    return _ok('');
  }

  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) async {
    final (double i, double peak) =
        loudness[p.basename(args[args.indexOf('-i') + 1])] ?? (-19.0, -10.0);
    return _ok('Summary:\n    I:  $i LUFS\n    Peak:  $peak dBFS\n');
  }

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) =>
      throw UnimplementedError();
}

const List<int> _gaps = <int>[800, 600, 1500, 2000];

void main() {
  late Directory tmp;
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('tts_chapter_build');
  });
  tearDown(() => tmp.delete(recursive: true));

  Future<({String path, int durationMs})> voice(
    String name,
    int ms, {
    int amplitude = 6000,
  }) async {
    final File f = File(p.join(tmp.path, 'cache', '$name.audio'));
    await f.parent.create(recursive: true);
    await f.writeAsBytes(_tone(ms, amplitude: amplitude));
    return (path: f.path, durationMs: ms);
  }

  TtsChapterBuilder builder(
    FfmpegBackend backend,
    String work, {
    bool normalize = false,
  }) => TtsChapterBuilder(
    backend: backend,
    workDir: Directory(p.join(tmp.path, work)),
    normalize: normalize,
    cancel: TtsRenderCancelToken(),
  );

  Future<TtsChapterBuild> open(
    TtsChapterBuilder b,
    List<String> keys, {
    TtsStoredChapter? persisted,
    Set<String> regenerate = const <String>{},
    bool opus = false,
  }) => b.open(
    section: 1,
    keys: keys.toSet(),
    work: null,
    persisted: persisted,
    regenerate: regenerate,
    opus: opus,
    onFailure: fail,
  );

  /// 编出一章并当成库里现有的成品返回。
  Future<TtsStoredChapter> finish(
    TtsChapterBuild build,
    String out,
    List<String> keys, {
    List<int> gaps = _gaps,
    bool loudnorm = false,
  }) async {
    final ({List<int> durationsMs, TtsChapterSegments layout}) built =
        await build.assemble(
          outputPath: out,
          lines: <({String key, int? silenceMs})>[
            for (final String k in keys) (key: k, silenceMs: null),
          ],
          gapsMs: gaps,
        );
    return TtsStoredChapter(
      audioPath: out,
      manifestPath: '$out.json',
      // 过一遍编解码：库里读回来的就是这一份。
      manifest: TtsChapterManifest.decode(
        TtsChapterManifest(
          section: 1,
          keys: keys,
          durationsMs: built.durationsMs,
          pausePreset: 'standard',
          loudnorm: loudnorm,
          opus: build.codec == TtsChapterCodec.opus,
          gapsMs: gaps,
          segments: built.layout,
        ).encode(),
      )!,
    );
  }

  Future<TtsStoredChapter> firstChapter(_FakeFfmpeg ffmpeg) async {
    final TtsChapterBuild build = await open(builder(ffmpeg, 'w1'), <String>[
      'a',
      'b',
      'c',
    ]);
    await build.encodeVoiced(<String, ({String path, int durationMs})>{
      'a': await voice('a', 600),
      'b': await voice('b', 400),
      'c': await voice('c', 300),
    }, voiceOf: (_) => 'v');
    return finish(build, p.join(tmp.path, 'lib', 'tts_s0001.m4a'), <String>[
      'a',
      'b',
      'c',
    ]);
  }

  Future<List<int>> framesOf(TtsStoredChapter c, int k) async {
    final Mp4AudioTrack t = await readMp4AudioTrack(c.audioPath);
    final Uint8List bytes = await File(c.audioPath).readAsBytes();
    final TtsChapterSegments s = c.manifest.segments!;
    final int from = s.firstFrameOf(k);
    return <int>[
      for (int i = from; i < from + s.sentenceFrames[k]; i++)
        ...bytes.sublist(t.offsets[i], t.offsets[i] + t.sizes[i]),
    ];
  }

  test('改一句：只编这一句，其余句的帧原样保留、后面的时刻跟着移', () async {
    final _FakeFfmpeg ffmpeg = _FakeFfmpeg();
    final TtsStoredChapter old = await firstChapter(ffmpeg);
    ffmpeg.encodes.clear();

    final TtsChapterBuild build = await open(builder(ffmpeg, 'w2'), <String>[
      'a',
      'B',
      'c',
    ], persisted: old);
    expect(build.has('a') && build.has('c'), isTrue);
    expect(build.has('B'), isFalse);
    await build.encodeVoiced(<String, ({String path, int durationMs})>{
      'B': await voice('B', 1400),
    }, voiceOf: (_) => 'v');
    final TtsStoredChapter now = await finish(
      build,
      p.join(tmp.path, 'w2', 'tts_s0001.m4a'),
      <String>['a', 'B', 'c'],
    );
    // 新句 + 静音素材，没有别的编码。
    expect(
      ffmpeg.encodes.map(
        (List<String> a) => p.basename(a[a.indexOf('-i') + 1]),
      ),
      unorderedEquals(<String>['B.audio', 'silence_aac.m4a.wav']),
    );
    expect(await framesOf(now, 0), await framesOf(old, 0));
    expect(await framesOf(now, 2), await framesOf(old, 2));
    final List<int> before = old.manifest.startsMs!;
    final List<int> after = now.manifest.startsMs!;
    expect(after[1], before[1]);
    expect((after[2] - before[2] - 1000).abs(), lessThan(48));
  });

  test('只改停顿：一句都不编', () async {
    final _FakeFfmpeg ffmpeg = _FakeFfmpeg();
    final TtsStoredChapter old = await firstChapter(ffmpeg);
    ffmpeg.encodes.clear();
    final TtsStoredChapter now = await finish(
      await open(builder(ffmpeg, 'w2'), <String>[
        'a',
        'b',
        'c',
      ], persisted: old),
      p.join(tmp.path, 'w2', 'tts_s0001.m4a'),
      <String>['a', 'b', 'c'],
      gaps: const <int>[800, 2600, 1500, 2000],
    );
    expect(ffmpeg.encodes, hasLength(1), reason: '只有静音素材');
    expect(
      (now.manifest.startsMs![1] - old.manifest.startsMs![1] - 2000).abs(),
      lessThan(24),
    );
  });

  test('被点名重新生成的句子不沿用库里的旧声音', () async {
    final _FakeFfmpeg ffmpeg = _FakeFfmpeg();
    final TtsChapterBuild build = await open(
      builder(ffmpeg, 'w2'),
      <String>['a', 'b', 'c'],
      persisted: await firstChapter(ffmpeg),
      regenerate: <String>{'b'},
    );
    expect(build.has('a'), isTrue);
    expect(build.has('b'), isFalse);
    expect(build.legacyKeys, isEmpty);
  });

  test('续跑：这次任务编好的句段还在就不重编；拼完清掉', () async {
    final _FakeFfmpeg ffmpeg = _FakeFfmpeg();
    final TtsChapterBuild first = await open(builder(ffmpeg, 'w1'), <String>[
      'a',
      'b',
    ]);
    await first.encodeVoiced(<String, ({String path, int durationMs})>{
      'a': await voice('a', 600),
    }, voiceOf: (_) => 'v');
    final TtsChapterBuild again = await open(
      builder(ffmpeg, 'w1'),
      <String>['a', 'b'],
      regenerate: <String>{'a'},
    );
    expect(again.has('a'), isTrue);
    expect(again.has('b'), isFalse);
    await again.discardSegments();
    expect(
      (await open(builder(ffmpeg, 'w1'), <String>['a'])).has('a'),
      isFalse,
    );
  });

  test('现有成品是 Opus：任务选 AAC 也沿用 Opus，没变的句子不重编', () async {
    final _FakeFfmpeg ffmpeg = _FakeFfmpeg();
    final TtsChapterBuild build = await open(builder(ffmpeg, 'w1'), <String>[
      'a',
      'b',
    ], opus: true);
    await build.encodeVoiced(<String, ({String path, int durationMs})>{
      'a': await voice('a', 600),
      'b': await voice('b', 400),
    }, voiceOf: (_) => 'v');
    final TtsStoredChapter old = await finish(
      build,
      p.join(tmp.path, 'lib', 'o.m4a'),
      <String>['a', 'b'],
      gaps: const <int>[0, 300, 0],
    );
    final TtsChapterBuild next = await open(builder(ffmpeg, 'w2'), <String>[
      'a',
      'x',
    ], persisted: old);
    expect(next.codec, TtsChapterCodec.opus);
    expect(next.has('a'), isTrue);
  });

  test('旧章（没有句段）：按清单时间切，不加增益；被点名重新生成的不切', () async {
    final _FakeFfmpeg ffmpeg = _FakeFfmpeg();
    final TtsStoredChapter old = TtsStoredChapter(
      audioPath: p.join(tmp.path, 'old.m4a'),
      manifestPath: '',
      manifest: TtsChapterManifest(
        section: 1,
        keys: const <String>['a', 'b', 'c'],
        durationsMs: const <int>[600, 400, 300],
        pausePreset: 'standard',
        loudnorm: false,
        gapsMs: _gaps,
        timings: <CueTokenTiming?>[
          null,
          CueTokenTiming(tokens: <String>['b'], offsetsMs: <int>[30]),
          null,
        ],
      ),
    );
    final TtsChapterBuild build = await open(
      builder(ffmpeg, 'w'),
      <String>['a', 'b', 'x'],
      persisted: old,
      regenerate: <String>{'a'},
    );
    expect(build.legacyKeys, <String>{'b'});
    expect(build.timings.keys, <String>['b']);
    await build.cutLegacy(<String>['b']);
    expect(build.has('b'), isTrue);
    final List<String> args = ffmpeg.encodes.single;
    expect(args[args.indexOf('-ss') + 1], '2.000');
    expect(args[args.indexOf('-t') + 1], '0.400');
    expect(args.join(' '), isNot(contains('volume=')));
  });

  group('响度', () {
    test('一个声音一个增益：句间轻重不动，峰值不越线', () {
      final TtsVoiceGain gain = ttsVoiceGain(<TtsLoudness>[
        (lufs: -29.0, peakDb: -12.0, durationMs: 1000),
        (lufs: -29.0, peakDb: -20.0, durationMs: 3000),
        (lufs: null, peakDb: null, durationMs: 500),
      ])!;
      expect(gain.gainDb, closeTo(10, 0.001));
      expect(gain.measuredMs, 4000);
      expect(gain.stable, isFalse);
      expect(
        ttsSentenceGainDb(gain, (lufs: -40, peakDb: -20, durationMs: 1)),
        closeTo(10, 0.001),
      );
      expect(
        ttsSentenceGainDb(gain, (lufs: -10, peakDb: -5, durationMs: 1)),
        closeTo(2, 0.001),
      );
      expect(
        ttsVoiceGain(<TtsLoudness>[
          (lufs: -60, peakDb: -50, durationMs: 9),
        ])!.gainDb,
        kTtsMaxGainDb,
      );
      expect(
        ttsVoiceGain(<TtsLoudness>[(lufs: null, peakDb: null, durationMs: 9)]),
        isNull,
      );
    });

    test('改一句沿用这章记着的增益，不按新句单独对齐', () async {
      final _FakeFfmpeg ffmpeg = _FakeFfmpeg()
        ..loudness['a.audio'] = (-25, -15)
        ..loudness['b.audio'] = (-40, -30);
      final TtsChapterBuild build = await open(
        builder(ffmpeg, 'w1', normalize: true),
        <String>['a'],
      );
      await build.encodeVoiced(<String, ({String path, int durationMs})>{
        'a': await voice('a', 600),
      }, voiceOf: (_) => 'v');
      final TtsStoredChapter old = await finish(
        build,
        p.join(tmp.path, 'lib', 'g.m4a'),
        <String>['a'],
        gaps: const <int>[0, 0],
        loudnorm: true,
      );
      expect(old.manifest.segments!.voiceGains['v']!.gainDb, closeTo(6, 0.01));
      ffmpeg.encodes.clear();
      final TtsChapterBuild next = await open(
        builder(ffmpeg, 'w2', normalize: true),
        <String>['a', 'b'],
        persisted: old,
      );
      await next.encodeVoiced(<String, ({String path, int durationMs})>{
        'b': await voice('b', 600),
      }, voiceOf: (_) => 'v');
      expect(ffmpeg.encodes.single.join(' '), contains('volume=6.00dB'));

      // 别的章已经量稳了另一个增益：这章还留着旧句就跟旧句走，一句都不留才换成全书的。
      final TtsChapterManifest elsewhere = TtsChapterManifest(
        section: 2,
        keys: const <String>['z'],
        durationsMs: const <int>[20000],
        pausePreset: 'standard',
        loudnorm: true,
        gapsMs: const <int>[0, 0],
        segments: TtsChapterSegments(
          sampleRate: 44100,
          samplesPerFrame: 1024,
          primingSamples: 1024,
          sentenceFrames: const <int>[8],
          gapFrames: const <int>[0, 0],
          voiceGains: const <String, TtsVoiceGain>{
            'v': TtsVoiceGain(gainDb: 9, measuredMs: 20000),
          },
        ),
      );
      Future<String> encodedWith(String work, Set<String> regenerate) async {
        ffmpeg.encodes.clear();
        final TtsChapterBuild edited = await open(
          builder(ffmpeg, work, normalize: true)
            ..learnGains(<TtsChapterManifest>[elsewhere]),
          <String>['a', 'b'],
          persisted: old,
          regenerate: regenerate,
        );
        expect(edited.has('a'), regenerate.isEmpty);
        await edited.encodeVoiced(<String, ({String path, int durationMs})>{
          'b': await voice('b', 600),
        }, voiceOf: (_) => 'v');
        return ffmpeg.encodes.single.join(' ');
      }

      expect(
        await encodedWith('w3', const <String>{}),
        contains('volume=6.00dB'),
      );
      expect(
        await encodedWith('w4', const <String>{'a'}),
        contains('volume=9.00dB'),
      );
    });
  });

  test('清单：句段往返；句段坏了整份作废；旧清单照常读', () {
    const TtsChapterManifest whole = TtsChapterManifest(
      section: 1,
      keys: <String>['a'],
      durationsMs: <int>[100],
      pausePreset: 'standard',
      loudnorm: true,
      gapsMs: <int>[50, 50],
    );
    expect(whole.encode(), contains('"v":2'));
    expect(whole.startsMs, <int>[50]);
    const TtsChapterManifest split = TtsChapterManifest(
      section: 1,
      keys: <String>['a'],
      durationsMs: <int>[100],
      pausePreset: 'standard',
      loudnorm: true,
      gapsMs: <int>[50, 50],
      segments: TtsChapterSegments(
        sampleRate: 48000,
        samplesPerFrame: 960,
        primingSamples: 312,
        sentenceFrames: <int>[8],
        gapFrames: <int>[2, 1],
        voiceGains: <String, TtsVoiceGain>{
          'v': TtsVoiceGain(gainDb: -1.5, measuredMs: 20000),
        },
      ),
    );
    expect(split.encode(), contains('"v":3'));
    final TtsChapterManifest back = TtsChapterManifest.decode(
      split.withVerification(null).encode(),
    )!;
    expect(back.startsMs, <int>[60]);
    expect(back.fileDurationMs, 214);
    expect(back.segments!.voiceGains['v']!.stable, isTrue);
    expect(
      TtsChapterManifest.decode(
        split.encode().replaceFirst('"s":[8]', '"s":[]'),
      ),
      isNull,
    );
  });

  // 真 ffmpeg：只在显式给了 FUSHI_FFMPEG 时跑。
  final String? exe = Platform.environment['FUSHI_FFMPEG'];
  for (final bool opus in <bool>[false, true]) {
    test(
      'ffmpeg 冒烟（${opus ? 'Opus' : 'AAC'}）：换一句后每句的起点与 cue 一致、停顿处无声',
      () async {
        const FfmpegBackend backend = CliFfmpegBackend();
        final TtsChapterBuild first = await open(
          builder(backend, 'w1', normalize: true),
          <String>['a', 'b', 'c'],
          opus: opus,
        );
        await first.encodeVoiced(<String, ({String path, int durationMs})>{
          'a': await voice('a', 600),
          'b': await voice('b', 400),
          'c': await voice('c', 700),
        }, voiceOf: (_) => 'v');
        final TtsStoredChapter old = await finish(
          first,
          p.join(tmp.path, 'lib', 'x.m4a'),
          <String>['a', 'b', 'c'],
          loudnorm: true,
        );
        final TtsChapterBuild next = await open(
          builder(backend, 'w2', normalize: true),
          <String>['a', 'B', 'c'],
          persisted: old,
          opus: opus,
        );
        await next.encodeVoiced(<String, ({String path, int durationMs})>{
          'B': await voice('B', 1234),
        }, voiceOf: (_) => 'v');
        final TtsStoredChapter now = await finish(
          next,
          p.join(tmp.path, 'w2', 'x.m4a'),
          <String>['a', 'B', 'c'],
          loudnorm: true,
        );
        expect(now.manifest.durationsMs, <int>[600, 1234, 700]);

        Future<Int16List> decode(String path) async {
          final String wav = '$path.wav';
          final FfmpegRunResult r = await backend.run(<String>[
            '-y', '-i', path, '-ac', '1', '-ar', '48000', //
            '-c:a', 'pcm_s16le', '-bitexact', '-f', 'wav', wav,
          ], const Duration(seconds: 60));
          expect(r.isSuccess, isTrue, reason: r.failureSummary);
          final Uint8List bytes = await File(wav).readAsBytes();
          return Int16List.sublistView(
            bytes,
            44,
            bytes.length - bytes.length % 2,
          );
        }

        Int16List pcm = await decode(now.audioPath);
        int peak(int fromMs, int toMs) {
          int out = 0;
          for (int i = fromMs * 48; i < math.min(toMs * 48, pcm.length); i++) {
            out = math.max(out, pcm[i].abs());
          }
          return out;
        }

        final List<int> starts = now.manifest.startsMs!;
        final List<int> lengths = now.manifest.durationsMs;
        for (int k = 0; k < 3; k++) {
          final int end = starts[k] + lengths[k];
          final int next = k == 2 ? end + 1000 : starts[k + 1];
          expect(peak(starts[k] - 40, starts[k] - 10), lessThan(400));
          expect(peak(starts[k] + 5, starts[k] + 25), greaterThan(2000));
          expect(peak(end - 25, end - 5), greaterThan(2000));
          expect(peak(end + 15, next - 15), lessThan(400));
        }
        expect(starts[0], closeTo(800, 24));
        expect(starts[1] - starts[0] - 600, closeTo(600, 24));
        expect(starts[2] - starts[1] - 1234, closeTo(1500, 24));
        final int total = (await readMp4PresentationDurationMs(now.audioPath))!;
        expect(total, now.manifest.fileDurationMs);
        expect((pcm.length / 48 - total).abs(), lessThan(30));

        // M4B 导出：章文件不重编、直接相接。章数取多一点：误差会逐章累积（BUG-6437）。
        const int chapters = 12;
        final AudiobookJoinedAudio joined = (await joinAudiobookTracks(
          files: List<String>.filled(chapters, now.audioPath),
          outputPath: p.join(tmp.path, 'joined.m4a'),
        ))!;
        final File meta = File(p.join(tmp.path, 'meta.txt'));
        await meta.writeAsString(
          buildFfmetadata(
            title: 'b',
            artist: null,
            chapters: const <AudiobookExportChapter>[],
          ),
        );
        final String book = p.join(tmp.path, 'book.m4b');
        final FfmpegRunResult muxed = await backend.run(
          buildAudiobookExportArgs(
            listPath: '',
            joinedPath: joined.path,
            metadataPath: meta.path,
            cover: null,
            subtitlePath: null,
            muxer: opus ? 'mp4' : 'ipod',
            outputPath: book,
          ),
          const Duration(seconds: 60),
        );
        expect(muxed.isSuccess, isTrue, reason: muxed.failureSummary);
        pcm = await decode(book);
        for (int chapter = 0; chapter < chapters; chapter++) {
          final int start = joined.durationsMs
              .take(chapter)
              .fold(0, (int a, int b) => a + b);
          for (int k = 0; k < 3; k++) {
            final int at = start + starts[k];
            int onset = at - 300;
            while (onset < at + 300 && peak(onset, onset + 1) < 1500) {
              onset++;
            }
            expect(onset, closeTo(at, 5), reason: '第 $chapter 章第 $k 句');
          }
        }
      },
      skip: exe == null || exe.isEmpty ? 'FUSHI_FFMPEG not set' : false,
    );
  }
}
