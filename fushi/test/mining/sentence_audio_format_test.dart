// tests-for-changes: fushi/lib/src/creator/**
// tests-for-changes: fushi/lib/src/media/favorites/**
// tests-for-changes: fushi/lib/src/media/manga/reader/**
// tests-for-changes: fushi/lib/src/mining/**
// tests-for-changes: fushi/lib/src/pages/implementations/music/**
// tests-for-changes: fushi/lib/src/pages/implementations/reader_fushi/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show CompilationUnit, InterpolationString, SimpleStringLiteral;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/mining/sentence_audio_format.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart';

import '../helpers/dart_decl_ast.dart';

/// 拍板 KVaud-OVEf：句子音频可选 MP3（AnkiWeb 不播 AAC / M4A）。
///
/// [SentenceAudioFormat] 是「扩展名 ↔ 编码器」的唯一真相源：产出侧按它拼文件名，编码侧
/// 按输出扩展名选编码器。这里钉住三件事——格式表本身、所有句子音频参数构造都经
/// [sentenceAudioCodecArgs]（`.mp3` 一定是 LAME）、MP3 可用性按本进程 ffmpeg 实测且探不到
/// 就落回 AAC——外加一条源码守卫，让「字面量后缀 / 字面量 `-c:a aac`」写不回来。
void main() {
  group('SentenceAudioFormat', () {
    test('偏好值往返；未知 / 空值 = 出厂默认 AAC', () {
      for (final SentenceAudioFormat f in SentenceAudioFormat.values) {
        expect(SentenceAudioFormat.fromPref(f.prefValue), f);
      }
      expect(SentenceAudioFormat.fromPref(null), SentenceAudioFormat.aac);
      expect(SentenceAudioFormat.fromPref('ogg'), SentenceAudioFormat.aac);
    });

    test('扩展名：AAC 桌面/Android .aac、iOS .m4a；MP3 恒 .mp3', () {
      expect(SentenceAudioFormat.aac.extensionFor(isIOS: false), 'aac');
      expect(SentenceAudioFormat.aac.extensionFor(isIOS: true), 'm4a');
      expect(SentenceAudioFormat.mp3.extensionFor(isIOS: false), 'mp3');
      expect(SentenceAudioFormat.mp3.extensionFor(isIOS: true), 'mp3');
    });

    test('按输出路径认格式', () {
      expect(SentenceAudioFormat.ofPath('/t/a.MP3'), SentenceAudioFormat.mp3);
      expect(SentenceAudioFormat.ofPath('/t/a.aac'), SentenceAudioFormat.aac);
      expect(SentenceAudioFormat.ofPath('/t/a.m4a'), SentenceAudioFormat.aac);
      expect(SentenceAudioFormat.ofPath('/t/a.ogg'), isNull);
    });

    test('自同步容器：.aac / .mp3 可字节接续，.m4a 不行', () {
      expect(isSelfSynchronizingSentenceAudioExtension('aac'), isTrue);
      expect(isSelfSynchronizingSentenceAudioExtension('mp3'), isTrue);
      expect(isSelfSynchronizingSentenceAudioExtension('m4a'), isFalse);
    });
  });

  group('编码器随输出扩展名', () {
    test('sentenceAudioCodecArgs：.mp3 → libmp3lame，.aac/.m4a/未知 → aac', () {
      expect(
        sentenceAudioCodecArgs(
          outputPath: '/t/s.mp3',
          channels: 2,
          bitrate: '128k',
        ),
        <String>['-c:a', 'libmp3lame', '-ac', '2', '-b:a', '128k'],
      );
      for (final String path in <String>['/t/s.aac', '/t/s.m4a', '/t/s.bin']) {
        expect(
          sentenceAudioCodecArgs(outputPath: path, channels: 1, bitrate: '64k'),
          <String>['-c:a', 'aac', '-ac', '1', '-b:a', '64k'],
          reason: path,
        );
      }
    });

    test('句子音频裁剪参数：.mp3 输出用 LAME，.aac 输出参数与拍板前逐字节一致', () {
      final List<String> mp3 = buildFfmpegClipArgs(
        inputPath: '/in.mkv',
        startMs: 1000,
        endMs: 3000,
        outputPath: '/out/sentence.mp3',
      );
      expect(mp3, containsAllInOrder(<String>['-c:a', 'libmp3lame']));
      expect(mp3, isNot(contains('aac')));
      expect(mp3.last, '/out/sentence.mp3');

      final List<String> aac = buildFfmpegClipArgs(
        inputPath: '/in.mkv',
        startMs: 1000,
        endMs: 3000,
        outputPath: '/out/sentence.aac',
      );
      expect(aac.sublist(aac.length - 7), <String>[
        '-c:a',
        'aac',
        '-ac',
        '1',
        '-b:a',
        '64k',
        '/out/sentence.aac',
      ]);
    });

    test('中置声道仍下混成单声道（与格式无关）', () {
      final List<String> args = buildFfmpegClipArgs(
        inputPath: '/in.mkv',
        startMs: 0,
        endMs: 1000,
        outputPath: '/out/sentence.mp3',
        audioChannels: 2,
        frontCenterOnly: true,
      );
      final int ac = args.indexOf('-ac');
      expect(args[ac + 1], '1');
      expect(args[args.indexOf('-c:a') + 1], 'libmp3lame');
    });

    test('TTS 变速重编码：.mp3 输出用 LAME', () {
      final List<String>? args = buildFfmpegRetempoArgs(
        inputPath: '/in.wav',
        outputPath: '/out/word_x1.50.mp3',
        tempo: 1.5,
      );
      expect(args, isNotNull);
      expect(args![args.indexOf('-c:a') + 1], 'libmp3lame');
    });
  });

  group('MP3 可用性按本进程 ffmpeg 实测', () {
    const String encodersWithLame = '''
Encoders:
 V..... = Video
 A..... = Audio
 ------
 V....D libx264              libx264 H.264 / AVC / MPEG-4 AVC (codec h264)
 A....D aac                  AAC (Advanced Audio Coding)
 A....D libmp3lame           libmp3lame MP3 (MPEG audio layer 3) (codec mp3)
''';
    const String encodersWithoutLame = '''
Encoders:
 A..... = Audio
 ------
 A....D aac                  AAC (Advanced Audio Coding)
''';

    test('parseFfmpegEncoderNames 只取表行的名字，不把说明行当编码器', () {
      final Set<String> names = parseFfmpegEncoderNames(encodersWithLame);
      expect(names, containsAll(<String>['libx264', 'aac', 'libmp3lame']));
      expect(names, isNot(contains('=')));
      expect(names, isNot(contains('Video')));
    });

    test('有 libmp3lame：选 MP3 就生效 MP3', () async {
      final SentenceAudioEncoderSupport support = SentenceAudioEncoderSupport(
        backend: () => _QueryBackend(encodersWithLame),
      );
      expect(
        support.effective(SentenceAudioFormat.mp3),
        SentenceAudioFormat.aac,
        reason: '还没探明时只认 AAC，宁可这张卡是 AAC 也不能编码失败丢音',
      );
      await support.ensureProbed();
      expect(
        support.effective(SentenceAudioFormat.mp3),
        SentenceAudioFormat.mp3,
      );
      expect(
        support.effective(SentenceAudioFormat.aac),
        SentenceAudioFormat.aac,
      );
    });

    test('没有 libmp3lame（如不带 LAME 的系统 ffmpeg）：选 MP3 落回 AAC', () async {
      final SentenceAudioEncoderSupport support = SentenceAudioEncoderSupport(
        backend: () => _QueryBackend(encodersWithoutLame),
      );
      await support.ensureProbed();
      expect(support.available, <SentenceAudioFormat>{SentenceAudioFormat.aac});
      expect(
        support.effective(SentenceAudioFormat.mp3),
        SentenceAudioFormat.aac,
      );
    });

    test('探测失败（没有 ffmpeg）不进缓存，下次再探', () async {
      int calls = 0;
      bool fail = true;
      final SentenceAudioEncoderSupport support = SentenceAudioEncoderSupport(
        backend: () {
          calls++;
          if (fail) throw const ProcessException('ffmpeg', <String>[]);
          return _QueryBackend(encodersWithLame);
        },
      );
      await support.ensureProbed();
      expect(support.available, isNull);
      expect(
        support.effective(SentenceAudioFormat.mp3),
        SentenceAudioFormat.aac,
      );
      fail = false;
      await support.ensureProbed();
      expect(calls, 2);
      expect(
        support.effective(SentenceAudioFormat.mp3),
        SentenceAudioFormat.mp3,
      );
    });
  });

  group('源码守卫：句子音频的后缀与编码器只有一个出处', () {
    String read(String path) =>
        File(path).readAsStringSync().replaceAll('\r\n', '\n');

    test('制卡路径不写字面量句子音频后缀（一律取 audioFormat.extension）', () {
      // 按语法树取字符串字面量（含插值串的文本段），只看字面量的值：注释里提到的
      // 旧文件名不是 AST 节点，不算；不对 Dart 原文跑捕获正则（regex 账本守卫）。
      final RegExp literalSuffix = RegExp(
        r'(?:sentence|immersion_audio|immersion_audio_gain|immersion_audio_final|web_video_audio|galgame_audio|_audio|clip)\.(?:aac|m4a|mp3)$',
      );
      final List<String> offenders = <String>[];
      for (final String root in <String>[
        'lib/src/mining',
        'lib/src/media/favorites',
        'lib/src/media/manga/reader',
        'lib/src/pages/implementations/reader_fushi',
        'lib/src/pages/implementations/music',
        'lib/src/pages/implementations/web_video_fushi_page.dart',
        'lib/src/creator',
      ]) {
        final Iterable<File> files = FileSystemEntity.isFileSync(root)
            ? <File>[File(root)]
            : Directory(root)
                  .listSync(recursive: true)
                  .whereType<File>()
                  .where((File f) => f.path.endsWith('.dart'));
        for (final File f in files) {
          final CompilationUnit unit = DartSource.file(
            f.path.replaceAll(r'\', '/'),
          ).unit;
          final List<String> values = <String>[
            for (final SimpleStringLiteral s in nodesOf<SimpleStringLiteral>(
              unit,
            ))
              s.value,
            for (final InterpolationString s in nodesOf<InterpolationString>(
              unit,
            ))
              s.value,
          ];
          for (final String value in values) {
            if (literalSuffix.hasMatch(value)) {
              offenders.add('${f.path}: $value');
            }
          }
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            '句子音频文件名的扩展名必须来自 SentenceAudioFormat（compression.audioFormat '
            '/ prefs.miningAudioFormat），写死后缀会让 MP3 选项在这条路径上失效'
            '（拍板 KVaud-OVEf）。互联 host 的 `immersion_audio_host.aac` 是 wire 格式，'
            '不在此列。',
      );
    });

    test('句子音频参数构造里没有字面量 `-c:a aac`（一律经 sentenceAudioCodecArgs）', () {
      final RegExp literalAac = RegExp(r"'-c:a',\s*'aac'");
      for (final String path in <String>[
        '../packages/fushi_engine/lib/utils/misc/desktop_audio_clipper.dart',
        'lib/src/mining/galgame_audio_encode.dart',
      ]) {
        expect(
          literalAac.hasMatch(read(path)),
          isFalse,
          reason:
              '$path 写句子音频，编码器必须随输出扩展名（sentenceAudioCodecArgs），'
              '否则 `.mp3` 里会装 AAC（拍板 KVaud-OVEf）。',
        );
      }
    });
  });
}

/// 只回答 `-encoders` 查询的假后端。
class _QueryBackend implements FfmpegBackend {
  _QueryBackend(this.encoders);

  final String encoders;

  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) async =>
      FfmpegRunResult(returnCode: 0, output: encoders);

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) =>
      throw UnimplementedError();

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) =>
      throw UnimplementedError();
}
