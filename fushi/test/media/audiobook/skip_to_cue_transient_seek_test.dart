import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/video/seek_tracker.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

import 'support/gated_just_audio_platform.dart';
import '../../helpers/best_known_position.dart';

/// BUG-061 / 3798 / 5630：有声书的 seek 落地只认平台回报（just_audio 的 seek
/// Future 恰在落地时完成），不再从位置去猜「到没到」。
///
/// 落地前播放器吐的是 seek 之前的位置（`preload:false` 下跨文件 seek 先异步载入
/// 目标文件，桌面后端载入时还从 0 报起）；落地前的任何 tick 都不能推进 cue、跨章、
/// 落库。落地之后的 tick 是真实位置，照常跟随——不再有「位置到目标附近才放行」
/// 的容差窗，也就没有暂停态下旧位置恰好落进窗内被误判落定（跳两次）的形状。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late GatedJustAudioPlatform platform;
  setUp(() => platform = installGatedJustAudioPlatform());

  List<AudioCue> cues() => <AudioCue>[
    gatedTestCue(0),
    gatedTestCue(1000),
    gatedTestCue(2000),
    gatedTestCue(3000),
  ];

  test('落地前的 tick（seek 之前的位置）不推进 cue、不落库；落地后写入目标句', () async {
    final (AudiobookPlayerController c, GatedAudioPlayer player) =
        await loadGatedController(platform, cues());
    final List<int> writes = <int>[];
    c.onPositionWrite = (String _, int ms) async => writes.add(ms);
    player.holdSeeks = true;

    final Future<void> skip = c.skipToCue(c.chapterCuesSnapshot[2]);
    await Future<void>.delayed(Duration.zero);
    expect(player.heldSeeks, 1);
    expect(c.pendingSeekKindForTesting, SeekKind.cue);

    // 落地前：旧位置（cue0 末尾 / 0 / 比目标还高的 cue3）都只是 seek 之前的值。
    for (final int stale in <int>[800, 0, 3100]) {
      c.debugUpdateCueForPosition(stale);
      expect(
        c.currentCue?.startMs,
        0,
        reason: 'stale tick $stale moved the cue',
      );
    }
    expect(writes, isEmpty);

    player.landNextSeek();
    await skip;
    expect(c.pendingSeekKindForTesting, isNull);
    expect(c.currentCue?.startMs, 2000);

    // 落地后的 tick 是真实位置：照常跟随。
    c.debugUpdateCueForPosition(3100);
    expect(c.currentCue?.startMs, 3000);
  });

  test('连按下一句及反向上句都从最近意图推进，旧回执不改变高亮', () async {
    final (AudiobookPlayerController c, GatedAudioPlayer player) =
        await loadGatedController(platform, cues());
    player.holdSeeks = true;
    final List<Future<void>> jumps = <Future<void>>[
      c.skipToNextCue(),
      c.skipToNextCue(),
      c.skipToPrevCue(),
    ];
    await Future<void>.delayed(Duration.zero);
    expect(player.seeks.reversed.take(3), <int>[1000, 2000, 1000]);
    for (int i = 0; i < jumps.length; i++) {
      expect(c.currentCue?.startMs, 0);
      player.landNextSeek();
      await jumps[i];
    }
    expect(c.currentCue?.startMs, 1000);
  });

  test('试听末句超过末轨时长，completed 后只回原位一次', () async {
    final (AudiobookPlayerController c, GatedAudioPlayer player) =
        await loadGatedController(platform, cues());
    await c.restoreToFileOffset(fileIndex: 0, positionMs: 700);
    await c.playCueOnce(gatedTestCue(99500));
    await Future<void>.delayed(Duration.zero);
    final int before = player.seeks.length;
    player.emit(state: ProcessingStateMessage.completed, positionMs: 100000);
    await Future<void>.delayed(Duration.zero);
    expect(c.coordinator.cueOncePreview, isNull);
    expect(player.seeks.skip(before), <int>[700]);
    expect(c.isPlaying, isFalse);
  });

  test('被新 seek 顶替的旧 seek 晚落地，收不掉新的那条', () async {
    final (AudiobookPlayerController c, GatedAudioPlayer player) =
        await loadGatedController(platform, cues());
    player.holdSeeks = true;

    final Future<void> first = c.skipToCue(c.chapterCuesSnapshot[1]);
    await Future<void>.delayed(Duration.zero);
    final Future<void> second = c.skipToCue(c.chapterCuesSnapshot[3]);
    await Future<void>.delayed(Duration.zero);
    expect(player.heldSeeks, 2);

    player.landNextSeek();
    await first;
    expect(
      c.pendingSeekKindForTesting,
      SeekKind.cue,
      reason: 'the superseded seek landing must not settle the newer one',
    );
    c.debugUpdateCueForPosition(1100);
    expect(c.currentCue?.startMs, isNot(1000));

    player.landNextSeek();
    await second;
    expect(c.pendingSeekKindForTesting, isNull);
    expect(c.currentCue?.startMs, 3000);
  });

  test('平台 seek 抛错：在途记录收场、错误交给调用方', () async {
    final (AudiobookPlayerController c, GatedAudioPlayer player) =
        await loadGatedController(platform, cues());
    player.holdSeeks = true;

    final Future<void> skip = c.skipToCue(c.chapterCuesSnapshot[2]);
    await Future<void>.delayed(Duration.zero);
    player.failNextSeek();
    await expectLater(skip, throwsA(isA<Object>()));
    expect(c.pendingSeekKindForTesting, isNull);
  });

  test('按位置的 seek 在途时对外位置报目标；落地后报平台位置', () async {
    final (AudiobookPlayerController c, GatedAudioPlayer player) =
        await loadGatedController(platform, cues());
    player.holdSeeks = true;

    final Future<void> seek = c.seekMs(2500);
    await Future<void>.delayed(Duration.zero);
    expect(c.pendingSeekKindForTesting, SeekKind.plain);
    expect(bestKnownMs(c.currentFilePosition)!, 2500);
    expect(bestKnownMs(c.globalPosition)!, 2500);

    player.landNextSeek();
    await seek;
    expect(c.pendingSeekKindForTesting, isNull);
    c.debugUpdateCueForPosition(2500);
    expect(c.currentCue?.startMs, 2000);
  });

  test('整本播完（进入 completed）：平台不会再回这次 seek，在途记录按失败收场', () async {
    final (AudiobookPlayerController c, GatedAudioPlayer player) =
        await loadGatedController(platform, cues());
    player.holdSeeks = true;

    unawaited(c.skipToCue(c.chapterCuesSnapshot[2]));
    await Future<void>.delayed(Duration.zero);
    expect(c.pendingSeekKindForTesting, SeekKind.cue);

    player.emit(state: ProcessingStateMessage.completed, positionMs: 4000);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(c.pendingSeekKindForTesting, isNull);
  });

  test('平台还在 loading：just_audio 会丢掉 seek，所以等它离开 loading 再下发', () async {
    final (AudiobookPlayerController c, GatedAudioPlayer player) =
        await loadGatedController(platform, cues());
    player.emit(state: ProcessingStateMessage.loading);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final int before = player.seeks.length;

    final Future<void> skip = c.skipToCue(c.chapterCuesSnapshot[2]);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(player.seeks.length, before, reason: 'sent while loading');
    expect(c.pendingSeekKindForTesting, SeekKind.cue);

    player.emit(state: ProcessingStateMessage.ready);
    await skip;
    expect(player.seeks.length, before + 1);
    expect(player.seeks.last, 2000);
    expect(c.pendingSeekKindForTesting, isNull);
    expect(c.currentCue?.startMs, 2000);
  });
}
