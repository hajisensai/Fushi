import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:media_kit/media_kit.dart';
import 'package:test/test.dart';

import '../helpers/real_until.dart';

/// BUG-6302（反馈 cohf4zEAoF）：libmpv 默认自动加载媒体旁边同名的字幕 / 封面，FFmpeg 认不出的 lrc
/// （网易云导出的开头是 JSON）报 `Can not open external file`，被当成歌曲播放失败。media_kit 补丁让
/// 每个播放器建出来就不自动挂外部文件，音乐、just_audio（有声书 / 试听 / 朗读）与视频实例一并覆盖。
///
/// 需要真实 libmpv：`FUSHI_TEST_LIBMPV` 指向 libmpv-2.dll，或先构建 Windows Debug。
String? _libmpvPath() {
  final String? override = Platform.environment['FUSHI_TEST_LIBMPV'];
  final String path = override ?? 'build/windows/x64/runner/Debug/libmpv-2.dll';
  return File(path).existsSync() ? File(path).absolute.path : null;
}

void main() {
  final String? libmpv = _libmpvPath();

  test('补丁：建播放器时关掉字幕与封面自动加载', () {
    final String source = File(
      '../ci/patches/hosted/media_kit-1.2.6/lib/src/player/native/player/real.dart',
    ).readAsStringSync();
    expect(source, contains("'sub-auto': 'no'"));
    expect(source, contains("'cover-art-auto': 'no'"));
  });

  test(
    '同名 JSON 开头的 lrc / 坏封面：不加载、不报错，照常播完',
    () async {
      MediaKit.ensureInitialized(libmpv: libmpv);
      final Directory dir = Directory.systemTemp.createTempSync(
        'fushi_sidecar_',
      );
      final String song = '${dir.path}${Platform.pathSeparator}song.flac';
      final FfmpegRunResult r = await resolveFfmpegBackend().run(<String>[
        '-y',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:sample_rate=44100:duration=1',
        song,
      ], const Duration(seconds: 60));
      if (!r.isSuccess) throw StateError('ffmpeg failed: ${r.failureSummary}');
      File(
        '${dir.path}/song.lrc',
      ).writeAsStringSync('{"t":0,"c":[{"tx":"a"}]}\n[00:00.10]b\n');
      File('${dir.path}/song.jpg').writeAsStringSync('not an image');
      final Player player = Player();
      final List<String> errors = <String>[];
      final StreamSubscription<String> sub = player.stream.error.listen(
        errors.add,
      );
      bool done = false;
      final StreamSubscription<bool> completed = player.stream.completed.listen(
        (bool c) => done |= c,
      );
      try {
        await (player.platform! as NativePlayer).setProperty('ao', 'null');
        await player.open(Media(song));
        // 屏障：播完之前，加载同名文件的报错都已发出（断言的是没有报错）。
        await untilReal(() => done, what: 'song.flac finishes');
        expect(errors, isEmpty);
      } finally {
        await sub.cancel();
        await completed.cancel();
        await player.dispose();
        dir.deleteSync(recursive: true);
      }
    },
    skip: libmpv == null
        ? 'Build Windows Debug or set FUSHI_TEST_LIBMPV to libmpv-2.dll'
        : null,
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
