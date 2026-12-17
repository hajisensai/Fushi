import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:fushi_engine/mining/sentence_audio_format.dart'
    show SentenceAudioFormat;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart' as ffmpeg;
import 'package:fushi_engine/media/video/ffmpeg_watched_run.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart';

void main() {
  // BUG-2496：ffmpeg 产出的封面现在经 publishStagedCoverFile 发布，发布内含写后
  // 驱逐（PaintingBinding.imageCache），纯 test() 没有 binding 会抛。
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<bool> ffmpegAvailable() async {
    try {
      final ProcessResult result = await Process.run(
        resolveFfmpegExecutable(),
        <String>['-version'],
      );
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  group('buildFfmpegClipArgs', () {
    test('formats seek/duration in seconds and orders flags', () {
      final List<String> args = buildFfmpegClipArgs(
        inputPath: '/a/in.m4b',
        startMs: 1000,
        endMs: 2500,
        outputPath: '/a/out.aac',
      );
      expect(args, <String>[
        '-y',
        '-ss',
        '1.000',
        '-t',
        '1.500',
        '-i',
        '/a/in.m4b',
        '-vn',
        // BUG-2011：源整本/整集的章节表不能跟进句子音频，否则 mp4 系容器（iOS 的
        // `.m4a`）的 mvhd.duration 会被章节轨拉满成整集时长。
        '-map_chapters',
        '-1',
        '-c:a',
        'aac',
        // TODO-646 近无损压缩：单声道 64k AAC。
        '-ac',
        '1',
        '-b:a',
        '64k',
        '/a/out.aac',
      ]);
    });

    test('TODO-646: mono 64k AAC for near-lossless sentence audio', () {
      final List<String> args = buildFfmpegClipArgs(
        inputPath: '/a/in.m4b',
        startMs: 0,
        endMs: 1000,
        outputPath: '/a/out.aac',
      );
      // 单声道下混 + 64k 比特率（人声短片段听感近透明、省一半以上体积）。
      final int acIndex = args.indexOf('-ac');
      expect(acIndex, greaterThanOrEqualTo(0));
      expect(args[acIndex + 1], '1');
      final int brIndex = args.indexOf('-b:a');
      expect(brIndex, greaterThanOrEqualTo(0));
      expect(args[brIndex + 1], '64k');
      // 比特率/声道必须在编码器之后（对输出流生效，而非输入）。
      expect(args.indexOf('-c:a') < acIndex, isTrue);
      expect(args.indexOf('-c:a') < brIndex, isTrue);
    });

    test('TODO-757 high-fidelity profile: stereo 128k AAC', () {
      final List<String> args = buildFfmpegClipArgs(
        inputPath: '/a/in.m4b',
        startMs: 0,
        endMs: 1000,
        outputPath: '/a/out.aac',
        // 高保真档（关闭压缩时）由调用点传入。
        audioChannels: 2,
        audioBitrate: '128k',
      );
      final int acIndex = args.indexOf('-ac');
      expect(acIndex, greaterThanOrEqualTo(0));
      expect(args[acIndex + 1], '2');
      final int brIndex = args.indexOf('-b:a');
      expect(brIndex, greaterThanOrEqualTo(0));
      expect(args[brIndex + 1], '128k');
      // 编码器仍在前（对输出流生效）。
      expect(args.indexOf('-c:a') < acIndex, isTrue);
      expect(args.indexOf('-c:a') < brIndex, isTrue);
    });

    test('TODO-757 defaults stay on the compressed profile (mono 64k)', () {
      // 不传 audioChannels/audioBitrate 时必须等价于压缩档（= 现状）。
      final List<String> args = buildFfmpegClipArgs(
        inputPath: '/a/in.m4b',
        startMs: 0,
        endMs: 1000,
        outputPath: '/a/out.aac',
      );
      expect(args[args.indexOf('-ac') + 1], '1');
      expect(args[args.indexOf('-b:a') + 1], '64k');
    });

    test('no -map when audioStreamIndex is null (default audio selection)', () {
      final List<String> args = buildFfmpegClipArgs(
        inputPath: '/a/in.mkv',
        startMs: 0,
        endMs: 1000,
        outputPath: '/a/out.aac',
        audioStreamIndex: null,
      );
      expect(args.contains('-map'), isFalse);
    });

    test('no -map when audioStreamIndex is negative', () {
      final List<String> args = buildFfmpegClipArgs(
        inputPath: '/a/in.mkv',
        startMs: 0,
        endMs: 1000,
        outputPath: '/a/out.aac',
        audioStreamIndex: -1,
      );
      expect(args.contains('-map'), isFalse);
    });

    test('maps 0:a:<idx> for the selected audio track', () {
      final List<String> args = buildFfmpegClipArgs(
        inputPath: '/a/in.mkv',
        startMs: 1000,
        endMs: 2500,
        outputPath: '/a/out.aac',
        audioStreamIndex: 1,
      );
      expect(args, <String>[
        '-y',
        '-ss',
        '1.000',
        '-t',
        '1.500',
        '-i',
        '/a/in.mkv',
        '-vn',
        '-map_chapters',
        '-1',
        '-map',
        // 尾随 '?'：越界时降级回退默认轨而非硬失败（BUG-345）。
        '0:a:1?',
        '-c:a',
        'aac',
        // TODO-646 近无损压缩：单声道 64k AAC。
        '-ac',
        '1',
        '-b:a',
        '64k',
        '/a/out.aac',
      ]);
    });

    test('always drops the source chapters (BUG-2011)', () {
      // 桌面/Android 的句子音频落 `.aac`（裸 ADTS，无容器，本就不受影响），但
      // **iOS 走 `.m4a`**（SentenceAudioFormat.extensionFor）——那条链路上不丢章节，
      // mp4 muxer 会建一条与源最后一个章节等长的 chapter text track，把
      // mvhd.duration 拉满：一段 3 秒的句子音频，容器头写着整集的 21 分钟。
      // 实测 `.aac` 加与不加这两个参数产出的字节数完全一致，所以无条件给，
      // 不按扩展名分支。
      for (final String out in <String>['/a/out.aac', '/a/out.m4a']) {
        final List<String> args = buildFfmpegClipArgs(
          inputPath: '/a/in.m4b',
          startMs: 0,
          endMs: 3000,
          outputPath: out,
        );
        expect(args, containsAllInOrder(<String>['-map_chapters', '-1']));
      }
    });

    test('audio map always carries the optional "?" suffix', () {
      final List<String> args = buildFfmpegClipArgs(
        inputPath: '/a/in.mkv',
        startMs: 0,
        endMs: 1000,
        outputPath: '/a/out.aac',
        audioStreamIndex: 2,
      );
      expect(args, contains('0:a:2?'));
      expect(args, isNot(contains('0:a:2')));
    });

    test('drops the audio map when index is out of the known stream count', () {
      final List<String> args = buildFfmpegClipArgs(
        inputPath: '/a/in.mkv',
        startMs: 0,
        endMs: 1000,
        outputPath: '/a/out.aac',
        audioStreamIndex: 3,
        audioStreamCount: 2,
      );
      expect(args.contains('-map'), isFalse);
      expect(args.any((String a) => a.startsWith('0:a:')), isFalse);
    });
  });

  // 有声书倍速制卡：句子音频按播放倍速变速不变调（`-af atempo`）。
  group('buildFfmpegAtempoFilter', () {
    test('null / 1.0 / 浮点噪声 / 非法值 → 不加滤镜（现状逐字节不变）', () {
      expect(buildFfmpegAtempoFilter(null), isNull);
      expect(buildFfmpegAtempoFilter(1.0), isNull);
      expect(
        buildFfmpegAtempoFilter(1.0004),
        isNull,
        reason: '播放器回报的 1.0 附近浮点噪声不是用户选择',
      );
      expect(buildFfmpegAtempoFilter(0.0), isNull);
      expect(buildFfmpegAtempoFilter(-1.5), isNull);
      expect(buildFfmpegAtempoFilter(double.nan), isNull);
      expect(buildFfmpegAtempoFilter(double.infinity), isNull);
    });

    test('单段：常用倍速三位小数', () {
      expect(buildFfmpegAtempoFilter(1.5), 'atempo=1.500');
      expect(buildFfmpegAtempoFilter(0.75), 'atempo=0.750');
      expect(buildFfmpegAtempoFilter(2.0), 'atempo=2.000');
      expect(
        buildFfmpegAtempoFilter(0.5),
        'atempo=0.500',
        reason: '0.5 是单段下限，不该被拆',
      );
    });

    test('越过单段 [0.5, 100] 范围时链式拆分', () {
      expect(buildFfmpegAtempoFilter(0.25), 'atempo=0.500,atempo=0.500');
      expect(buildFfmpegAtempoFilter(0.4), 'atempo=0.500,atempo=0.800');
      expect(buildFfmpegAtempoFilter(150.0), 'atempo=100.000,atempo=1.500');
    });
  });

  // 反馈 d7mXlstcv9（#3405）：制卡句子音频跟随播放音量，片段整体增益走 `-af volume=…dB`。
  group('buildFfmpegVolumeFilter / gainDb', () {
    test('增益写成两位小数的 dB；null / 非有限 / ≈0 不加滤镜', () {
      expect(buildFfmpegVolumeFilter(-7.5), 'volume=-7.50dB');
      expect(buildFfmpegVolumeFilter(3.456), 'volume=3.46dB');
      expect(buildFfmpegVolumeFilter(null), isNull);
      expect(buildFfmpegVolumeFilter(0), isNull);
      expect(buildFfmpegVolumeFilter(0.001), isNull);
      expect(buildFfmpegVolumeFilter(double.nan), isNull);
      expect(buildFfmpegVolumeFilter(double.negativeInfinity), isNull);
    });

    test('滤镜链：中置声道 → 变速 → 增益', () {
      expect(
        buildFfmpegSentenceAudioFilter(
          tempo: 1.5,
          frontCenterOnly: true,
          gainDb: -6,
        ),
        'pan=mono|c0=FC,atempo=1.500,volume=-6.00dB',
      );
      expect(buildFfmpegSentenceAudioFilter(gainDb: -6), 'volume=-6.00dB');
    });

    test('clip 参数在编码器前带 -af volume；gainDb null / 0 与不传逐字节相同', () {
      List<String> clip({double? gainDb}) => buildFfmpegClipArgs(
        inputPath: '/a/song.flac',
        startMs: 3500,
        endMs: 8500,
        outputPath: '/a/out.aac',
        gainDb: gainDb,
      );
      final List<String> args = clip(gainDb: -9.25);
      final int af = args.indexOf('-af');
      expect(af, greaterThan(args.indexOf('-i')));
      expect(args[af + 1], 'volume=-9.25dB');
      expect(af, lessThan(args.indexOf('-c:a')));
      final List<String> base = buildFfmpegClipArgs(
        inputPath: '/a/song.flac',
        startMs: 3500,
        endMs: 8500,
        outputPath: '/a/out.aac',
      );
      expect(clip(), base);
      expect(clip(gainDb: 0), base);
      expect(base, isNot(contains('-af')));
    });
  });

  // TTS 倍速（查词 / 制卡 TTS 兜底）：合成出的整段短音频变速不变调。
  group('buildFfmpegRetempoArgs', () {
    test('1.0 → null（调用方保留原文件，不跑 ffmpeg）', () {
      expect(
        buildFfmpegRetempoArgs(
          inputPath: 'in.wav',
          outputPath: 'out.aac',
          tempo: 1.0,
        ),
        isNull,
      );
    });

    test('整段 atempo + 单声道 64k AAC', () {
      expect(
        buildFfmpegRetempoArgs(
          inputPath: 'in.wav',
          outputPath: 'out.aac',
          tempo: 1.5,
        ),
        <String>[
          '-y',
          '-i',
          'in.wav',
          '-vn',
          '-map_chapters',
          '-1',
          '-af',
          'atempo=1.500',
          '-c:a',
          'aac',
          '-ac',
          '1',
          '-b:a',
          '64k',
          'out.aac',
        ],
      );
    });

    test('1.0 时 retempoAudioFileViaFfmpeg 原样返回输入、不碰 ffmpeg', () async {
      expect(
        await retempoAudioFileViaFfmpeg(
          inputPath: 'does-not-exist.wav',
          outputPath: 'out.aac',
          tempo: 1.0,
        ),
        'does-not-exist.wav',
      );
    });
  });

  group('buildFfmpegClipArgs tempo', () {
    test('tempo 非 1 时在编码器前插 -af atempo，其余参数不变', () {
      final List<String> args = buildFfmpegClipArgs(
        inputPath: '/a/in.m4b',
        startMs: 1000,
        endMs: 2500,
        outputPath: '/a/out.aac',
        tempo: 1.5,
      );
      expect(args, <String>[
        '-y',
        '-ss',
        '1.000',
        // -t 在 -i 之前 = 输入时长：按源时间裁 1.5s，输出再由 atempo 缩到 1.0s。
        '-t',
        '1.500',
        '-i',
        '/a/in.m4b',
        '-vn',
        '-map_chapters',
        '-1',
        '-af',
        'atempo=1.500',
        '-c:a',
        'aac',
        '-ac',
        '1',
        '-b:a',
        '64k',
        '/a/out.aac',
      ]);
    });

    test('tempo null / 1.0 → 与不传完全相同（现状逐字节不变）', () {
      final List<String> base = buildFfmpegClipArgs(
        inputPath: '/a/in.m4b',
        startMs: 1000,
        endMs: 2500,
        outputPath: '/a/out.aac',
      );
      expect(
        buildFfmpegClipArgs(
          inputPath: '/a/in.m4b',
          startMs: 1000,
          endMs: 2500,
          outputPath: '/a/out.aac',
          tempo: 1.0,
        ),
        base,
      );
      expect(
        buildFfmpegClipArgs(
          inputPath: '/a/in.m4b',
          startMs: 1000,
          endMs: 2500,
          outputPath: '/a/out.aac',
          tempo: null,
        ),
        base,
      );
      expect(base, isNot(contains('-af')));
    });

    test('-af 在 -map 之后、-c:a 之前（滤镜作用于被选中的轨）', () {
      final List<String> args = buildFfmpegClipArgs(
        inputPath: '/a/in.mkv',
        startMs: 0,
        endMs: 1000,
        outputPath: '/a/out.aac',
        audioStreamIndex: 1,
        audioStreamCount: 2,
        tempo: 2.0,
      );
      final int map = args.indexOf('-map');
      final int af = args.indexOf('-af');
      final int codec = args.indexOf('-c:a');
      expect(map, greaterThan(-1));
      expect(af, greaterThan(map));
      expect(codec, greaterThan(af));
      expect(args[af + 1], 'atempo=2.000');
    });
  });

  group('extractAudioSegmentViaFfmpeg', () {
    tearDown(() {
      ffmpeg.setFfmpegBackendForTesting(null);
    });

    test(
      'returns null for a non-positive range without running ffmpeg',
      () async {
        expect(
          await extractAudioSegmentViaFfmpeg(
            inputPath: 'whatever',
            startMs: 1000,
            endMs: 1000,
            outputPath: 'x.aac',
          ),
          isNull,
        );
      },
    );

    // TODO-1005 / BUG-472：「ffmpeg 还没跑就失败」此前静默 return null，in-app 日志页
    // 空白。现在这两条早返回必须经 onFailure 回传可诊断摘要（同时也写 ErrorLogService）。
    test(
      'TODO-1005: non-positive range reports diagnostics via onFailure',
      () async {
        final List<String> failures = <String>[];
        final String? result = await extractAudioSegmentViaFfmpeg(
          inputPath: 'whatever',
          startMs: 1000,
          endMs: 1000,
          outputPath: 'x.aac',
          onFailure: failures.add,
        );
        expect(result, isNull);
        expect(
          failures,
          hasLength(1),
          reason:
              'zero/negative-length range must no longer fail silently — '
              'the «无任何错误日志» bug (TODO-1005/BUG-472).',
        );
        expect(failures.single, contains('non-positive range'));
        expect(failures.single, contains('endMs=1000'));
      },
    );

    test('returns null when the input file does not exist', () async {
      expect(
        await extractAudioSegmentViaFfmpeg(
          inputPath: '/no/such/input.m4b',
          startMs: 0,
          endMs: 1000,
          outputPath: 'x.aac',
        ),
        isNull,
      );
    });

    test(
      'TODO-1005: missing input reports diagnostics via onFailure',
      () async {
        final List<String> failures = <String>[];
        final String? result = await extractAudioSegmentViaFfmpeg(
          inputPath: '/no/such/input.m4b',
          startMs: 0,
          endMs: 1000,
          outputPath: 'x.aac',
          onFailure: failures.add,
        );
        expect(result, isNull);
        expect(
          failures,
          hasLength(1),
          reason:
              'missing input audio must no longer fail silently '
              '(TODO-1005/BUG-472).',
        );
        expect(failures.single, contains('does not exist'));
        expect(failures.single, contains('/no/such/input.m4b'));
      },
    );

    test('cuts a real clip when ffmpeg is available', () async {
      // Environment-dependent: skip cleanly if ffmpeg is not installed.
      if (!await ffmpegAvailable()) {
        // ignore: avoid_print
        print('ffmpeg not present; skipping real-clip extraction test');
        return;
      }

      final Directory dir = Directory.systemTemp.createTempSync(
        'fushi_clip_test',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final String input = '${dir.path}/in.m4a';
      final String output = '${dir.path}/out.aac';

      // Generate a 3s tone to cut from.
      final ProcessResult gen =
          await Process.run(resolveFfmpegExecutable(), <String>[
            '-y',
            '-f',
            'lavfi',
            '-i',
            'sine=frequency=440:duration=3',
            '-c:a',
            'aac',
            input,
          ]);
      expect(gen.exitCode, 0, reason: gen.stderr.toString());

      final String? result = await extractAudioSegmentViaFfmpeg(
        inputPath: input,
        startMs: 1000,
        endMs: 2000,
        outputPath: output,
      );

      expect(result, output);
      expect(File(output).existsSync(), isTrue);
      expect(File(output).lengthSync(), greaterThan(0));
    });

    test('tempo 2.0 真裁：输出时长约为源区间的一半', () async {
      if (!await ffmpegAvailable()) {
        // ignore: avoid_print
        print('ffmpeg not present; skipping real tempo clip test');
        return;
      }
      final ProcessResult filters = await Process.run(
        resolveFfmpegExecutable(),
        <String>['-hide_banner', '-filters'],
      );
      if (!filters.stdout.toString().contains(' atempo ')) {
        // ignore: avoid_print
        print('ffmpeg lacks atempo; skipping real tempo clip test');
        return;
      }

      final Directory dir = Directory.systemTemp.createTempSync(
        'fushi_clip_tempo_test',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final String input = '${dir.path}/in.m4a';
      final String normal = '${dir.path}/normal.aac';
      final String fast = '${dir.path}/fast.aac';

      final ProcessResult gen =
          await Process.run(resolveFfmpegExecutable(), <String>[
            '-y',
            '-f',
            'lavfi',
            '-i',
            'sine=frequency=440:duration=4',
            '-c:a',
            'aac',
            input,
          ]);
      expect(gen.exitCode, 0, reason: gen.stderr.toString());

      expect(
        await extractAudioSegmentViaFfmpeg(
          inputPath: input,
          startMs: 0,
          endMs: 3000,
          outputPath: normal,
        ),
        normal,
      );
      expect(
        await extractAudioSegmentViaFfmpeg(
          inputPath: input,
          startMs: 0,
          endMs: 3000,
          outputPath: fast,
          tempo: 2.0,
        ),
        fast,
      );

      // 裸 ADTS 无容器头，时长只能靠解码统计：用 ffmpeg -f null - 解一遍，从
      // stderr 的 `time=HH:MM:SS.xx` 读出输出总时长。
      Future<double> decodedSeconds(String path) async {
        final ProcessResult probe = await Process.run(
          resolveFfmpegExecutable(),
          <String>['-hide_banner', '-i', path, '-f', 'null', '-'],
        );
        final RegExp timeRe = RegExp(r'time=(\d+):(\d+):(\d+\.\d+)');
        final Iterable<RegExpMatch> found = timeRe.allMatches(
          probe.stderr.toString(),
        );
        expect(found, isNotEmpty, reason: probe.stderr.toString());
        final RegExpMatch last = found.last;
        return int.parse(last.group(1)!) * 3600 +
            int.parse(last.group(2)!) * 60 +
            double.parse(last.group(3)!);
      }

      final double normalSec = await decodedSeconds(normal);
      final double fastSec = await decodedSeconds(fast);
      expect(normalSec, closeTo(3.0, 0.25));
      expect(fastSec, closeTo(1.5, 0.25), reason: '2× 变速后 3s 区间应缩到约 1.5s');
    });

    test(
      'reports invalid-image diagnostics when audio clipping fails',
      () async {
        final Directory dir = Directory.systemTemp.createTempSync(
          'fushi_clip_fail_test',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final String input = '${dir.path}/in.mkv';
        final String output = '${dir.path}/out.aac';
        File(input).writeAsBytesSync(<int>[0, 1, 2, 3]);
        final List<String> failures = <String>[];

        ffmpeg.setFfmpegBackendForTesting(
          _FakeFfmpegBackend(
            const ffmpeg.FfmpegRunResult(
              returnCode: -1073741701,
              output: 'The application was unable to start correctly.',
              executable: r'C:\Hibiki\ffmpeg.exe',
              attemptedExecutables: <String>[r'C:\Hibiki\ffmpeg.exe', 'ffmpeg'],
              fallbackReason:
                  'bundled ffmpeg produced STATUS_INVALID_IMAGE_FORMAT',
            ),
          ),
        );

        final String? result = await extractAudioSegmentViaFfmpeg(
          inputPath: input,
          startMs: 1000,
          endMs: 2000,
          outputPath: output,
          onFailure: failures.add,
        );

        expect(result, isNull);
        expect(File(output).existsSync(), isFalse);
        expect(failures, hasLength(1));
        expect(failures.single, contains('0xC000007B'));
        expect(failures.single, contains('STATUS_INVALID_IMAGE_FORMAT'));
        expect(failures.single, contains(r'C:\Hibiki\ffmpeg.exe -> ffmpeg'));
        expect(failures.single, contains('The application was unable'));
      },
    );

    test('writes a real clip after bundled invalid-image fallback', () async {
      if (!await ffmpegAvailable()) {
        // ignore: avoid_print
        print('ffmpeg not present; skipping invalid-image fallback clip test');
        return;
      }

      final Directory dir = Directory.systemTemp.createTempSync(
        'fushi_clip_fallback_test',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final String input = '${dir.path}/in.m4a';
      final String output = '${dir.path}/sentence.aac';

      final ProcessResult gen =
          await Process.run(resolveFfmpegExecutable(), <String>[
            '-y',
            '-f',
            'lavfi',
            '-i',
            'sine=frequency=440:duration=3',
            '-c:a',
            'aac',
            input,
          ]);
      expect(gen.exitCode, 0, reason: gen.stderr.toString());

      final _InvalidBundledThenPathFfmpegBackend backend =
          _InvalidBundledThenPathFfmpegBackend(
            pathExecutable: resolveFfmpegExecutable(),
          );
      ffmpeg.setFfmpegBackendForTesting(backend);
      final List<String> failures = <String>[];

      final String? result = await extractAudioSegmentViaFfmpeg(
        inputPath: input,
        startMs: 1000,
        endMs: 2000,
        outputPath: output,
        onFailure: failures.add,
      );

      expect(result, output);
      expect(File(output).existsSync(), isTrue);
      expect(File(output).lengthSync(), greaterThan(0));
      expect(failures, isEmpty);
      expect(
        backend.attemptedExecutables,
        containsAllInOrder(<String>[
          _InvalidBundledThenPathFfmpegBackend.bundledPath,
          'ffmpeg',
        ]),
      );
    });
  });

  group('extractClipGifViaFfmpeg', () {
    tearDown(() {
      ffmpeg.setFfmpegBackendForTesting(null);
    });

    test('reports invalid-image diagnostics when GIF clipping fails', () async {
      final Directory dir = Directory.systemTemp.createTempSync(
        'fushi_gif_fail_test',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final String input = '${dir.path}/in.mkv';
      final String output = '${dir.path}/out.gif';
      File(input).writeAsBytesSync(<int>[0, 1, 2, 3]);
      final List<String> failures = <String>[];

      ffmpeg.setFfmpegBackendForTesting(
        _FakeFfmpegBackend(
          const ffmpeg.FfmpegRunResult(
            returnCode: -1073741701,
            output: '',
            executable: r'C:\Hibiki\ffmpeg.exe',
            attemptedExecutables: <String>[r'C:\Hibiki\ffmpeg.exe', 'ffmpeg'],
            fallbackReason:
                'bundled ffmpeg produced STATUS_INVALID_IMAGE_FORMAT',
          ),
        ),
      );

      final String? result = await extractClipGifViaFfmpeg(
        inputPath: input,
        startMs: 1000,
        endMs: 2000,
        outputPath: output,
        onFailure: failures.add,
      );

      expect(result, isNull);
      expect(File(output).existsSync(), isFalse);
      expect(failures, hasLength(1));
      expect(failures.single, contains('0xC000007B'));
      expect(failures.single, contains(r'C:\Hibiki\ffmpeg.exe -> ffmpeg'));
    });

    test('writes a real GIF after bundled invalid-image fallback', () async {
      if (!await ffmpegAvailable()) {
        // ignore: avoid_print
        print('ffmpeg not present; skipping invalid-image fallback GIF test');
        return;
      }

      final Directory dir = Directory.systemTemp.createTempSync(
        'fushi_gif_fallback_test',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final String input = '${dir.path}/in.mp4';
      final String output = '${dir.path}/clip.gif';

      final ProcessResult gen =
          await Process.run(resolveFfmpegExecutable(), <String>[
            '-y',
            '-f',
            'lavfi',
            '-i',
            'testsrc2=duration=2:size=160x90:rate=12',
            '-f',
            'lavfi',
            '-i',
            'sine=frequency=660:duration=2',
            '-c:v',
            'mpeg4',
            '-c:a',
            'aac',
            '-shortest',
            input,
          ]);
      expect(gen.exitCode, 0, reason: gen.stderr.toString());

      final _InvalidBundledThenPathFfmpegBackend backend =
          _InvalidBundledThenPathFfmpegBackend(
            pathExecutable: resolveFfmpegExecutable(),
          );
      ffmpeg.setFfmpegBackendForTesting(backend);
      final List<String> failures = <String>[];

      final String? result = await extractClipGifViaFfmpeg(
        inputPath: input,
        startMs: 100,
        endMs: 1100,
        outputPath: output,
        onFailure: failures.add,
      );

      expect(result, output);
      expect(File(output).existsSync(), isTrue);
      expect(File(output).lengthSync(), greaterThan(0));
      expect(failures, isEmpty);
      expect(
        backend.attemptedExecutables,
        containsAllInOrder(<String>[
          _InvalidBundledThenPathFfmpegBackend.bundledPath,
          'ffmpeg',
        ]),
      );
    });
  });

  group('buildFfmpegCoverArgs', () {
    test('extracts a single video frame with audio dropped', () {
      expect(
        buildFfmpegCoverArgs(inputPath: '/a/in.m4b', outputPath: '/a/c.jpg'),
        <String>[
          '-y',
          '-i',
          '/a/in.m4b',
          '-an',
          '-frames:v',
          '1',
          '-update',
          '1',
          '/a/c.jpg',
        ],
      );
    });
  });

  group('buildFfmpegFrameArgs', () {
    test('grabs one frame at the given second with audio dropped', () {
      expect(
        buildFfmpegFrameArgs(
          inputPath: '/a/in.mkv',
          outputPath: '/a/thumb.jpg',
          atSeconds: 10,
        ),
        <String>[
          '-y',
          '-ss',
          '10.000',
          '-i',
          '/a/in.mkv',
          '-an',
          '-frames:v',
          '1',
          '-update',
          '1',
          '/a/thumb.jpg',
        ],
      );
    });

    test('defaults to t=0 and clamps a negative seek to 0', () {
      expect(
        buildFfmpegFrameArgs(inputPath: '/a/in.mp4', outputPath: '/a/t.jpg'),
        <String>[
          '-y', '-ss', '0.000', '-i', '/a/in.mp4', //
          '-an', '-frames:v', '1', '-update', '1', '/a/t.jpg',
        ],
      );
      expect(
        buildFfmpegFrameArgs(
          inputPath: '/a/in.mp4',
          outputPath: '/a/t.jpg',
          atSeconds: -5,
        ),
        contains('0.000'),
      );
    });
  });

  group('extractVideoFrameViaFfmpeg', () {
    tearDown(() {
      ffmpeg.setFfmpegBackendForTesting(null);
    });

    test('returns null when the input file does not exist', () async {
      expect(
        await extractVideoFrameViaFfmpeg(
          inputPath: '/no/such/video.mkv',
          outputPath: 'x.jpg',
        ),
        isNull,
      );
    });

    test(
      'TODO-816 ④: reports diagnostics via onFailure when frame grab fails',
      () async {
        // 根因（TODO-816 ④）：制卡封面降级链路需要拿到失败摘要才能给用户可感知提示。
        // 旧 extractVideoFrameViaFfmpeg 只往 ErrorLogService 记日志、不回调 onFailure，
        // 调用方无从向用户解释「为什么降级成静态图」。本守卫钉住失败摘要经 onFailure 回传。
        final Directory dir = Directory.systemTemp.createTempSync(
          'fushi_frame_fail_test',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final String input = '${dir.path}/in.mkv';
        final String output = '${dir.path}/frame.jpg';
        File(input).writeAsBytesSync(<int>[0, 1, 2, 3]);
        final List<String> failures = <String>[];

        ffmpeg.setFfmpegBackendForTesting(
          _FakeFfmpegBackend(
            const ffmpeg.FfmpegRunResult(
              returnCode: -1073741701,
              output: 'The application was unable to start correctly.',
              executable: r'C:\Hibiki\ffmpeg.exe',
              attemptedExecutables: <String>[r'C:\Hibiki\ffmpeg.exe', 'ffmpeg'],
              fallbackReason:
                  'bundled ffmpeg produced STATUS_INVALID_IMAGE_FORMAT',
            ),
          ),
        );

        final String? result = await extractVideoFrameViaFfmpeg(
          inputPath: input,
          outputPath: output,
          atSeconds: 2,
          onFailure: failures.add,
        );

        expect(result, isNull);
        expect(File(output).existsSync(), isFalse);
        expect(
          failures,
          hasLength(1),
          reason: '抽帧失败必须经 onFailure 回传给制卡降级提示路径。',
        );
        expect(failures.single, contains('0xC000007B'));
        expect(failures.single, contains('STATUS_INVALID_IMAGE_FORMAT'));
      },
    );

    test('grabs a real frame when ffmpeg is available', () async {
      bool ffmpegPresent;
      try {
        final ProcessResult v = await Process.run(
          resolveFfmpegExecutable(),
          <String>['-version'],
        );
        ffmpegPresent = v.exitCode == 0;
      } catch (_) {
        ffmpegPresent = false;
      }
      if (!ffmpegPresent) {
        // ignore: avoid_print
        print('ffmpeg not present; skipping real-frame extraction test');
        return;
      }

      final Directory dir = Directory.systemTemp.createTempSync(
        'fushi_frame_test',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final String video = '${dir.path}/clip.mp4';
      final String out = '${dir.path}/thumb.jpg';
      final String ff = resolveFfmpegExecutable();

      // 生成一段 5s 彩色测试视频。
      final ProcessResult gen = await Process.run(ff, <String>[
        '-y',
        '-f',
        'lavfi',
        '-i',
        'testsrc=duration=5:size=64x64:rate=10',
        '-pix_fmt',
        'yuv420p',
        video,
      ]);
      expect(gen.exitCode, 0, reason: gen.stderr.toString());

      final String? result = await extractVideoFrameViaFfmpeg(
        inputPath: video,
        outputPath: out,
        atSeconds: 2,
      );

      expect(result, out);
      expect(File(out).existsSync(), isTrue);
      expect(File(out).lengthSync(), greaterThan(0));
    });
  });

  group('buildFfmpegSubtitleArgs', () {
    test('maps the Nth subtitle stream to the output path', () {
      expect(
        buildFfmpegSubtitleArgs(
          inputPath: '/a/in.mkv',
          streamIndex: 0,
          outputPath: '/a/sub.ass',
        ),
        <String>['-y', '-i', '/a/in.mkv', '-map', '0:s:0', '/a/sub.ass'],
      );
    });

    test('uses the requested stream index', () {
      expect(
        buildFfmpegSubtitleArgs(
          inputPath: '/a/in.mkv',
          streamIndex: 2,
          outputPath: '/a/sub.ass',
        ),
        <String>['-y', '-i', '/a/in.mkv', '-map', '0:s:2', '/a/sub.ass'],
      );
    });
  });

  group('extractEmbeddedSubtitleViaFfmpeg', () {
    test('returns null when the input file does not exist', () async {
      expect(
        await extractEmbeddedSubtitleViaFfmpeg(
          inputPath: '/no/such/input.mkv',
          streamIndex: 0,
          outputPath: 'x.ass',
        ),
        isNull,
      );
    });

    test(
      'extracts an embedded subtitle track when ffmpeg is available',
      () async {
        bool ffmpegPresent;
        try {
          final ProcessResult v = await Process.run(
            resolveFfmpegExecutable(),
            <String>['-version'],
          );
          ffmpegPresent = v.exitCode == 0;
        } catch (_) {
          ffmpegPresent = false;
        }
        if (!ffmpegPresent) {
          // ignore: avoid_print
          print('ffmpeg not present; skipping real-subtitle extraction test');
          return;
        }

        final Directory dir = Directory.systemTemp.createTempSync(
          'fushi_sub_test',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final String srt = '${dir.path}/src.srt';
        final String video = '${dir.path}/withsub.mkv';
        final String out = '${dir.path}/extracted.ass';
        final String ff = resolveFfmpegExecutable();

        // 写一条最小 SRT，再 mux 进 mkv 的字幕轨（ffmpeg 转成 ASS）。
        File(srt).writeAsStringSync(
          '1\n00:00:00,500 --> 00:00:02,000\n吾輩は猫である。\n\n'
          '2\n00:00:02,500 --> 00:00:04,000\n名前はまだない。\n',
        );
        final ProcessResult mux = await Process.run(ff, <String>[
          '-y',
          '-f',
          'lavfi',
          '-i',
          'color=black:s=64x64:d=5',
          '-i',
          srt,
          '-map',
          '0:v',
          '-map',
          '1',
          '-c:v',
          'libx264',
          '-c:s',
          'ass',
          video,
        ]);
        expect(mux.exitCode, 0, reason: mux.stderr.toString());

        final String? result = await extractEmbeddedSubtitleViaFfmpeg(
          inputPath: video,
          streamIndex: 0,
          outputPath: out,
        );

        expect(result, out);
        expect(File(out).existsSync(), isTrue);
        expect(File(out).lengthSync(), greaterThan(0));
      },
    );
  });

  group('buildFfmpegMultiSubtitleArgs (BUG-104 单趟多轨)', () {
    test('单 -i + 每轨一对 -map 0:s:N out，按 streamIndex 升序', () {
      final List<String> args = buildFfmpegMultiSubtitleArgs(
        inputPath: '/v/movie.mkv',
        outputs: <int, String>{
          3: '/c/sub_3.srt',
          0: '/c/sub_0.srt',
          1: '/c/sub_1.ass',
        },
      );
      expect(args, <String>[
        '-y',
        '-i',
        '/v/movie.mkv',
        '-map',
        '0:s:0',
        '/c/sub_0.srt',
        '-map',
        '0:s:1',
        '/c/sub_1.ass',
        '-map',
        '0:s:3',
        '/c/sub_3.srt',
        // BUG-4838：不落盘的伴随输出，让按进度判活的 out_time 跟着读盘位置连续推进。
        '-map',
        '0:v:0?',
        '-map',
        '0:s',
        '-c',
        'copy',
        '-f',
        'null',
        '-',
      ]);
      // 关键：整批只有一个 -i（单次 demux 读穿容器），不是每轨一个输入。
      expect(args.where((String a) => a == '-i').length, 1);
    });

    test('空 outputs → 只剩 -y -i（无 -map，也不挂伴随输出）', () {
      final List<String> args = buildFfmpegMultiSubtitleArgs(
        inputPath: '/v/x.mkv',
        outputs: const <int, String>{},
      );
      expect(args, <String>['-y', '-i', '/v/x.mkv']);
    });
  });

  group('extractEmbeddedSubtitlesViaFfmpeg (BUG-104 单趟全轨缓存)', () {
    test('returns empty when the input file does not exist', () async {
      final EmbeddedSubtitleExtractResult result =
          await extractEmbeddedSubtitlesViaFfmpeg(
            inputPath: '/no/such/input.mkv',
            outputs: <int, String>{0: 'x.srt'},
          );
      expect(result.written, isEmpty);
      expect(result.failure, EmbeddedSubtitleExtractFailure.inputMissing);
    });

    test('returns empty when no outputs requested', () async {
      expect(
        (await extractEmbeddedSubtitlesViaFfmpeg(
          inputPath: '/no/such/input.mkv',
          outputs: const <int, String>{},
        )).written,
        isEmpty,
      );
    });

    test(
      'extracts MULTIPLE embedded tracks in one pass when ffmpeg available',
      () async {
        bool ffmpegPresent;
        try {
          final ProcessResult v = await Process.run(
            resolveFfmpegExecutable(),
            <String>['-version'],
          );
          ffmpegPresent = v.exitCode == 0;
        } catch (_) {
          ffmpegPresent = false;
        }
        if (!ffmpegPresent) {
          // ignore: avoid_print
          print('ffmpeg not present; skipping multi-subtitle extraction test');
          return;
        }

        final Directory dir = Directory.systemTemp.createTempSync(
          'fushi_multisub_test',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final String srtA = '${dir.path}/a.srt';
        final String srtB = '${dir.path}/b.srt';
        final String video = '${dir.path}/twosubs.mkv';
        final String ff = resolveFfmpegExecutable();

        File(
          srtA,
        ).writeAsStringSync('1\n00:00:00,500 --> 00:00:02,000\n吾輩は猫である。\n');
        File(
          srtB,
        ).writeAsStringSync('1\n00:00:00,500 --> 00:00:02,000\n名前はまだない。\n');
        // 一个视频 + 两条字幕轨（相对序号 0/1）。
        final ProcessResult mux = await Process.run(ff, <String>[
          '-y',
          '-f',
          'lavfi',
          '-i',
          'color=black:s=64x64:d=5',
          '-i',
          srtA,
          '-i',
          srtB,
          '-map',
          '0:v',
          '-map',
          '1',
          '-map',
          '2',
          '-c:v',
          'libx264',
          '-c:s',
          'srt',
          video,
        ]);
        expect(mux.exitCode, 0, reason: mux.stderr.toString());

        final String out0 = '${dir.path}/sub_0.srt';
        final String out1 = '${dir.path}/sub_1.srt';
        final Map<int, String> written =
            (await extractEmbeddedSubtitlesViaFfmpeg(
              inputPath: video,
              outputs: <int, String>{0: out0, 1: out1},
            )).written;

        // 单趟抽出两条轨，二者都落盘且非空。
        expect(written.keys.toSet(), <int>{0, 1});
        expect(File(out0).existsSync(), isTrue);
        expect(File(out0).lengthSync(), greaterThan(0));
        expect(File(out1).existsSync(), isTrue);
        expect(File(out1).lengthSync(), greaterThan(0));
      },
    );
  });

  group('extractEmbeddedSubtitlesViaFfmpeg 毒轨逐轨回退 (BUG-863)', () {
    tearDown(() => ffmpeg.setFfmpegBackendForTesting(null));

    test('单遍被一条 output-open 毒轨整批击穿时，逐轨回退保住其余好轨', () async {
      final Directory dir = Directory.systemTemp.createTempSync(
        'fushi_poison_test',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final String video = '${dir.path}/in.mkv';
      // 只需存在（extractEmbeddedSubtitlesViaFfmpeg 用 existsSync 门控输入）。
      File(video).writeAsStringSync('fake-container');
      final _FakePoisonFfmpegBackend fake = _FakePoisonFfmpegBackend(
        poisonIndex: 1,
      );
      ffmpeg.setFfmpegBackendForTesting(fake);

      final Map<int, String> outputs = <int, String>{
        0: '${dir.path}/sub_0.srt',
        1: '${dir.path}/sub_1.srt', // 毒轨：ffmpeg 在 output-open 阶段 EINVAL
        2: '${dir.path}/sub_2.ass',
      };
      final Map<int, String> written = (await extractEmbeddedSubtitlesViaFfmpeg(
        inputPath: video,
        outputs: outputs,
      )).written;

      // 好轨 0/2 保住；毒轨 1 只损失自己（不再整批 0 条）。
      expect(written.keys.toSet(), <int>{0, 2});
      expect(File(outputs[0]!).existsSync(), isTrue);
      expect(File(outputs[2]!).existsSync(), isTrue);
      expect(File(outputs[1]!).existsSync(), isFalse);

      // 第一趟单遍全轨（含毒轨→整批失败），随后对 3 条缺失轨各跑一次逐轨。
      expect(fake.passes.first.keys.toSet(), <int>{
        0,
        1,
        2,
      }, reason: '第一趟必须是单遍全轨');
      expect(fake.passes.length, 4, reason: '单遍 + 3 条逐轨回退');
      for (final Map<int, String> p in fake.passes.skip(1)) {
        expect(p.length, 1, reason: '回退每趟只抽一条轨');
      }
    });

    test('单遍全部成功时不触发逐轨回退（common path 零开销）', () async {
      final Directory dir = Directory.systemTemp.createTempSync(
        'fushi_clean_test',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final String video = '${dir.path}/in.mkv';
      File(video).writeAsStringSync('fake-container');
      final _FakePoisonFfmpegBackend fake = _FakePoisonFfmpegBackend(
        poisonIndex: -1,
      ); // 无毒轨
      ffmpeg.setFfmpegBackendForTesting(fake);

      final Map<int, String> written = (await extractEmbeddedSubtitlesViaFfmpeg(
        inputPath: video,
        outputs: <int, String>{
          0: '${dir.path}/s0.srt',
          1: '${dir.path}/s1.srt',
        },
      )).written;
      expect(written.keys.toSet(), <int>{0, 1});
      expect(fake.passes.length, 1, reason: '单遍成功 → 不跑逐轨回退');
    });
  });

  group('extractEmbeddedSubtitlesViaFfmpeg per-track fallback (BUG-863)', () {
    late Directory dir;
    late String video;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('fushi_bug818');
      video = '${dir.path}/in.mkv';
      File(video).writeAsStringSync('fake container');
    });

    tearDown(() {
      ffmpeg.setFfmpegBackendForTesting(null);
      dir.deleteSync(recursive: true);
    });

    test('one undecodable track no longer sinks the good tracks '
        '(batch EINVAL → per-track fallback)', () async {
      // idx 0/2 decodable (subrip/ass); idx 1 undecodable by the bundled
      // min-ffmpeg (ttml / eia_608 / teletext …). The single batch command
      // aborts with EINVAL and writes nothing; the fallback must still land 0/2.
      ffmpeg.setFfmpegBackendForTesting(
        _MinBuildFakeFfmpegBackend(decodableIndices: <int>{0, 2}),
      );
      final String out0 = '${dir.path}/sub_0.srt';
      final String out1 = '${dir.path}/sub_1.srt';
      final String out2 = '${dir.path}/sub_2.ass';

      final Map<int, String> written = (await extractEmbeddedSubtitlesViaFfmpeg(
        inputPath: video,
        outputs: <int, String>{0: out0, 1: out1, 2: out2},
      )).written;

      // Good tracks survive; only the undecodable one is dropped.
      expect(written.keys.toSet(), <int>{0, 2});
      expect(File(out0).existsSync(), isTrue);
      expect(File(out0).lengthSync(), greaterThan(0));
      expect(File(out2).existsSync(), isTrue);
      expect(File(out2).lengthSync(), greaterThan(0));
      // The undecodable track leaves no (empty stub) file behind.
      expect(File(out1).existsSync(), isFalse);
    });

    test(
      'all-good batch succeeds in a single pass (no per-track fallback)',
      () async {
        final _MinBuildFakeFfmpegBackend backend = _MinBuildFakeFfmpegBackend(
          decodableIndices: <int>{0, 1},
        );
        ffmpeg.setFfmpegBackendForTesting(backend);
        final String out0 = '${dir.path}/sub_0.srt';
        final String out1 = '${dir.path}/sub_1.srt';

        final Map<int, String> written =
            (await extractEmbeddedSubtitlesViaFfmpeg(
              inputPath: video,
              outputs: <int, String>{0: out0, 1: out1},
            )).written;

        expect(written.keys.toSet(), <int>{0, 1});
        // Exactly one ffmpeg invocation (the batch); fallback must not fire.
        expect(backend.runCount, 1);
      },
    );

    test(
      'every track undecodable → empty result and no output files',
      () async {
        ffmpeg.setFfmpegBackendForTesting(
          _MinBuildFakeFfmpegBackend(decodableIndices: const <int>{}),
        );
        final String out0 = '${dir.path}/sub_0.srt';
        final String out1 = '${dir.path}/sub_1.srt';

        final Map<int, String> written =
            (await extractEmbeddedSubtitlesViaFfmpeg(
              inputPath: video,
              outputs: <int, String>{0: out0, 1: out1},
            )).written;

        expect(written, isEmpty);
        expect(File(out0).existsSync(), isFalse);
        expect(File(out1).existsSync(), isFalse);
      },
    );
  });

  group('extractEmbeddedSubtitlesViaFfmpeg 按进度判活（BUG-4838）', () {
    late Directory dir;
    late String video;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('fushi_bug4791_');
      video = '${dir.path}/in.mkv';
      File(video).writeAsStringSync('fake container');
    });

    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test('持续有进度的抽取不被杀：总耗时是卡死判据的数倍，照样跑完、cue 全部落盘', () async {
      // 模型：慢盘上整轨读取——进度一直在推进，只是慢。旧实现给的是总时长预算，到点
      // 就强杀；现在判据是「进度停了多久」。
      final _ScriptedWatchedBackend backend = _ScriptedWatchedBackend((
        _FakeFfmpegProcess proc,
        Map<int, String> outputs,
        FakeAsync time,
      ) {
        for (int i = 1; i <= 20; i++) {
          time.elapse(const Duration(milliseconds: 40));
          expect(proc.killed, isEmpty, reason: 'progress tick $i');
          proc.progress(i * 1000000);
        }
        outputs.forEach((int idx, String out) {
          File(
            out,
          ).writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\ncue $idx\n');
        });
        expect(time.elapsed, const Duration(milliseconds: 800));
        unawaited(proc.finish(0));
      });
      final EmbeddedSubtitleExtractResult result =
          await extractEmbeddedSubtitlesViaFfmpeg(
            inputPath: video,
            outputs: <int, String>{
              0: '${dir.path}/sub_0.srt',
              1: '${dir.path}/sub_1.srt',
            },
            backend: backend,
            stallTimeout: const Duration(milliseconds: 200),
          );
      expect(
        backend.elapsedAtExit,
        const Duration(milliseconds: 800),
        reason: '总耗时远超卡死判据（200 ms），以证明判据不是总时长',
      );
      expect(backend.processes.single.killed, isEmpty);
      expect(result.failure, isNull);
      expect(result.written.keys.toSet(), <int>{0, 1});
      for (final MapEntry<int, String> track in result.written.entries) {
        expect(
          File(track.value).readAsStringSync(),
          contains('cue ${track.key}'),
        );
      }
      // 观察式运行，绝不走固定总超时的 run()。
      expect(backend.plainRunCount, 0);
      // 伴随 null 输出在参数里（进度跟着读盘位置走）。
      expect(backend.calls.single, containsAllInOrder(<String>['-f', 'null']));
    });

    test('进度停滞才判卡死：删掉半截输出、不逐轨回退、不写负缓存', () async {
      final _ScriptedWatchedBackend backend = _ScriptedWatchedBackend((
        _FakeFfmpegProcess proc,
        Map<int, String> outputs,
        FakeAsync time,
      ) {
        // 已经写出一截（被强杀的真进程也可能留下非空半截文件）……
        outputs.forEach((int idx, String out) {
          File(
            out,
          ).writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\nhalf $idx\n');
        });
        proc.progress(1000000);
        // 最后一次推进后的 149 ms 仍存活，150 ms 的检查才强杀。
        time.elapse(const Duration(milliseconds: 149));
        expect(proc.killed, isEmpty);
        time.elapse(const Duration(milliseconds: 1));
        expect(proc.killed, <ProcessSignal>[ProcessSignal.sigkill]);
      });
      final Map<int, String> outputs = <int, String>{
        0: '${dir.path}/sub_0.srt',
        1: '${dir.path}/sub_1.srt',
      };
      final EmbeddedSubtitleExtractResult result =
          await extractEmbeddedSubtitlesViaFfmpeg(
            inputPath: video,
            outputs: outputs,
            backend: backend,
            stallTimeout: const Duration(milliseconds: 150),
          );

      expect(result.failure, EmbeddedSubtitleExtractFailure.stalled);
      expect(result.written, isEmpty);
      expect(backend.processes.single.killed, isNotEmpty);
      expect(backend.calls, hasLength(1), reason: '卡死不逐轨回退：每条回退都要再读一遍整个容器');
      for (final String out in outputs.values) {
        expect(File(out).existsSync(), isFalse, reason: '半截文件必须删掉');
        expect(
          File('$out$kUnsupportedEmbeddedSubtitleSentinelSuffix').existsSync(),
          isFalse,
          reason: '卡死说明不了轨坏，不能写负缓存',
        );
      }
    });

    test('取消会强杀进程并返回 cancelled，不逐轨回退', () async {
      final Completer<void> cancel = Completer<void>.sync();
      final _ScriptedWatchedBackend backend = _ScriptedWatchedBackend((
        _FakeFfmpegProcess proc,
        Map<int, String> outputs,
        FakeAsync time,
      ) {
        proc.progress(1000000);
        time.flushMicrotasks();
        expect(proc.killed, isEmpty);
        cancel.complete();
        time.flushMicrotasks();
        expect(proc.killed, <ProcessSignal>[ProcessSignal.sigkill]);
      });
      final Future<EmbeddedSubtitleExtractResult> pending =
          extractEmbeddedSubtitlesViaFfmpeg(
            inputPath: video,
            outputs: <int, String>{0: '${dir.path}/sub_0.srt'},
            backend: backend,
            cancel: cancel.future,
            stallTimeout: const Duration(seconds: 30),
          );
      final EmbeddedSubtitleExtractResult result = await pending.timeout(
        const Duration(seconds: 5),
      );

      expect(result.failure, EmbeddedSubtitleExtractFailure.cancelled);
      expect(result.written, isEmpty);
      expect(backend.processes.single.killed, isNotEmpty);
      expect(backend.calls, hasLength(1));
    });

    test('真 ffmpeg：新参数（含伴随 null 输出）单趟抽出多条 srt 轨', () async {
      if (!await ffmpegAvailable()) {
        markTestSkipped('ffmpeg 不可用');
        return;
      }
      final String ff = resolveFfmpegExecutable();
      final String mkv = await _muxSrtTracksMkv(ff, dir, seconds: 3);
      final EmbeddedSubtitleExtractResult result =
          await extractEmbeddedSubtitlesViaFfmpeg(
            inputPath: mkv,
            outputs: <int, String>{
              0: '${dir.path}/out_0.srt',
              1: '${dir.path}/out_1.srt',
            },
            backend: const ffmpeg.CliFfmpegBackend(),
          );
      expect(result.failure, isNull);
      expect(result.written.keys.toSet(), <int>{0, 1});
      expect(File('${dir.path}/out_1.srt').readAsStringSync(), contains('二'));
    });

    test('真 ffmpeg：取消会停掉正在读文件的进程，不等它读完', () async {
      if (!await ffmpegAvailable()) {
        markTestSkipped('ffmpeg 不可用');
        return;
      }
      final String ff = resolveFfmpegExecutable();
      // 30 s 的片子按 1 倍速读（-readrate 1 模拟慢读），完整跑要 ~30 s。
      final String mkv = await _muxSrtTracksMkv(ff, dir, seconds: 30);
      // 以实际进度同步取消。墙钟延迟无法保证进程已经启动，也不能保证尚未结束。
      final Completer<void> cancel = Completer<void>.sync();
      final Stopwatch sw = Stopwatch();
      Duration? firstProgress;
      final _ReadrateCliBackend backend = _ReadrateCliBackend(ff, (
        Duration at,
      ) {
        if (cancel.isCompleted) return;
        firstProgress = at;
        sw.start();
        cancel.complete();
      });
      final Future<EmbeddedSubtitleExtractResult> pending =
          extractEmbeddedSubtitlesViaFfmpeg(
            inputPath: mkv,
            outputs: <int, String>{0: '${dir.path}/c_0.srt'},
            backend: backend,
            cancel: cancel.future,
          );
      final EmbeddedSubtitleExtractResult result = await pending;
      sw.stop();
      expect(firstProgress, isNotNull, reason: '必须先收到真实的进度事件');
      expect(firstProgress!, greaterThan(Duration.zero));
      expect(firstProgress!, lessThan(const Duration(seconds: 30)));

      expect(result.failure, EmbeddedSubtitleExtractFailure.cancelled);
      expect(result.written, isEmpty);
      expect(File('${dir.path}/c_0.srt').existsSync(), isFalse);
      expect(
        sw.elapsed,
        lessThan(const Duration(seconds: 15)),
        reason: '取消后进程被强杀，不会把 30 s 的慢读跑完',
      );
    }, timeout: const Timeout(Duration(seconds: 90)));
  });

  group('extractEmbeddedCoverViaFfmpeg', () {
    test('returns null when the audio file does not exist', () async {
      expect(
        await extractEmbeddedCoverViaFfmpeg(
          audioPath: '/no/such/input.m4b',
          outputPath: 'x.jpg',
        ),
        isNull,
      );
    });

    test('extracts an embedded cover when ffmpeg is available', () async {
      bool ffmpegPresent;
      try {
        final ProcessResult v = await Process.run(
          resolveFfmpegExecutable(),
          <String>['-version'],
        );
        ffmpegPresent = v.exitCode == 0;
      } catch (_) {
        ffmpegPresent = false;
      }
      if (!ffmpegPresent) {
        // ignore: avoid_print
        print('ffmpeg not present; skipping real-cover extraction test');
        return;
      }

      final Directory dir = Directory.systemTemp.createTempSync(
        'fushi_cover_test',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final String cover = '${dir.path}/cover.png';
      final String audio = '${dir.path}/withcover.m4a';
      final String out = '${dir.path}/extracted.jpg';
      final String ff = resolveFfmpegExecutable();

      await Process.run(ff, <String>[
        '-y',
        '-f',
        'lavfi',
        '-i',
        'color=red:s=48x48',
        '-frames:v',
        '1',
        cover,
      ]);
      await Process.run(ff, <String>[
        '-y',
        '-f',
        'lavfi',
        '-i',
        'sine=d=1',
        '-i',
        cover,
        '-map',
        '0:a',
        '-map',
        '1:v',
        '-c:a',
        'aac',
        '-c:v',
        'mjpeg',
        '-disposition:v',
        'attached_pic',
        audio,
      ]);

      final String? result = await extractEmbeddedCoverViaFfmpeg(
        audioPath: audio,
        outputPath: out,
      );

      expect(result, out);
      expect(File(out).existsSync(), isTrue);
      expect(File(out).lengthSync(), greaterThan(0));
    });
  });

  group('MiningMediaCompression (TODO-757 压缩档位)', () {
    test('compressed profile = TODO-646 现状（零行为破坏）', () {
      const MiningMediaCompression c = MiningMediaCompression.compressed;
      expect(c.audioChannels, 1);
      expect(c.audioBitrate, '64k');
      expect(c.gifFps, 8);
      expect(c.gifWidth, 480);
      expect(c.screenshotMaxLongEdge, 1000);
      expect(c.screenshotQuality, 90);
    });

    test('highFidelity profile = 更清晰更大', () {
      const MiningMediaCompression h = MiningMediaCompression.highFidelity;
      expect(h.audioChannels, 2);
      expect(h.audioBitrate, '128k');
      expect(h.gifFps, 12);
      expect(h.gifWidth, 720);
      expect(h.screenshotMaxLongEdge, 2000);
      expect(h.screenshotQuality, 95);
    });

    test('resolve(标准档 1 + 音频档 0) = compressed 现状（零行为破坏）', () {
      final MiningMediaCompression r = MiningMediaCompression.resolve(
        imageTier: MiningMediaCompression.defaultImageTier,
        audioTier: MiningMediaCompression.defaultAudioTier,
        audioFormat: SentenceAudioFormat.aac,
      );
      const MiningMediaCompression c = MiningMediaCompression.compressed;
      expect(r.gifFps, c.gifFps);
      expect(r.gifWidth, c.gifWidth);
      expect(r.screenshotMaxLongEdge, c.screenshotMaxLongEdge);
      expect(r.screenshotQuality, c.screenshotQuality);
      expect(r.audioChannels, c.audioChannels);
      expect(r.audioBitrate, c.audioBitrate);
    });

    test('resolve(高清档 2 + 音频档 1) = highFidelity', () {
      final MiningMediaCompression r = MiningMediaCompression.resolve(
        imageTier: 2,
        audioTier: 1,
        audioFormat: SentenceAudioFormat.aac,
      );
      const MiningMediaCompression h = MiningMediaCompression.highFidelity;
      expect(r.gifFps, h.gifFps);
      expect(r.gifWidth, h.gifWidth);
      expect(r.screenshotMaxLongEdge, h.screenshotMaxLongEdge);
      expect(r.screenshotQuality, h.screenshotQuality);
      expect(r.audioChannels, h.audioChannels);
      expect(r.audioBitrate, h.audioBitrate);
    });

    test('原片档（满档）截图用 0 哨兵不缩放，GIF 走封顶档（BUG-1039）', () {
      final MiningMediaCompression r = MiningMediaCompression.resolve(
        imageTier: MiningMediaCompression.imageTierMax,
        audioTier: MiningMediaCompression.audioTierCount - 1,
        audioFormat: SentenceAudioFormat.aac,
      );
      expect(r.screenshotMaxLongEdge, 0, reason: '0 = 不缩放（截图原图直通，语义不变）');
      expect(r.gifFps, MiningMediaCompression.gifMaxTierFps);
      expect(r.gifWidth, MiningMediaCompression.gifMaxTierWidth);
      expect(r.audioChannels, 2);
      expect(r.audioBitrate, '192k');
    });

    // BUG-1039 回归守卫：GIF 无帧间压缩，「源分辨率+源帧率」会线性爆炸（1080p 源 4 秒
    // 区间实测 48.9 秒 / 54 MB，Anki 收到后主线程解析直接无响应）。**任何**档位都不得
    // 再把 0 哨兵（=不限制）传给 GIF 抽取。截图侧的 0（不缩放）不受此约束。
    test('BUG-1039：没有任何图片档把 GIF 参数留成 0（不限制）哨兵', () {
      for (int t = 0; t < MiningMediaCompression.imageTierCount; t++) {
        final MiningMediaCompression c = MiningMediaCompression.resolve(
          imageTier: t,
          audioTier: 0,
          audioFormat: SentenceAudioFormat.aac,
        );
        expect(c.gifFps, greaterThan(0), reason: '档 $t 的 gifFps 不得为 0（源帧率）');
        expect(
          c.gifWidth,
          greaterThan(0),
          reason: '档 $t 的 gifWidth 不得为 0（源分辨率）',
        );
      }
    });

    test('图片档单调递增（清晰度越高，分辨率/质量/GIF 越大）', () {
      // 原片档 maxLongEdge=0 是「不缩放」哨兵（语义上最大），单独排除在截图数值比较外；
      // GIF 侧 BUG-1039 后全档都是有限值，故 gif 参数覆盖到满档一起校单调。
      for (int t = 1; t < MiningMediaCompression.imageTierCount; t++) {
        final MiningMediaCompression lo = MiningMediaCompression.resolve(
          imageTier: t - 1,
          audioTier: 0,
          audioFormat: SentenceAudioFormat.aac,
        );
        final MiningMediaCompression hi = MiningMediaCompression.resolve(
          imageTier: t,
          audioTier: 0,
          audioFormat: SentenceAudioFormat.aac,
        );
        if (t < MiningMediaCompression.imageTierMax) {
          expect(
            hi.screenshotMaxLongEdge,
            greaterThanOrEqualTo(lo.screenshotMaxLongEdge),
          );
        }
        expect(hi.gifWidth, greaterThanOrEqualTo(lo.gifWidth));
        expect(hi.gifFps, greaterThanOrEqualTo(lo.gifFps));
      }
    });

    test('resolve 越界档位自动夹取（防损坏偏好值）', () {
      final MiningMediaCompression under = MiningMediaCompression.resolve(
        imageTier: -5,
        audioTier: -3,
        audioFormat: SentenceAudioFormat.aac,
      );
      final MiningMediaCompression zero = MiningMediaCompression.resolve(
        imageTier: 0,
        audioTier: 0,
        audioFormat: SentenceAudioFormat.aac,
      );
      expect(under.gifWidth, zero.gifWidth);
      expect(under.audioBitrate, zero.audioBitrate);

      final MiningMediaCompression over = MiningMediaCompression.resolve(
        imageTier: 99,
        audioTier: 99,
        audioFormat: SentenceAudioFormat.aac,
      );
      final MiningMediaCompression top = MiningMediaCompression.resolve(
        imageTier: MiningMediaCompression.imageTierMax,
        audioTier: MiningMediaCompression.audioTierCount - 1,
        audioFormat: SentenceAudioFormat.aac,
      );
      expect(over.screenshotMaxLongEdge, top.screenshotMaxLongEdge);
      expect(over.audioBitrate, top.audioBitrate);
    });
  });

  group('buildFfmpegClipGifArgs 原片档滤镜', () {
    test('fps>0 & width>0：含 fps 与 scale 滤镜（压缩/高清档）', () {
      final List<String> args = buildFfmpegClipGifArgs(
        inputPath: '/tmp/in.mkv',
        startMs: 1000,
        endMs: 3000,
        outputPath: '/tmp/out.gif',
        fps: 8,
        width: 480,
      );
      final int fi = args.indexOf('-filter_complex');
      final String filter = args[fi + 1];
      expect(filter, contains('fps=8'));
      expect(filter, contains('scale=480:-2:flags=lanczos'));
      expect(filter, contains('palettegen'));
    });

    test('fps<=0 & width<=0：省略 fps/scale 滤镜（原片档=源帧率+源分辨率）', () {
      final List<String> args = buildFfmpegClipGifArgs(
        inputPath: '/tmp/in.mkv',
        startMs: 1000,
        endMs: 3000,
        outputPath: '/tmp/out.gif',
        fps: 0,
        width: 0,
      );
      final int fi = args.indexOf('-filter_complex');
      final String filter = args[fi + 1];
      expect(filter, isNot(contains('fps=')));
      expect(filter, isNot(contains('scale=')));
      expect(
        filter,
        startsWith('split[s0][s1]'),
        reason: '原片档滤镜链只剩 palettegen/paletteuse 双遍',
      );
      expect(filter, contains('palettegen'));
    });
  });
}

class _FakeFfmpegBackend implements ffmpeg.FfmpegBackend {
  /// 查询类命令（BUG-2938 新增原语）：本假件不区分，交给 [run]。
  @override
  Future<ffmpeg.FfmpegRunResult> runQuery(
    List<String> args,
    Duration timeout,
  ) => run(args, timeout);

  const _FakeFfmpegBackend(this.result);

  final ffmpeg.FfmpegRunResult result;

  @override
  Future<ffmpeg.FfmpegRunResult> run(
    List<String> args,
    Duration timeout,
  ) async => result;

  @override
  Future<ffmpeg.FfmpegRunResult> runProbe(
    List<String> args,
    Duration timeout,
  ) async => result;
}

/// Simulates Fushi's bundled `--disable-everything` min-ffmpeg for BUG-863.
///
/// Any `-map 0:s:N out` whose subtitle index N is not in [decodableIndices]
/// makes the WHOLE command abort with AVERROR(EINVAL) and write NOTHING —
/// mirroring real ffmpeg, which binds every output before decoding a packet, so
/// one undecodable track ("no decoder found" → "Error opening output files:
/// Invalid argument", exit -22) sinks the entire batch. A command whose every
/// mapped index is decodable writes each output file and exits 0.
class _MinBuildFakeFfmpegBackend implements ffmpeg.FfmpegBackend {
  /// 查询类命令（BUG-2938 新增原语）：本假件不区分，交给 [run]。
  @override
  Future<ffmpeg.FfmpegRunResult> runQuery(
    List<String> args,
    Duration timeout,
  ) => run(args, timeout);

  _MinBuildFakeFfmpegBackend({required this.decodableIndices});

  final Set<int> decodableIndices;
  int runCount = 0;

  @override
  Future<ffmpeg.FfmpegRunResult> run(
    List<String> args,
    Duration timeout,
  ) async {
    runCount++;
    final Map<int, String> maps = <int, String>{};
    for (int i = 0; i + 2 < args.length; i++) {
      if (args[i] != '-map') continue;
      final RegExpMatch? m = RegExp(r'^0:s:(\d+)$').firstMatch(args[i + 1]);
      if (m != null) maps[int.parse(m.group(1)!)] = args[i + 2];
    }
    final bool allDecodable = maps.keys.every(decodableIndices.contains);
    if (maps.isEmpty || !allDecodable) {
      return const ffmpeg.FfmpegRunResult(
        returnCode: -22,
        output: 'Error opening output files: Invalid argument',
      );
    }
    maps.forEach((int idx, String out) {
      File(
        out,
      ).writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\ncue $idx\n');
    });
    return const ffmpeg.FfmpegRunResult(returnCode: 0, output: '');
  }

  @override
  Future<ffmpeg.FfmpegRunResult> runProbe(
    List<String> args,
    Duration timeout,
  ) async => const ffmpeg.FfmpegRunResult(returnCode: 0, output: '');
}

class _InvalidBundledThenPathFfmpegBackend implements ffmpeg.FfmpegBackend {
  /// 查询类命令（BUG-2938 新增原语）：本假件不区分，交给 [run]。
  @override
  Future<ffmpeg.FfmpegRunResult> runQuery(
    List<String> args,
    Duration timeout,
  ) => run(args, timeout);

  _InvalidBundledThenPathFfmpegBackend({required this.pathExecutable});

  static const String bundledPath = r'C:\App\Hibiki\ffmpeg.exe';

  final String pathExecutable;
  final List<String> attemptedExecutables = <String>[];

  @override
  Future<ffmpeg.FfmpegRunResult> run(List<String> args, Duration timeout) {
    return ffmpeg.runCliFfmpegForTesting(
      override: null,
      bundledPath: bundledPath,
      isWindows: true,
      args: args,
      timeout: timeout,
      runner: (String executable, List<String> args, Duration timeout) async {
        attemptedExecutables.add(executable);
        if (executable == bundledPath) {
          return const ffmpeg.FfmpegRunResult(
            returnCode: -1073741701,
            output: 'STATUS_INVALID_IMAGE_FORMAT',
          );
        }
        return ffmpeg.runFfmpegProcess(pathExecutable, args, timeout);
      },
    );
  }

  @override
  Future<ffmpeg.FfmpegRunResult> runProbe(
    List<String> args,
    Duration timeout,
  ) async =>
      const ffmpeg.FfmpegRunResult(returnCode: 0, output: '{"format":{}}');
}

/// Simulates the BUG-863 defect: ffmpeg initialises EVERY output encoder before
/// writing any packet, so a demux pass that includes a track whose codec it
/// cannot transcode ([poisonIndex]) aborts at output-open with EINVAL (-22) and
/// writes NOTHING (all-or-nothing). A pass WITHOUT the poison track demuxes every
/// requested track to a non-empty file. [passes] records the `0:s:N`→outputPath
/// map of each invocation so a test can assert the single pass ran first, then
/// per-track fallback for the still-missing tracks.
class _FakePoisonFfmpegBackend implements ffmpeg.FfmpegBackend {
  /// 查询类命令（BUG-2938 新增原语）：本假件不区分，交给 [run]。
  @override
  Future<ffmpeg.FfmpegRunResult> runQuery(
    List<String> args,
    Duration timeout,
  ) => run(args, timeout);

  _FakePoisonFfmpegBackend({required this.poisonIndex});

  final int poisonIndex;
  final List<Map<int, String>> passes = <Map<int, String>>[];

  Map<int, String> _parseMaps(List<String> args) {
    final Map<int, String> map = <int, String>{};
    final RegExp mapPattern = RegExp(r'^0:s:(\d+)$');
    for (int i = 0; i + 2 < args.length; i++) {
      if (args[i] != '-map') continue;
      final RegExpMatch? m = mapPattern.firstMatch(args[i + 1]);
      if (m == null) continue;
      map[int.parse(m.group(1)!)] = args[i + 2];
    }
    return map;
  }

  @override
  Future<ffmpeg.FfmpegRunResult> run(
    List<String> args,
    Duration timeout,
  ) async {
    final Map<int, String> pass = _parseMaps(args);
    passes.add(pass);
    if (pass.containsKey(poisonIndex)) {
      // Output-open abort: batch dies before any packet lands.
      return const ffmpeg.FfmpegRunResult(
        returnCode: -22,
        output: 'Error opening output files: Invalid argument',
      );
    }
    pass.forEach((int idx, String out) {
      File(out)
        ..createSync(recursive: true)
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nx\n');
    });
    return const ffmpeg.FfmpegRunResult(returnCode: 0, output: '');
  }

  @override
  Future<ffmpeg.FfmpegRunResult> runProbe(
    List<String> args,
    Duration timeout,
  ) async =>
      throw UnimplementedError('runProbe not used by subtitle extraction');
}

/// 可控的假 ffmpeg 进程（BUG-4838）：脚本往 stdout 写 `-progress` 行、决定何时退出；
/// kill 记账并让进程以 -9 退出（与 `ffmpeg_watched_run_test` 的假件同构）。
class _FakeFfmpegProcess implements Process {
  final StreamController<List<int>> _out = StreamController<List<int>>();
  final StreamController<List<int>> _err = StreamController<List<int>>();
  final Completer<int> _exit = Completer<int>();
  final List<ProcessSignal> killed = <ProcessSignal>[];

  void progress(int outTimeUs) {
    if (_out.isClosed) return;
    _out.add(utf8.encode('out_time_us=$outTimeUs\nprogress=continue\n'));
  }

  Future<void> finish(int code) async {
    if (_exit.isCompleted) return;
    await _out.close();
    await _err.close();
    if (!_exit.isCompleted) _exit.complete(code);
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed.add(signal);
    unawaited(finish(-9));
    return true;
  }

  @override
  Stream<List<int>> get stdout => _out.stream;

  @override
  Stream<List<int>> get stderr => _err.stream;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  int get pid => 4791;

  @override
  IOSink get stdin => throw UnimplementedError();
}

typedef _FakeFfmpegScript =
    void Function(
      _FakeFfmpegProcess proc,
      Map<int, String> outputs,
      FakeAsync time,
    );

/// 支持观察式运行的假后端：每次 runWatched 起一个 [_FakeFfmpegProcess] 交给脚本驱动，
/// 由**真的** [watchFfmpegProcess] 按进度判活 / 响应取消。[run]（固定总超时）只记数。
class _ScriptedWatchedBackend
    implements ffmpeg.FfmpegBackend, FfmpegWatchedRunner {
  _ScriptedWatchedBackend(this.script);

  final _FakeFfmpegScript script;
  final List<List<String>> calls = <List<String>>[];
  Duration? elapsedAtExit;
  final List<_FakeFfmpegProcess> processes = <_FakeFfmpegProcess>[];
  int plainRunCount = 0;

  static Map<int, String> _outputs(List<String> args) {
    final Map<int, String> map = <int, String>{};
    for (int i = 0; i + 2 < args.length; i++) {
      if (args[i] != '-map') continue;
      final RegExpMatch? m = RegExp(r'^0:s:(\d+)$').firstMatch(args[i + 1]);
      if (m == null || args[i + 2].startsWith('-')) continue;
      map[int.parse(m.group(1)!)] = args[i + 2];
    }
    return map;
  }

  @override
  Future<ffmpeg.FfmpegRunResult> runWatched(
    List<String> args,
    FfmpegWatch watch,
  ) {
    calls.add(args);
    // Real file I/O stays outside the virtual clock. Install the actual
    // watcher before driving stdout. A late script cannot outlive tearDown.
    final ffmpeg.FfmpegRunResult result = fakeAsync((FakeAsync time) {
      final _FakeFfmpegProcess proc = _FakeFfmpegProcess();
      processes.add(proc);
      late final ffmpeg.FfmpegRunResult completed;
      unawaited(
        watchFfmpegProcess(
          proc,
          watch,
          executable: 'fake-ffmpeg',
          clock: () => DateTime.utc(2026).add(time.elapsed),
        ).then<void>((ffmpeg.FfmpegRunResult value) {
          elapsedAtExit = time.elapsed;
          completed = value;
        }),
      );
      script(proc, _outputs(args), time);
      time.flushMicrotasks();
      expect(time.periodicTimerCount, 0, reason: 'watchdog still running');
      return completed;
    });
    return Future<ffmpeg.FfmpegRunResult>.value(result);
  }

  @override
  Future<ffmpeg.FfmpegRunResult> run(
    List<String> args,
    Duration timeout,
  ) async {
    plainRunCount++;
    return const ffmpeg.FfmpegRunResult(returnCode: 1, output: 'unexpected');
  }

  @override
  Future<ffmpeg.FfmpegRunResult> runQuery(
    List<String> args,
    Duration timeout,
  ) => run(args, timeout);

  @override
  Future<ffmpeg.FfmpegRunResult> runProbe(
    List<String> args,
    Duration timeout,
  ) async => const ffmpeg.FfmpegRunResult(returnCode: 0, output: '');
}

/// 真 ffmpeg 的观察式运行，只是在 `-i` 前插 `-readrate 1`（按 1 倍速读，模拟慢读），
/// 让取消测试有一个确实在读文件的长进程可杀。
class _ReadrateCliBackend implements ffmpeg.FfmpegBackend, FfmpegWatchedRunner {
  const _ReadrateCliBackend(this.executable, this.onProgress);

  final void Function(Duration) onProgress;

  final String executable;

  @override
  Future<ffmpeg.FfmpegRunResult> runWatched(
    List<String> args,
    FfmpegWatch watch,
  ) {
    final int i = args.indexOf('-i');
    final List<String> slowed = <String>[
      ...args.sublist(0, i),
      '-readrate',
      '1',
      ...args.sublist(i),
    ];
    return runFfmpegWatchedProcess(
      executable,
      slowed,
      FfmpegWatch(
        stallTimeout: watch.stallTimeout,
        cancel: watch.cancel,
        onProgress: (Duration at) {
          watch.onProgress?.call(at);
          onProgress(at);
        },
      ),
    );
  }

  @override
  Future<ffmpeg.FfmpegRunResult> run(List<String> args, Duration timeout) =>
      throw UnsupportedError('watched only');

  @override
  Future<ffmpeg.FfmpegRunResult> runQuery(
    List<String> args,
    Duration timeout,
  ) => run(args, timeout);

  @override
  Future<ffmpeg.FfmpegRunResult> runProbe(
    List<String> args,
    Duration timeout,
  ) => run(args, timeout);
}

/// 合成一个带两条 srt 轨（相对序号 0/1）的 mkv。
Future<String> _muxSrtTracksMkv(
  String ff,
  Directory dir, {
  required int seconds,
}) async {
  final String a = '${dir.path}/mux_a.srt';
  final String b = '${dir.path}/mux_b.srt';
  File(a).writeAsStringSync('1\n00:00:00,500 --> 00:00:01,500\n一\n');
  File(b).writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\n二\n');
  final String out = '${dir.path}/mux_${seconds}s.mkv';
  final ProcessResult mux = await Process.run(ff, <String>[
    '-y',
    '-f',
    'lavfi',
    '-i',
    'color=black:s=64x64:d=$seconds:r=10',
    '-i',
    a,
    '-i',
    b,
    '-map',
    '0:v',
    '-map',
    '1',
    '-map',
    '2',
    '-c:v',
    'mpeg4',
    '-c:s',
    'srt',
    out,
  ]);
  if (mux.exitCode != 0) {
    throw StateError('mux failed: ${mux.stderr}');
  }
  return out;
}
