import 'dart:io';

import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:media_kit/media_kit.dart';
import 'package:test/test.dart';

import '../helpers/bundled_libmpv.dart';
import '../helpers/real_until.dart';

/// BUG-7081：播放不经 `Player.seek` / `Player.open` 离开片尾时，`PlayerState.completed`
/// 必须跟着 libmpv 的 `eof-reached` 回到 false。
///
/// 原盘菜单是一段 1 秒的片段：放完停在片尾、mpv 不暂停；选正片后由光盘 VM 直接切标题，
/// media_kit 没有任何一次 seek / open 可以清状态。completed 卡在 true 时，下一次按暂停
/// 会被当成「播完重看」先 seek 到 0。这里用真 libmpv 造同样的状态：`keep-open-pause=no`
/// （片尾不暂停）+ 原始 `seek` 命令（绕过 `Player.seek`）。
Future<File> _makeClip(Directory dir) async {
  final String out = '${dir.path}${Platform.pathSeparator}eof_left.mp4';
  final FfmpegRunResult r = await resolveFfmpegBackend().run(<String>[
    '-y',
    '-f',
    'lavfi',
    '-i',
    'testsrc=size=320x240:rate=30',
    '-t',
    '20',
    '-g',
    '30',
    '-c:v',
    'mpeg4',
    out,
  ], const Duration(seconds: 60));
  if (!r.isSuccess) throw StateError('ffmpeg failed: ${r.failureSummary}');
  return File(out);
}

Future<void> _until(bool Function() condition, String what) => untilReal(
  condition,
  what: what,
  interval: const Duration(milliseconds: 10),
);

/// 打开 [clip] 并放到片尾；[pauseAtEnd] 对应 mpv 的 `keep-open-pause`。
Future<Player> _playToEnd(File clip, {required bool pauseAtEnd}) async {
  final Player player = Player();
  final dynamic native = player.platform;
  await native.setProperty('vo', 'null');
  await native.setProperty('ao', 'null');
  await native.setProperty('keep-open-pause', pauseAtEnd ? 'yes' : 'no');
  await player.open(Media(clip.absolute.path));
  await native.setProperty('vid', 'auto');
  await _until(() => player.state.duration > Duration.zero, '媒体打开');
  await player.seek(const Duration(seconds: 19));
  await _until(() => player.state.completed, '放到片尾');
  return player;
}

void main() {
  final String? skip = Platform.isWindows
      ? null
      : '随包 libmpv 只有 Windows 版能在测试进程里直接加载';
  late Directory dir;
  late File clip;

  setUpAll(() async {
    if (skip != null) return;
    ensureBundledLibmpv();
    dir = Directory.systemTemp.createTempSync('fushi_eof_left_');
    clip = await _makeClip(dir);
  });

  tearDownAll(() {
    if (skip != null) return;
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // libmpv may still hold the clip for a moment after dispose.
    }
  });

  test('片尾没暂停、播放自己离开片尾后：按暂停停在原处，不回 0', () async {
    final Player player = await _playToEnd(clip, pauseAtEnd: false);
    final dynamic native = player.platform;
    try {
      expect(player.state.playing, isFalse);
      await native.command(<String>['seek', '5', 'absolute']);
      await _until(() => !player.state.completed, 'completed 随 eof-reached 复位');
      expect(player.state.playing, isTrue, reason: 'mpv 一直没暂停，正在播');

      await player.playOrPause();
      expect(player.state.playing, isFalse);
      expect(await native.getProperty('pause'), 'yes');
      expect(
        double.parse(await native.getProperty('time-pos') as String),
        inInclusiveRange(4.5, 15),
      );
    } finally {
      await player.dispose();
    }
  }, skip: skip);

  test('片尾已暂停、离开片尾后：仍是暂停，按播放从原处继续', () async {
    final Player player = await _playToEnd(clip, pauseAtEnd: true);
    final dynamic native = player.platform;
    try {
      await native.command(<String>['seek', '5', 'absolute']);
      await _until(() => !player.state.completed, 'completed 随 eof-reached 复位');
      expect(player.state.playing, isFalse);

      await player.play();
      expect(
        double.parse(await native.getProperty('time-pos') as String),
        inInclusiveRange(4.5, 15),
      );
    } finally {
      await player.dispose();
    }
  }, skip: skip);

  test('真停在片尾时按播放仍是从头重看', () async {
    final Player player = await _playToEnd(clip, pauseAtEnd: true);
    try {
      await player.play();
      await _until(
        () =>
            !player.state.completed &&
            player.state.playing &&
            player.state.position < const Duration(seconds: 5),
        '从头重看',
      );
    } finally {
      await player.dispose();
    }
  }, skip: skip);
}
