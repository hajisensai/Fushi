import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audiobook_m4b_export_flow.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audiobook_export_audio_plan.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_audiobook_export.dart';
import 'package:fushi_engine/media/audio/mp4_presentation_duration.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:path/path.dart' as p;

/// M4B 导出的「拷贝 / 重新编码 / 做不到」判定、重新编码参数，以及导出管线在
/// 拒绝 / 失败 / 取消时不留半成品（BUG-6016 与提案 9：混合格式有声书导出）。

AudiobookAudioStreamParams _params(
  String codec, {
  String? qualifier,
  int rate = 44100,
  String layout = 'stereo',
  String? format = 'fltp',
}) => AudiobookAudioStreamParams(
  codec: codec,
  qualifier: qualifier,
  sampleRate: rate,
  channelLayout: layout,
  sampleFormat: format,
);

AudioCue _cue(int file, int start, int end, String href) => AudioCue()
  ..bookKey = 'b'
  ..chapterHref = href
  ..sentenceIndex = 0
  ..textFragmentId = ''
  ..text = 'line $file'
  ..startMs = start
  ..endMs = end
  ..audioFileIndex = file;

const String _demuxers =
    ' D   concat           Virtual concatenation script\n'
    ' D   ffmetadata       FFmpeg metadata in text\n'
    ' D   image2           image2 sequence\n'
    ' D   srt              SubRip subtitle\n';
const String _muxers =
    '  E  ipod             iPod H.264 MP4 (MPEG-4 Part 14)\n'
    '  E  mp4              MP4 (MPEG-4 Part 14)\n';
const String _encodersWithAac =
    ' A....D aac                  AAC (Advanced Audio Coding)\n'
    ' S..... mov_text             3GPP Timed Text subtitle\n';
const String _encodersWithoutAac =
    ' S..... mov_text             3GPP Timed Text subtitle\n';

String _probeOutput(String audioLine, {String duration = '00:00:01.50'}) =>
    "Input #0, mp3, from 'x':\n"
    '  Duration: $duration, start: 0.000000, bitrate: 98 kb/s\n'
    '  Stream #0:0: Audio: $audioLine\n';

/// 脚本化的 ffmpeg：查询按参数回固定表，`-i <file>` 回 [probes] 里那个文件的探测
/// 输出；工作命令先记下来，再按 [onRun] 决定结果（默认成功并在最后一个参数的
/// 路径写几个字节，模拟产物）。
class _ScriptedBackend implements FfmpegBackend {
  _ScriptedBackend({
    required this.probes,
    this.encoders = _encodersWithAac,
    this.onRun,
  });

  final Map<String, String> probes;
  final String encoders;
  final FfmpegRunResult? Function(List<String> args)? onRun;
  final List<List<String>> runs = <List<String>>[];

  /// 每次工作命令开始时 `.ffconcat` 清单的内容（命令跑完临时目录就删了）。
  final List<String> concatLists = <String>[];

  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) async {
    if (args.contains('-demuxers')) return _ok(_demuxers);
    if (args.contains('-muxers')) return _ok(_muxers);
    if (args.contains('-encoders')) return _ok(encoders);
    final int i = args.indexOf('-i');
    return FfmpegRunResult(returnCode: 1, output: probes[args[i + 1]] ?? '');
  }

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async {
    runs.add(args);
    final int list = args.indexOf('concat');
    if (list >= 0) {
      concatLists.add(
        await File(args[args.indexOf('-i', list) + 1]).readAsString(),
      );
    }
    final FfmpegRunResult? scripted = onRun?.call(args);
    if (scripted != null) return scripted;
    await File(args.last).writeAsBytes(<int>[1, 2, 3]);
    return _ok('');
  }

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) =>
      throw UnsupportedError('runProbe');

  static FfmpegRunResult _ok(String output) =>
      FfmpegRunResult(returnCode: 0, output: output);
}

