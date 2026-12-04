import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_duration_probe.dart';
import 'package:fushi/src/media/audiobook/audiobook_storage_platform.dart';
import 'package:fushi/src/media/import/audiobook_health_summary.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/media/audiobook/audiobook_cue_file_split.dart';

/// BUG-5829：导入时的音频时长探测先用 just_audio，探不出再用与导出同一份的 ffmpeg
/// 判据；两个都探不出才是 0（引擎据此报「cue 没能分到各文件」）。
void main() {
  group('probeAudiobookAudioDurationMs', () {
    test('just_audio 探得出：直接用它，不起 ffmpeg', () async {
      final List<String> fallbackCalls = <String>[];
      final int ms = await probeAudiobookAudioDurationMs(
        '/a/01.mp3',
        primary: (String path) async => 1234,
        fallback: (String path) async {
          fallbackCalls.add(path);
          return 9999;
        },
      );
      expect(ms, 1234);
      expect(fallbackCalls, isEmpty);
    });

    test('just_audio 探不出（0）：退到 ffmpeg', () async {
      final List<String> order = <String>[];
      final int ms = await probeAudiobookAudioDurationMs(
        '/a/01.opus',
        primary: (String path) async {
          order.add('just_audio');
          return 0;
        },
        fallback: (String path) async {
          order.add('ffmpeg');
          return 61500;
        },
      );
      expect(ms, 61500);
      expect(order, <String>['just_audio', 'ffmpeg']);
    });

    test('两个都探不出：0（不猜）', () async {
      expect(
        await probeAudiobookAudioDurationMs(
          '/a/x.mp3',
          primary: (String path) async => 0,
          fallback: (String path) async => null,
        ),
        0,
      );
      expect(
        await probeAudiobookAudioDurationMs(
          '/a/x.mp3',
          primary: (String path) async => 0,
          fallback: (String path) async => -5,
        ),
        0,
      );
    });

    test('ffmpeg 起不来（抛异常）：按探不出返回 0，不让导入失败', () async {
      expect(
        await probeAudiobookAudioDurationMs(
          '/a/x.mp3',
          primary: (String path) async => 0,
          fallback: (String path) async =>
              throw const FormatException('no ffmpeg'),
        ),
        0,
      );
    });
  });

  test('ffmpeg 时长判据：非 MP4 系取 `ffmpeg -i` 输出里的 Duration', () async {
    expect(
      await audioDurationMsFromFfmpegProbe(
        '/a/01.mp3',
        '  Duration: 00:01:02.50, start: 0.000000, bitrate: 128 kb/s\n'
            '  Stream #0:0: Audio: mp3, 44100 Hz, stereo, fltp, 128 kb/s\n',
      ),
      62500,
    );
    expect(await audioDurationMsFromFfmpegProbe('/a/01.mp3', 'junk'), isNull);
  });

  test('app 装配的时长探测就是这一个函数（导入 / 导出不再各写一份）', () {
    final Future<int> Function(String path)? before =
        AudiobookStorage.audioDurationProbeMs;
    addTearDown(() => AudiobookStorage.audioDurationProbeMs = before);
    installAudiobookStoragePlatform();
    expect(
      AudiobookStorage.audioDurationProbeMs,
      probeAudiobookAudioDurationMs,
    );
  });

  test('summarizeCuesNotSplit：提示里列出探不出时长的文件名', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    LocaleSettings.setLocaleRaw('en');
    const CueFileSplitFailed failed = CueFileSplitFailed(
      cues: <AudioCue>[],
      audioPaths: <String>['/b/01.mp3', '/b/02.mp3', '/b/03.mp3'],
      unprobedAudioPaths: <String>['/b/02.mp3', '/b/03.mp3'],
    );
    final String msg = summarizeCuesNotSplit(failed);
    expect(msg, contains('02.mp3, 03.mp3'));
    expect(msg, isNot(contains('/b/')));
  });
}
