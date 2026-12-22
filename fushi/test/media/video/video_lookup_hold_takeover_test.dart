import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/playback/playback_hold_set.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/web_video_bridge.dart';
import 'package:fushi/src/media/video/web_video_platform_player.dart';
import 'package:fushi_audio/fushi_audio.dart';

import '../../helpers/source_guard.dart';
import '../../pages/video_fushi_page_source_corpus.dart';

/// 收起查词后续不续播（反馈 3g6YdW5W91）：只有查词自己停下的播放才续，用户停的不续。
///
/// 真 [VideoPlayerController]（网页后端，JS 命令即刻回报播放态）接真 [PlaybackHoldSet]，
/// 接法与视频页相同：`onUserPlaybackStart` = `surrender`。
class _Rig {
  _Rig(this.controller, this.platform, this.holds);

  final VideoPlayerController controller;
  final WebVideoPlatformPlayer platform;
  final PlaybackHoldSet holds;

  void lookUp() => holds.acquire(PlaybackHoldReason.lookup, pause: true);
  void closeLookup() => holds.release(PlaybackHoldReason.lookup);
}

WebVideoPlaybackState _state({required bool paused, int pos = 120000}) =>
    parseWebVideoStatePayload(<String, Object?>{
      'type': 'state',
      'href': 'https://www.netflix.com/watch/1',
      'videoKey': 'nf-1',
      'hasVideo': true,
      't': pos,
      'paused': paused,
      'dur': 600000,
      'vw': 1920,
      'vh': 1080,
      'rate': 1,
      'fs': false,
      'title': 't',
    })!;

Future<_Rig> _open(WidgetTester tester, {required bool playing}) async {
  late final WebVideoPlatformPlayer platform;
  platform = WebVideoPlatformPlayer(
    evaluate: (String js) async {
      if (js.contains('__fushiWebVideo.play()')) {
        platform.applySnapshot(_state(paused: false));
      } else if (js.contains('__fushiWebVideo.pause()')) {
        platform.applySnapshot(_state(paused: true));
      }
      return null;
    },
  );
  final VideoPlayerController controller = VideoPlayerController();
  await controller.loadWeb(
    platform: platform,
    bookUid: 'video/stream/nf:1',
    pageUrl: 'https://www.netflix.com/watch/1',
  );
  platform.applySnapshot(_state(paused: !playing));
  await _settle(tester);
  final PlaybackHoldSet holds = PlaybackHoldSet(
    CallbackPlaybackHoldTarget(
      isPlaying: () => controller.isPlaying,
      isAtNaturalEnd: () => controller.isAtNaturalEnd,
      pause: () => unawaited(controller.pause()),
      resume: () => unawaited(controller.resumePlayback()),
    ),
  );
  controller.onUserPlaybackStart = holds.surrender;
  expect(controller.isPlaying, playing);
  return _Rig(controller, platform, holds);
}

Future<void> _settle(WidgetTester tester) =>
    tester.pump(const Duration(milliseconds: 50));

Future<void> _close(WidgetTester tester, _Rig rig) async {
  rig.controller.dispose();
  await tester.pump(const Duration(seconds: 3));
}

