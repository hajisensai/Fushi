import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/mining/sentence_audio_format.dart'
    show SentenceAudioFormat;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/src/mining/immersion_capture.dart';
import 'package:fushi/src/mining/immersion_mining_engine.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart';

/// 真跑系统 ffmpeg 的集成验证（TODO-1000）：确认「GIF 制卡」媒体链路端到端可产出真 GIF +
/// 音频 + 静图，而不只是引擎的假抽取器逻辑。无 ffmpeg（FUSHI_FFMPEG 或 PATH 都没有）时整组
/// 跳过（CI 不带 ffmpeg 不误红）。素材由 ffmpeg 自己合成（testsrc + sine），不用本机的真实文件，
/// 所以不带 `realdata` 标签：有 ffmpeg 的机器都能跑，dist 按「起 ffmpeg」自动派给它们。桌面走系统 ffmpeg（`ffmpeg_backend` resolveFfmpegBackend）。
class _FakeRepo implements BaseAnkiRepository {
  @override
  Future<MiningFieldMappings?> effectiveFieldMappings({
    MiningRequestOverrides? overrides,
    ExistingNoteTarget? into,
  }) async => null;

  AnkiMiningContext? minedContext;

  /// 落卡那一刻封面 / 句子音频的字节数。引擎落卡后就删掉本张卡的私有临时目录
  /// （video-30），事后按路径量会扑空。
  int? coverLengthAtImport;
  int? audioLengthAtImport;

  static int? _lengthOf(String? path) =>
      path != null && File(path).existsSync() ? File(path).lengthSync() : null;

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    minedContext = context;
    coverLengthAtImport = _lengthOf(context.coverPath);
    audioLengthAtImport = _lengthOf(context.sentenceAudioPath);
    return const MineOutcome.success(
      note: AnkiNoteHandle(collection: 'test', noteId: 1),
    );
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

String? _ffmpegExe() {
  final String? override = Platform.environment['FUSHI_FFMPEG'];
  if (override != null && override.isNotEmpty) return override;
  try {
    final ProcessResult r = Process.runSync('ffmpeg', <String>['-version']);
    if (r.exitCode == 0) return 'ffmpeg';
  } catch (_) {}
  return null;
}

void main() {
  final String? ffmpeg = _ffmpegExe();

  group('ffmpeg mining media pipeline (real ffmpeg)', () {
    late Directory tmp;
    late String videoPath;

    setUpAll(() async {
      if (ffmpeg == null) return;
      tmp = await Directory.systemTemp.createTemp('immersion_ffmpeg');
      videoPath = '${tmp.path}/fixture.mp4';
      // testsrc 视频 + sine 音频，5s，320x240@15fps，H.264/AAC。
      final ProcessResult r = Process.runSync(ffmpeg, <String>[
        '-y',
        '-f',
        'lavfi',
        '-i',
        'testsrc=duration=5:size=320x240:rate=15',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:duration=5',
        '-c:v',
        'libx264',
        '-c:a',
        'aac',
        '-pix_fmt',
        'yuv420p',
        '-shortest',
        videoPath,
      ]);
      expect(r.exitCode, 0, reason: 'fixture encode failed: ${r.stderr}');
    });

    tearDownAll(() async {
      if (ffmpeg != null && tmp.existsSync()) {
        await tmp.delete(recursive: true);
      }
    });

    test('extractClipGifViaFfmpeg produces a real GIF', () async {
      final String? gif = await extractClipGifViaFfmpeg(
        inputPath: videoPath,
        startMs: 1000,
        endMs: 3000,
        outputPath: '${tmp.path}/clip.gif',
      );
      expect(gif, isNotNull);
      final List<int> bytes = File(gif!).readAsBytesSync();
      expect(bytes.length, greaterThan(100));
      // GIF87a / GIF89a magic.
      expect(String.fromCharCodes(bytes.take(3)), 'GIF');
    }, skip: ffmpeg == null ? 'ffmpeg unavailable' : false);

    test('extractAudioSegmentViaFfmpeg produces non-empty audio', () async {
      final String? audio = await extractAudioSegmentViaFfmpeg(
        inputPath: videoPath,
        startMs: 1000,
        endMs: 3000,
        outputPath: '${tmp.path}/clip.aac',
      );
      expect(audio, isNotNull);
      expect(File(audio!).lengthSync(), greaterThan(100));
    }, skip: ffmpeg == null ? 'ffmpeg unavailable' : false);

    test(
      'engine end-to-end: real GIF + audio -> mineEntry with cover+audio',
      () async {
        final _FakeRepo repo = _FakeRepo();
        final ImmersionMiningResult res = await ImmersionMiningEngine().mine(
          ImmersionMiningRequest(
            source: AnkiMiningSource.video,
            fields: const <String, String>{'expression': '走る'},
            mediaSource: videoPath,
            clipStartMs: 1000,
            clipEndMs: 3000,
            sentence: '走り出した。',
          ),
          compression: MiningMediaCompression.compressed,
          tempDir: tmp.path,
          repo: repo,
        );
        expect(res.aborted, isFalse);
        expect(repo.minedContext, isNotNull);
        expect(repo.minedContext!.coverPath, endsWith('.gif'));
        expect(repo.coverLengthAtImport, greaterThan(100));
        expect(
          repo.minedContext!.sentenceAudioPath,
          endsWith('immersion_audio.${SentenceAudioFormat.aac.extension}'),
        );
        expect(repo.audioLengthAtImport, greaterThan(100));
      },
      skip: ffmpeg == null ? 'ffmpeg unavailable' : false,
    );

    // Netflix GIF 路径：扩展录到的字幕片段（此处用 mp4 fixture 字节模拟）→ ffmpeg 转 GIF+音频。
    // ffmpeg 按内容识别封装，扩展名无关，故用现成 mp4 字节即可验证转码链路。
    test(
      'transcodeClipToCapture (netflix clip -> GIF + audio) via real ffmpeg',
      () async {
        final Uint8List clipBytes = File(videoPath).readAsBytesSync();
        final ImmersionCaptureResult cap = await transcodeClipToCapture(
          clipBytes,
          durationMs: 3000,
          compression: MiningMediaCompression.compressed,
          tempDir: tmp.path,
        );
        expect(cap.error, isNull, reason: cap.error ?? '');
        expect(cap.gifBytes, isNotNull);
        expect(String.fromCharCodes(cap.gifBytes!.take(3)), 'GIF');
        expect(cap.audioBytes, isNotNull);
        expect(cap.audioBytes!.length, greaterThan(100));
        // TODO-1217: the clip audio container is platform-aware. iOS produces an
        // MP4/M4A ('ftyp' box at offset 4); desktop/Android produce raw ADTS AAC
        // (the old desktop ffmpeg-min had no ipod muxer; the container choice is kept as the existing contract), whose first frame starts
        // with the 12-bit 0xFFF sync word.
        if (SentenceAudioFormat.aac.extension == 'm4a') {
          expect(String.fromCharCodes(cap.audioBytes!.skip(4).take(4)), 'ftyp');
        } else {
          expect(
            cap.audioBytes![0],
            0xFF,
            reason:
                'desktop/Android clip audio must be ADTS AAC (.aac), the '
                'container chosen since the old ffmpeg-min could only mux adts (TODO-1217).',
          );
          expect(
            cap.audioBytes![1] & 0xF0,
            0xF0,
            reason: 'ADTS sync word high nibble.',
          );
        }
      },
      skip: ffmpeg == null ? 'ffmpeg unavailable' : false,
    );
  });
}