void main() {
  test('AAC 兼容开关只对非 AAC 章节强制转码', () {
    AudiobookExportAudioPlan plan(String codec, bool compat) =>
        planAudiobookExportAudio(
          sources: <AudiobookAudioStreamParams>[_params(codec)],
          canEncodeAac: true,
          aacCompatibility: compat,
        );
    expect(plan('opus', false), isA<AudiobookExportCopy>());
    expect(plan('opus', true), isA<AudiobookExportReencode>());
    expect(plan('aac', true), isA<AudiobookExportCopy>());
  });
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ffmpeg -i 音频流参数解析', () {
    AudiobookAudioStreamParams parse(String line) =>
        parseFfmpegAudioStreamParams(
          '  Stream #0:0[0x1](und): Audio: $line\n',
        )!;

    test('AAC：档次取括号里的 LC / HE-AAC，编码标签不算', () {
      final AudiobookAudioStreamParams lc = parse(
        'aac (LC) (mp4a / 0x6134706D), 44100 Hz, stereo, fltp, 127 kb/s (default)',
      );
      expect(lc.codec, 'aac');
      expect(lc.qualifier, 'LC');
      expect(lc.sampleRate, 44100);
      expect(lc.channelLayout, 'stereo');
      expect(lc.sampleFormat, 'fltp');
      expect(
        parse(
          'aac (HE-AAC) (mp4a / 0x6134706D), 44100 Hz, stereo, fltp, 64 kb/s',
        ).qualifier,
        'HE-AAC',
      );
    });

    test('ALAC：位深注记留在采样格式里（16 bit 与 24 bit 不同）', () {
      final AudiobookAudioStreamParams a16 = parse(
        'alac (alac / 0x63616C61), 44100 Hz, stereo, s16p, 136 kb/s (default)',
      );
      final AudiobookAudioStreamParams a24 = parse(
        'alac (alac / 0x63616C61), 44100 Hz, stereo, s32p (24 bit), 850 kb/s',
      );
      expect(a16.qualifier, isNull);
      expect(a16.sampleFormat, 's16p');
      expect(a24.sampleFormat, 's32p (24 bit)');
    });

    test('MP3 / PCM / Opus / 未知布局 / 没有音频流', () {
      final AudiobookAudioStreamParams mp3 = parseFfmpegAudioStreamParams(
        '  Stream #0:0: Audio: mp3 (mp3float), 22050 Hz, mono, fltp, 32 kb/s\n',
      )!;
      expect(mp3.codec, 'mp3');
      expect(mp3.qualifier, 'mp3float');
      expect(mp3.isMono, isTrue);
      final AudiobookAudioStreamParams pcm = parse(
        'pcm_s16le ([1][0][0][0] / 0x0001), 44100 Hz, 2 channels, s16, 1411 kb/s',
      );
      expect(pcm.qualifier, isNull);
      expect(pcm.channelLayout, '2 channels');
      expect(pcm.isMono, isFalse);
      final AudiobookAudioStreamParams opus = parse(
        'opus, 48000 Hz, mono, fltp',
      );
      expect(opus.codec, 'opus');
      expect(opus.sampleFormat, 'fltp');
      expect(parse('vorbis, 44100 Hz, stereo, 112 kb/s').sampleFormat, isNull);
      expect(
        parseFfmpegAudioStreamParams(
          '  Stream #0:0: Video: mjpeg (Baseline), yuvj420p(pc), 600x600\n',
        ),
        isNull,
      );
    });
  });

  group('判定：拷贝 / 重新编码 / 做不到', () {
    test('参数全一致的 AAC / ALAC 拷贝进 ipod，MP3 拷贝进 mp4', () {
      final AudiobookExportAudioPlan aac = planAudiobookExportAudio(
        sources: <AudiobookAudioStreamParams>[
          _params('aac', qualifier: 'LC'),
          _params('aac', qualifier: 'LC'),
        ],
        canEncodeAac: false,
      );
      expect(aac, isA<AudiobookExportCopy>());
      expect((aac as AudiobookExportCopy).ipodCompatible, isTrue);
      final AudiobookExportAudioPlan mp3 = planAudiobookExportAudio(
        sources: <AudiobookAudioStreamParams>[
          _params('mp3', qualifier: 'mp3float', rate: 22050, layout: 'mono'),
          _params('mp3', qualifier: 'mp3float', rate: 22050, layout: 'mono'),
        ],
        canEncodeAac: true,
      );
      expect((mp3 as AudiobookExportCopy).ipodCompatible, isFalse);
    });

    test('BUG-6016：同编码 / 采样率 / 声道但位深不同的 ALAC 不能拷贝', () {
      final AudiobookExportAudioPlan plan = planAudiobookExportAudio(
        sources: <AudiobookAudioStreamParams>[
          _params('alac', format: 's16p'),
          _params('alac', format: 's32p (24 bit)'),
        ],
        canEncodeAac: true,
      );
      expect(plan, isA<AudiobookExportReencode>());
      expect((plan as AudiobookExportReencode).causes, <AudiobookReencodeCause>[
        const AudiobookReencodeCause(
          AudiobookReencodeReason.mixedSampleFormats,
          <String>['s16p', 's32p (24 bit)'],
        ),
      ]);
    });

    test('AAC 档次不同（LC / HE-AAC）不能拷贝', () {
      final AudiobookExportAudioPlan plan = planAudiobookExportAudio(
        sources: <AudiobookAudioStreamParams>[
          _params('aac', qualifier: 'LC'),
          _params('aac', qualifier: 'HE-AAC'),
        ],
        canEncodeAac: true,
      );
      expect(
        (plan as AudiobookExportReencode).causes.single.reason,
        AudiobookReencodeReason.mixedQualifiers,
      );
    });

    test('编码 / 采样率 / 声道混合：逐条列出原因，目标取自源文件', () {
      final AudiobookExportAudioPlan plan = planAudiobookExportAudio(
        sources: <AudiobookAudioStreamParams>[
          _params('mp3', qualifier: 'mp3float', rate: 22050, layout: 'mono'),
          _params('aac', qualifier: 'LC', rate: 44100, layout: 'stereo'),
          _params('mp3', qualifier: 'mp3float', rate: 22050, layout: 'mono'),
        ],
        canEncodeAac: true,
      );
      final AudiobookExportReencode reencode = plan as AudiobookExportReencode;
      expect(reencode.causes, <AudiobookReencodeCause>[
        const AudiobookReencodeCause(
          AudiobookReencodeReason.mixedCodecs,
          <String>['mp3', 'aac'],
        ),
        const AudiobookReencodeCause(
          AudiobookReencodeReason.mixedSampleRates,
          <String>['22050', '44100'],
        ),
        const AudiobookReencodeCause(
          AudiobookReencodeReason.mixedChannelLayouts,
          <String>['mono', 'stereo'],
        ),
      ]);
      // 有立体声源 → 立体声；不是制作页的单声道人声设置。
      expect(
        reencode.target,
        const AudiobookReencodeTarget(
          sampleRate: 44100,
          channels: 2,
          bitrateKbps: 128,
        ),
      );
    });

    test(
      'mp4 封装器标准收下的编码全部直接拷贝（FLAC / Opus / PCM / AC-3 …），只有 AAC / ALAC / AC-3 进 ipod',
      () {
        for (final String codec in kAudiobookM4bCopyCodecs) {
          final AudiobookExportAudioPlan plan = planAudiobookExportAudio(
            sources: <AudiobookAudioStreamParams>[
              _params(codec, rate: 48000),
              _params(codec, rate: 48000),
            ],
            canEncodeAac: false,
          );
          expect(plan, isA<AudiobookExportCopy>(), reason: codec);
          expect(
            (plan as AudiobookExportCopy).ipodCompatible,
            kAudiobookIpodCodecs.contains(codec),
            reason: codec,
          );
        }
        for (final String codec in <String>['flac', 'opus', 'pcm_s16le']) {
          expect(kAudiobookM4bCopyCodecs, contains(codec));
          expect(kAudiobookIpodCodecs, isNot(contains(codec)));
        }
        expect(
          kAudiobookIpodCodecs.difference(kAudiobookM4bCopyCodecs),
          isEmpty,
        );
      },
    );

    test(
      'mp4 封装器装不下（Vorbis 非标准 / TrueHD 实验 / WMA 无标签 / 16 kHz 以下 MP3）才重新编码',
      () {
        for (final String codec in <String>[
          'vorbis',
          'truehd',
          'wmav2',
          'ape',
        ]) {
          final AudiobookExportAudioPlan plan = planAudiobookExportAudio(
            sources: <AudiobookAudioStreamParams>[
              _params(codec, format: null),
              _params(codec, format: null),
            ],
            canEncodeAac: true,
          );
          expect(
            (plan as AudiobookExportReencode).causes,
            <AudiobookReencodeCause>[
              AudiobookReencodeCause(
                AudiobookReencodeReason.codecNotInM4b,
                <String>[codec],
              ),
            ],
            reason: codec,
          );
        }
        final AudiobookExportAudioPlan lowMp3 = planAudiobookExportAudio(
          sources: <AudiobookAudioStreamParams>[
            _params('mp3', qualifier: 'mp3float', rate: 8000, layout: 'mono'),
            _params('mp3', qualifier: 'mp3float', rate: 8000, layout: 'mono'),
          ],
          canEncodeAac: true,
        );
        expect(
          (lowMp3 as AudiobookExportReencode).causes,
          <AudiobookReencodeCause>[
            const AudiobookReencodeCause(
              AudiobookReencodeReason.codecNotInM4b,
              <String>['mp3 (8000 Hz)'],
            ),
          ],
        );
      },
    );

    test('要重新编码但 ffmpeg 没有 aac 编码器 → 做不到，列出缺的能力', () {
      final AudiobookExportAudioPlan plan = planAudiobookExportAudio(
        sources: <AudiobookAudioStreamParams>[
          _params('mp3', rate: 22050),
          _params('mp3', rate: 44100),
        ],
        canEncodeAac: false,
      );
      expect(plan, isA<AudiobookExportImpossible>());
      expect((plan as AudiobookExportImpossible).missing, <String>[
        kAudiobookAacEncoderCapability,
      ]);
    });

    test('没有文件是调用方错误', () {
      expect(
        () => planAudiobookExportAudio(
          sources: const <AudiobookAudioStreamParams>[],
          canEncodeAac: true,
        ),
        throwsArgumentError,
      );
    });
  });

  group('重新编码目标参数', () {
    AudiobookReencodeTarget target(List<AudiobookAudioStreamParams> s) =>
        AudiobookReencodeTarget.fromSources(s);

    test('全单声道低采样率：保持单声道与采样率', () {
      expect(
        target(<AudiobookAudioStreamParams>[
          _params('mp3', rate: 22050, layout: 'mono'),
          _params('mp3', rate: 16000, layout: 'mono'),
        ]),
        const AudiobookReencodeTarget(
          sampleRate: 22050,
          channels: 1,
          bitrateKbps: 64,
        ),
      );
    });

    test('采样率就近向上取标准值，最高 48 kHz；多声道下混成立体声', () {
      expect(
        target(<AudiobookAudioStreamParams>[
          _params('flac', rate: 96000, layout: '5.1(side)'),
        ]).sampleRate,
        48000,
      );
      expect(
        target(<AudiobookAudioStreamParams>[
          _params('flac', rate: 96000, layout: '5.1(side)'),
        ]).channels,
        2,
      );
      expect(
        target(<AudiobookAudioStreamParams>[
          _params('pcm_s16le', rate: 37800),
        ]).sampleRate,
        44100,
      );
    });

    test('重新编码参数：只取第一条音频流、丢源元数据，AAC 目标参数', () {
      expect(
        buildAudiobookReencodeArgs(
          inputPath: 'in.mp3',
          target: const AudiobookReencodeTarget(
            sampleRate: 48000,
            channels: 2,
            bitrateKbps: 128,
          ),
          outputPath: 'out.m4a',
        ),
        <String>[
          '-y',
          '-i',
          'in.mp3',
          '-map',
          '0:a:0',
          '-vn',
          '-sn',
          '-dn',
          '-map_metadata',
          '-1',
          '-map_chapters',
          '-1',
          '-ac',
          '2',
          '-ar',
          '48000',
          '-c:a',
          'aac',
          '-b:a',
          '128k',
          '-f',
          'mp4',
          'out.m4a',
        ],
      );
    });

    test('能力解析带上 aac 编码器（不进必需能力）', () {
      final AudiobookExportCapabilities without =
          AudiobookExportCapabilities.parse(
            demuxers: _demuxers,
            muxers: _muxers,
            encoders: _encodersWithoutAac,
          );
      expect(without.aacEncoder, isFalse);
      expect(without.missing, isEmpty);
      expect(
        AudiobookExportCapabilities.parse(
          demuxers: _demuxers,
          muxers: _muxers,
          encoders: _encodersWithAac,
        ).aacEncoder,
        isTrue,
      );
    });
  });

  group('重新编码确认文案', () {
    setUp(() => LocaleSettings.setLocale(AppLocale.en));

    test('逐条列出原因，带目标参数，说明更慢且有损', () {
      final String message = audiobookReencodeMessage(
        const AudiobookExportReencode(
          causes: <AudiobookReencodeCause>[
            AudiobookReencodeCause(
              AudiobookReencodeReason.mixedCodecs,
              <String>['mp3', 'aac'],
            ),
            AudiobookReencodeCause(
              AudiobookReencodeReason.mixedSampleRates,
              <String>['22050', '44100'],
            ),
          ],
          target: AudiobookReencodeTarget(
            sampleRate: 44100,
            channels: 2,
            bitrateKbps: 128,
          ),
        ),
      );
      expect(message, contains('• The files use different codecs: mp3, aac'));
      expect(
        message,
        contains('• The files use different sample rates: 22050 Hz, 44100 Hz'),
      );
      expect(message, contains('44100 Hz, stereo, 128 kbps'));
      expect(message, contains('lossy'));
      expect(
        audiobookReencodeTargetText(
          const AudiobookReencodeTarget(
            sampleRate: 22050,
            channels: 1,
            bitrateKbps: 64,
          ),
        ),
        '22050 Hz, mono, 64 kbps',
      );
      // 每种原因都有自己的文案（新增原因忘了接文案时这里会编译不过 / 红）。
      for (final AudiobookReencodeReason reason
          in AudiobookReencodeReason.values) {
        expect(
          audiobookReencodeCauseText(
            AudiobookReencodeCause(reason, const <String>['x']),
          ),
          contains('x'),
        );
      }
    });
  });

  group('导出管线（脚本化 ffmpeg）', () {
    late Directory tmp;
    late String out;
    const String mp3 = 'mp3 (mp3float), 22050 Hz, mono, fltp, 32 kb/s';
    const String aac =
        'aac (LC) (mp4a / 0x6134706D), 44100 Hz, stereo, fltp, 127 kb/s';

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('ab_export_plan');
      out = p.join(tmp.path, 'out', 'Invented Title.m4b');
    });
    tearDown(() => tmp.delete(recursive: true));

    AudiobookExportSource source(List<String> files) => AudiobookExportSource(
      title: 'Invented Title',
      author: 'Invented Author',
      coverPath: null,
      files: files,
      cues: <AudioCue>[
        for (int i = 0; i < files.length; i++) _cue(i, 100, 900, 'c$i.xhtml'),
      ],
      chapterTitleFor: (String href) => 'Chapter $href',
    );

    /// 输出目录里除了 [keep] 以外不能有任何东西（`.part`、`.export_*`）。
    Future<List<String>> leftovers({
      Set<String> keep = const <String>{},
    }) async {
      final Directory dir = Directory(p.dirname(out));
      if (!await dir.exists()) return <String>[];
      return <String>[
        await for (final FileSystemEntity e in dir.list())
          if (!keep.contains(p.basename(e.path))) p.basename(e.path),
      ];
    }

    test('参数一致：直接拷贝，不问、不重新编码', () async {
      final _ScriptedBackend backend = _ScriptedBackend(
        probes: <String, String>{
          'a.mp3': _probeOutput(mp3),
          'b.mp3': _probeOutput(mp3, duration: '00:00:02.00'),
        },
      );
      bool asked = false;
      final String? written = await exportAudiobookM4b(
        backend: backend,
        source: source(<String>['a.mp3', 'b.mp3']),
        outputPath: out,
        onProgress: (_) {},
        confirmReencode: (_) async => asked = true,
      );
      expect(written, out);
      expect(asked, isFalse);
      expect(backend.runs, hasLength(1));
      expect(backend.runs.single, containsAllInOrder(<String>['-c', 'copy']));
      // MP3 进通用 mp4 封装。
      expect(backend.runs.single, containsAllInOrder(<String>['-f', 'mp4']));
      expect(backend.concatLists.single, contains("file 'a.mp3'"));
      expect(await leftovers(keep: <String>{p.basename(out)}), isEmpty);
    });

    test('混合格式：先问；同意后逐个重新编码，再拷贝拼接中间文件进 ipod', () async {
      final _ScriptedBackend backend = _ScriptedBackend(
        probes: <String, String>{
          'a.mp3': _probeOutput(mp3),
          'b.aac': _probeOutput(aac, duration: '00:00:02.00'),
        },
      );
      AudiobookExportReencode? asked;
      final List<AudiobookExportProgress> progress =
          <AudiobookExportProgress>[];
      final String? written = await exportAudiobookM4b(
        backend: backend,
        source: source(<String>['a.mp3', 'b.aac']),
        outputPath: out,
        onProgress: progress.add,
        confirmReencode: (AudiobookExportReencode plan) async {
          // 确认框开着时最后一条进度是「等用户决定」，还没开始编码。
          expect(
            progress.last.phase,
            AudiobookExportPhase.awaitingConfirmation,
          );
          expect(backend.runs, isEmpty);
          asked = plan;
          return true;
        },
      );
      expect(written, out);
      expect(asked!.target.channels, 2);
      expect(asked!.target.sampleRate, 44100);
      expect(backend.runs, hasLength(3));
      expect(backend.runs[0].sublist(0, 3), <String>['-y', '-i', 'a.mp3']);
      expect(backend.runs[1].sublist(0, 3), <String>['-y', '-i', 'b.aac']);
      expect(backend.runs[0], containsAllInOrder(<String>['-c:a', 'aac']));
      final List<String> mux = backend.runs[2];
      expect(mux, containsAllInOrder(<String>['-c', 'copy', '-f', 'ipod']));
      // 拼接的是中间文件，不是源文件；时长按源文件（中间文件读不出 mvhd 时）。
      expect(backend.concatLists.single, isNot(contains("'a.mp3'")));
      expect(backend.concatLists.single, contains('audio_0000.m4a'));
      expect(backend.concatLists.single, contains('duration 1.500'));
      expect(
        progress.map((AudiobookExportProgress e) => e.phase).toSet(),
        <AudiobookExportPhase>{
          AudiobookExportPhase.preparing,
          AudiobookExportPhase.awaitingConfirmation,
          AudiobookExportPhase.reencoding,
          AudiobookExportPhase.packaging,
        },
      );
      expect(progress.last.fraction, closeTo(1, 1e-9));
      expect(await leftovers(keep: <String>{p.basename(out)}), isEmpty);
    });

    test('拒绝重新编码：返回 null，不跑任何工作命令，不写任何文件', () async {
      final _ScriptedBackend backend = _ScriptedBackend(
        probes: <String, String>{
          'a.mp3': _probeOutput(mp3),
          'b.aac': _probeOutput(aac),
        },
      );
      final String? written = await exportAudiobookM4b(
        backend: backend,
        source: source(<String>['a.mp3', 'b.aac']),
        outputPath: out,
        onProgress: (_) {},
        confirmReencode: (_) async => false,
      );
      expect(written, isNull);
      expect(backend.runs, isEmpty);
      expect(await leftovers(), isEmpty);
    });

    test('没有 aac 编码器：export_unsupported，不问', () async {
      final _ScriptedBackend backend = _ScriptedBackend(
        probes: <String, String>{
          'a.mp3': _probeOutput(mp3),
          'b.aac': _probeOutput(aac),
        },
        encoders: _encodersWithoutAac,
      );
      await expectLater(
        exportAudiobookM4b(
          backend: backend,
          source: source(<String>['a.mp3', 'b.aac']),
          outputPath: out,
          onProgress: (_) {},
          confirmReencode: (_) async => fail('must not ask'),
        ),
        throwsA(
          isA<AudiobookExportFailure>()
              .having(
                (AudiobookExportFailure f) => f.code,
                'code',
                'export_unsupported',
              )
              .having(
                (AudiobookExportFailure f) => f.message,
                'message',
                contains('aac encoder'),
              ),
        ),
      );
      expect(backend.runs, isEmpty);
    });

    test('第二个文件重新编码失败（如磁盘满）：export_failed 带文件名，旧输出不动、无残留', () async {
      await Directory(p.dirname(out)).create(recursive: true);
      await File(out).writeAsString('previous export');
      final _ScriptedBackend backend = _ScriptedBackend(
        probes: <String, String>{
          'a.mp3': _probeOutput(mp3),
          'b.aac': _probeOutput(aac),
        },
        onRun: (List<String> args) => args.contains('b.aac')
            ? const FfmpegRunResult(
                returnCode: 1,
                output: 'No space left on device',
              )
            : null,
      );
      await expectLater(
        exportAudiobookM4b(
          backend: backend,
          source: source(<String>['a.mp3', 'b.aac']),
          outputPath: out,
          onProgress: (_) {},
          confirmReencode: (_) async => true,
        ),
        throwsA(
          isA<AudiobookExportFailure>()
              .having(
                (AudiobookExportFailure f) => f.code,
                'code',
                'export_failed',
              )
              .having(
                (AudiobookExportFailure f) => f.message,
                'message',
                allOf(contains('b.aac'), contains('No space left')),
              ),
        ),
      );
      expect(await File(out).readAsString(), 'previous export');
      expect(await leftovers(keep: <String>{p.basename(out)}), isEmpty);
    });

    test('重新编码中途取消：抛 TtsRenderCancelled，不封装、无残留', () async {
      final TtsRenderCancelToken cancel = TtsRenderCancelToken();
      final _ScriptedBackend backend = _ScriptedBackend(
        probes: <String, String>{
          'a.mp3': _probeOutput(mp3),
          'b.aac': _probeOutput(aac),
        },
        onRun: (List<String> args) {
          // 观察式运行被取消时进程被强杀：退出码为 null。
          cancel.cancel();
          return const FfmpegRunResult(
            returnCode: null,
            output: 'ffmpeg cancelled',
          );
        },
      );
      await expectLater(
        exportAudiobookM4b(
          backend: backend,
          source: source(<String>['a.mp3', 'b.aac']),
          outputPath: out,
          onProgress: (_) {},
          confirmReencode: (_) async => true,
          cancel: cancel,
        ),
        throwsA(isA<TtsRenderCancelled>()),
      );
      expect(backend.runs, hasLength(1));
      expect(await leftovers(), isEmpty);
    });
  });

  // 真 ffmpeg 往返：FUSHI_FFMPEG_FULL 指向一个完整版 ffmpeg（有 ffmetadata / ipod /
  // mov_text / aac / alac / flac 编码器）。不设就跳过。
  final String? fullFfmpeg = Platform.environment['FUSHI_FFMPEG_FULL'];
  test(
    'ffmpeg 往返（FUSHI_FFMPEG_FULL）：16 / 24 bit ALAC + 48 kHz 单声道 FLAC → 重新编码成一个可解码的 M4B，章节 / 封面 / 字幕 / 元数据都在',
    () async {
      final _ExeBackend backend = _ExeBackend(fullFfmpeg!);
      final Directory tmp = await Directory.systemTemp.createTemp('ab_mixed');
      addTearDown(() => tmp.delete(recursive: true));
      Future<String> make(
        String name,
        List<String> encode,
        int ms,
        int rate,
        int channels,
      ) async {
        final String path = p.join(tmp.path, name);
        final FfmpegRunResult r = await backend.run(<String>[
          '-y',
          '-f',
          'lavfi',
          '-i',
          'sine=f=440:d=${ms / 1000}:r=$rate',
          '-ac',
          '$channels',
          ...encode,
          path,
        ], const Duration(seconds: 30));
        expect(r.isSuccess, isTrue, reason: r.failureSummary);
        return path;
      }

      final List<String> files = <String>[
        await make(
          'p1.m4a',
          <String>['-c:a', 'alac', '-sample_fmt', 's16p'],
          1500,
          44100,
          2,
        ),
        await make(
          'p2.m4a',
          <String>['-c:a', 'alac', '-sample_fmt', 's32p'],
          700,
          44100,
          2,
        ),
        await make('p3.flac', <String>['-c:a', 'flac'], 500, 48000, 1),
      ];
      final File cover = File(p.join(tmp.path, 'cover.png'));
      final FfmpegRunResult png = await backend.run(<String>[
        '-y',
        '-f',
        'lavfi',
        '-i',
        'color=c=red:s=32x32',
        '-frames:v',
        '1',
        cover.path,
      ], const Duration(seconds: 30));
      expect(png.isSuccess, isTrue, reason: png.failureSummary);

      final String out = p.join(tmp.path, 'out', 'Invented Book.m4b');
      AudiobookExportReencode? asked;
      final String? written = await exportAudiobookM4b(
        backend: backend,
        source: AudiobookExportSource(
          title: 'Invented Book',
          author: 'Invented Author',
          coverPath: cover.path,
          files: files,
          cues: <AudioCue>[
            _cue(0, 100, 900, 'c1.xhtml'),
            _cue(1, 100, 600, 'c2.xhtml'),
            _cue(2, 100, 400, 'c3.xhtml'),
          ],
          chapterTitleFor: (String href) => switch (href) {
            'c1.xhtml' => 'First Part',
            'c2.xhtml' => 'Second Part',
            'c3.xhtml' => 'Third Part',
            _ => null,
          },
        ),
        outputPath: out,
        onProgress: (_) {},
        confirmReencode: (AudiobookExportReencode plan) async {
          asked = plan;
          return true;
        },
      );
      expect(written, out);
      expect(
        asked!.causes.map((AudiobookReencodeCause c) => c.reason),
        containsAll(<AudiobookReencodeReason>[
          AudiobookReencodeReason.mixedCodecs,
          AudiobookReencodeReason.mixedSampleRates,
          AudiobookReencodeReason.mixedChannelLayouts,
        ]),
      );
      expect(
        asked!.target,
        const AudiobookReencodeTarget(
          sampleRate: 48000,
          channels: 2,
          bitrateKbps: 128,
        ),
      );
      final String info = (await backend.runQuery(<String>[
        '-hide_banner',
        '-i',
        out,
      ], const Duration(seconds: 20))).output;
      expect(info, contains('Audio: aac (LC)'));
      expect(info, contains('48000 Hz, stereo'));
      expect(info, contains('First Part'));
      expect(info, contains('Third Part'));
      expect(info, contains('(attached pic)'));
      expect(info, contains('Subtitle: mov_text'));
      expect(info, contains('Invented Author'));
      // 章节起点 = 前面文件在成品里真正占的时长 + 该章首句在文件内的起点（100 ms）。占的
      // 时长是整数个 AAC 帧：前导一帧 + 内容向上取整（BUG-6437）。
      double framed(int ms) => ((ms * 48 / 1024).ceil() + 1) * 1024 / 48;
      final RegExpMatch second = RegExp(
        r'Chapter #0:1: start (\d+\.\d+)',
      ).firstMatch(info)!;
      expect(
        double.parse(second.group(1)!) * 1000,
        closeTo(framed(1500) + 100, 2),
      );
      final RegExpMatch third = RegExp(
        r'Chapter #0:2: start (\d+\.\d+)',
      ).firstMatch(info)!;
      expect(
        double.parse(third.group(1)!) * 1000,
        closeTo(framed(1500) + framed(700) + 100, 2),
      );
      final int total = (await readMp4PresentationDurationMs(out))!;
      expect(
        total,
        closeTo(framed(1500) + framed(700) + framed(500) - 1024 / 48, 3),
      );
      // 整本解码无错（BUG-6016 的坏文件在这里会报 invalid zero block size 等）。
      final FfmpegRunResult decode = await backend.run(<String>[
        '-v',
        'error',
        '-i',
        out,
        '-map',
        '0:a',
        '-f',
        'null',
        '-',
      ], const Duration(seconds: 60));
      expect(decode.isSuccess, isTrue, reason: decode.failureSummary);
      expect(decode.output.trim(), isEmpty);
      expect(await Directory(p.dirname(out)).list().length, 1);
    },
    skip: fullFfmpeg == null || fullFfmpeg.isEmpty
        ? 'FUSHI_FFMPEG_FULL not set'
        : false,
  );

  // 「能拷贝」名单逐个实测：每种编码两个文件经真实导出管线拷贝成 M4B，确认没问、
  // 没重新编码、编码原样保留、整本解码无错。名单与 mp4 封装器的实际能力对不上
  // （封装器拒收 / 写出坏文件）就在这里红。
  test(
    'ffmpeg 往返（FUSHI_FFMPEG_FULL）：kAudiobookM4bCopyCodecs 里每种编码都能原样拷进可解码的 M4B',
    () async {
      final _ExeBackend backend = _ExeBackend(fullFfmpeg!);
      final Directory tmp = await Directory.systemTemp.createTemp('ab_copy');
      addTearDown(() => tmp.delete(recursive: true));
      const Map<String, (String, List<String>)> encodes =
          <String, (String, List<String>)>{
            'aac': ('m4a', <String>['-c:a', 'aac']),
            'alac': ('m4a', <String>['-c:a', 'alac']),
            'mp3': ('mp3', <String>['-c:a', 'libmp3lame']),
            'mp2': ('mp2', <String>['-c:a', 'mp2']),
            'ac3': ('ac3', <String>['-c:a', 'ac3']),
            'eac3': ('eac3', <String>['-c:a', 'eac3']),
            'dts': ('dts', <String>['-strict', '-2', '-c:a', 'dca']),
            'flac': ('flac', <String>['-c:a', 'flac']),
            'opus': ('opus', <String>['-c:a', 'libopus']),
            'pcm_s16le': ('wav', <String>['-c:a', 'pcm_s16le']),
            'pcm_s24le': ('wav', <String>['-c:a', 'pcm_s24le']),
            'pcm_f32le': ('wav', <String>['-c:a', 'pcm_f32le']),
          };
      for (final MapEntry<String, (String, List<String>)> e
          in encodes.entries) {
        expect(kAudiobookM4bCopyCodecs, contains(e.key));
        final List<String> files = <String>[];
        for (int i = 0; i < 2; i++) {
          final String path = p.join(tmp.path, '${e.key}_$i.${e.value.$1}');
          final FfmpegRunResult r = await backend.run(<String>[
            '-y',
            '-f',
            'lavfi',
            '-i',
            'sine=f=440:d=1:r=48000',
            '-ac',
            '2',
            ...e.value.$2,
            path,
          ], const Duration(seconds: 30));
          expect(r.isSuccess, isTrue, reason: '${e.key}: ${r.failureSummary}');
          files.add(path);
        }
        final String out = p.join(tmp.path, 'out_${e.key}', 'Book.m4b');
        final String? written = await exportAudiobookM4b(
          backend: backend,
          source: AudiobookExportSource(
            title: 'Book',
            author: null,
            coverPath: null,
            files: files,
            cues: <AudioCue>[
              _cue(0, 100, 900, 'c1.xhtml'),
              _cue(1, 100, 900, 'c2.xhtml'),
            ],
            chapterTitleFor: (String href) => href,
          ),
          outputPath: out,
          onProgress: (_) {},
          confirmReencode: (AudiobookExportReencode plan) async =>
              fail('${e.key} should be copied, asked: ${plan.causes}'),
        );
        expect(written, out, reason: e.key);
        final String info = (await backend.runQuery(<String>[
          '-hide_banner',
          '-i',
          out,
        ], const Duration(seconds: 20))).output;
        // MP2 进 MP4 用的对象类型与 MP3 共用（0x69），读回来报 mp3，解码器照样是
        // MPEG 音频解码器。
        final String expected = e.key == 'mp2' ? 'mp3' : e.key;
        expect(info, contains('Audio: $expected'), reason: e.key);
        final FfmpegRunResult decode = await backend.run(<String>[
          '-v',
          'error',
          '-i',
          out,
          '-map',
          '0:a',
          '-f',
          'null',
          '-',
        ], const Duration(seconds: 60));
        expect(
          decode.isSuccess,
          isTrue,
          reason: '${e.key}: ${decode.failureSummary}',
        );
        expect(decode.output.trim(), isEmpty, reason: e.key);
      }
    },
    skip: fullFfmpeg == null || fullFfmpeg.isEmpty
        ? 'FUSHI_FFMPEG_FULL not set'
        : false,
  );
}

/// 指定可执行文件的 ffmpeg 后端（普通运行，不观察进度）。
class _ExeBackend implements FfmpegBackend {
  const _ExeBackend(this.exe);

  final String exe;

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) =>
      runFfmpegProcess(exe, args, timeout);

  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) =>
      runFfmpegQueryProcess(exe, args, timeout);

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) =>
      throw UnsupportedError('runProbe');
}