void main() {
  testWidgets('查词前在播：收起后续播', (WidgetTester tester) async {
    final _Rig rig = await _open(tester, playing: true);
    rig.lookUp();
    await _settle(tester);
    expect(rig.controller.isPlaying, isFalse);
    rig.closeLookup();
    await _settle(tester);
    expect(rig.controller.isPlaying, isTrue);
    await _close(tester, rig);
  });

  testWidgets('查词前用户已暂停：收起后仍暂停', (WidgetTester tester) async {
    final _Rig rig = await _open(tester, playing: false);
    rig.lookUp();
    await _settle(tester);
    rig.closeLookup();
    await _settle(tester);
    expect(rig.controller.isPlaying, isFalse);
    await _close(tester, rig);
  });

  testWidgets('连续查词 / 浮层嵌套：每次再查都不改变原来那笔账，最后收起才续播', (WidgetTester tester) async {
    final _Rig rig = await _open(tester, playing: true);
    rig.lookUp();
    await _settle(tester);
    rig.lookUp();
    rig.lookUp();
    await _settle(tester);
    expect(rig.controller.isPlaying, isFalse);
    rig.closeLookup();
    await _settle(tester);
    expect(rig.controller.isPlaying, isTrue);
    await _close(tester, rig);
  });

  final Map<String, Future<void> Function(_Rig)> userStarts =
      <String, Future<void> Function(_Rig)>{
        '播放键（play）': (_Rig r) => r.controller.play(),
        '播放暂停切换（playOrPause）': (_Rig r) => r.controller.playOrPause(),
        // media_kit 控制条按钮、站点自己的播放键都不经控制器。
        '绕过控制器的起播': (_Rig r) async =>
            r.platform.applySnapshot(_state(paused: false)),
      };
  for (final MapEntry<String, Future<void> Function(_Rig)> start
      in userStarts.entries) {
    testWidgets('查词中途用户用${start.key}起播、又自己暂停：收起后不续播', (
      WidgetTester tester,
    ) async {
      final _Rig rig = await _open(tester, playing: true);
      rig.lookUp();
      await _settle(tester);
      await start.value(rig);
      await _settle(tester);
      expect(rig.controller.isPlaying, isTrue);
      await rig.controller.pause();
      await _settle(tester);
      rig.closeLookup();
      await _settle(tester);
      expect(rig.controller.isPlaying, isFalse);
      await _close(tester, rig);
    });
  }

  testWidgets('查词中途用户起播、不再暂停：收起后照常在播', (WidgetTester tester) async {
    final _Rig rig = await _open(tester, playing: true);
    rig.lookUp();
    await _settle(tester);
    await rig.controller.play();
    await _settle(tester);
    rig.closeLookup();
    await _settle(tester);
    expect(rig.controller.isPlaying, isTrue);
    await _close(tester, rig);
  });

  testWidgets('用户起播后又查下一个词：这次是查词停的，收起续播', (WidgetTester tester) async {
    final _Rig rig = await _open(tester, playing: false);
    rig.lookUp();
    await rig.controller.play();
    await _settle(tester);
    rig.lookUp();
    await _settle(tester);
    expect(rig.controller.isPlaying, isFalse);
    rig.closeLookup();
    await _settle(tester);
    expect(rig.controller.isPlaying, isTrue);
    await _close(tester, rig);
  });

  testWidgets('浮层里「重播本句」是试听，不算用户接管：停下后收起照常续播', (WidgetTester tester) async {
    final _Rig rig = await _open(tester, playing: true);
    final AudioCue cue = AudioCue()
      ..bookKey = 'b'
      ..chapterHref = 'ch'
      ..sentenceIndex = 0
      ..textFragmentId = '#s1'
      ..text = '字幕'
      ..startMs = 119000
      ..endMs = 125000
      ..audioFileIndex = 0;
    rig.controller.setCues(<AudioCue>[cue]);
    rig.lookUp();
    await _settle(tester);
    unawaited(rig.controller.replayCue(cue));
    await _settle(tester);
    expect(rig.controller.isPlaying, isTrue);
    await rig.controller.pause();
    await _settle(tester);
    rig.closeLookup();
    await _settle(tester);
    expect(rig.controller.isPlaying, isTrue);
    await _close(tester, rig);
  });

  for (final (
        String name,
        Future<void> Function(_Rig) start,
        Future<void> Function(_Rig) stop,
      )
      in <(String, Future<void> Function(_Rig), Future<void> Function(_Rig))>[
        (
          'playRangeMs',
          (_Rig r) async => unawaited(r.controller.playRangeMs(119000, 125000)),
          (_Rig r) => r.controller.stopPlayRange(),
        ),
        (
          'previewRangeMs',
          (_Rig r) async =>
              unawaited(r.controller.previewRangeMs(119000, 125000)),
          (_Rig r) => r.controller.endRangePreview(),
        ),
      ]) {
    testWidgets('浮层里制卡试听（$name）不算用户接管：停下后收起照常续播', (WidgetTester tester) async {
      final _Rig rig = await _open(tester, playing: true);
      rig.lookUp();
      await _settle(tester);
      expect(rig.controller.isPlaying, isFalse);
      await start(rig);
      await _settle(tester);
      expect(rig.controller.isPlaying, isTrue, reason: '试听已起播');
      unawaited(stop(rig));
      await _settle(tester);
      expect(rig.controller.isPlaying, isFalse);
      rig.closeLookup();
      await _settle(tester);
      expect(rig.controller.isPlaying, isTrue);
      await _close(tester, rig);
    });
  }

  test('视频页接线：起播回调销账；明确的「暂停」命令也销账', () {
    final String page = readVideoFushiSource();
    expect(
      page,
      contains('controller.onUserPlaybackStart = _playbackHolds.surrender;'),
    );
    expect(
      methodBody(page, 'void _pauseByUser('),
      contains('_playbackHolds.surrender();'),
    );
    expect(page, contains('_runWhenImmersiveAllowsShortcuts(_pauseByUser)'));
    expect(page, contains('_state._pauseByUser();'));
  });
}
