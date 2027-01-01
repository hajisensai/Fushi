// 音乐「要不要暂停 / 切换 / 按住」一律读引擎的播放意图（playIntent：按键那一刻同步
// 落地，打开在途时就是「落定后要不要出声」），不读「真在出声」的 isPlaying：从停着的
// 状态点开新曲（取流中）或起播命令还没回来时 isPlaying 为假，按它判的按住 / 被抢 /
// toggle 会漏掉这次起播，落定后照样出声。
// 真 MusicSession + 真引擎 + 可卡住取流 / 起播的假后端。
import 'dart:async';

import 'package:fushi_core/fushi_core.dart' show StatCalendar;
import 'package:audio_session/audio_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugins.dart';
import 'package:fushi/src/media/playback/playback_hold_set.dart';
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/utils/misc/fushi_audio_handler.dart'
    show MediaPlayIntent;

const StatCalendar _kCal = StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

class _Backend implements MusicOutputBackend {
  /// 卡住下一次 [openPair]（取流中）。
  Completer<void>? holdOpen;

  /// 卡住下一次 [play]（后端起播中）。
  Completer<void>? holdPlay;

  /// 卡住下一次 [pause]（后端暂停中）。
  Completer<void>? holdPause;

  int plays = 0;
  int pauses = 0;
  final List<bool> openPlays = <bool>[];
  final List<Duration> seeks = <Duration>[];

  final StreamController<MusicBackendEvent> controller =
      StreamController<MusicBackendEvent>.broadcast(sync: true);

  @override
  Stream<MusicBackendEvent> get events => controller.stream;

  @override
  Future<void> applySettings(MusicOutputSettings settings) async {}

  @override
  Future<void> openPair(
    MusicPlayItem current,
    MusicPlayItem? next, {
    required bool play,
    MusicTransition transition = MusicTransition.gapless,
    Duration startAt = Duration.zero,
  }) async {
    openPlays.add(play);
    final Completer<void>? h = holdOpen;
    holdOpen = null;
    if (h != null) await h.future;
  }

  @override
  Future<void> replaceNext(
    MusicPlayItem? next, {
    MusicTransition transition = MusicTransition.gapless,
  }) async {}

  @override
  Future<void> play() async {
    plays++;
    final Completer<void>? h = holdPlay;
    holdPlay = null;
    if (h != null) await h.future;
  }

  @override
  Future<void> pause() async {
    pauses++;
    final Completer<void>? h = holdPause;
    holdPause = null;
    if (h != null) await h.future;
  }

  @override
  Future<void> seek(Duration position) async => seeks.add(position);

  @override
  Future<void> setAbLoop(Duration? a, Duration? b) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}

  @override
  Future<MusicSignalPathSnapshot?> readSignalPath() async => null;

  @override
  Future<List<MusicAudioDevice>> listAudioDevices() async =>
      const <MusicAudioDevice>[];
}

MusicPlayItem _plugin(String id) => MusicPlayItem(
  trackUid: 'p-$id',
  path: musicPluginTrackPath('demo', id),
  title: id,
  durationMs: 240000,
);

AudiobookSession _audiobook() => AudiobookSession(
  audioHandler: () => null,
  showFloatingLyric: () => false,
  showMediaNotification: () => false,
  floatingLyricVisibleLines: () => 1,
  floatingLyricStyle: () => const FloatingLyricStyle(
    fontSize: 16,
    textColor: 0,
    bgColor: 0,
    buttonTextColor: 0,
    buttonBgColor: 0,
    highlightColor: 0,
    activeColor: 0,
  ),
  floatingLyricClickLookup: () => false,
  onFloatingLyricLookup: (_, __, ___) {},
  controlStreams: const AudioControlStreams(
    playIntentStream: Stream<MediaPlayIntent>.empty(),
    seekStream: Stream<Duration>.empty(),
    skipNextStream: Stream<void>.empty(),
    skipPreviousStream: Stream<void>.empty(),
    toggleFloatingLyricStream: Stream<void>.empty(),
  ),
  database: () => null,
  statCalendar: () => _kCal,
  studyIdleTimeout: () => const Duration(minutes: 10),
);

Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel audioSessionChannel = MethodChannel(
    'com.ryanheise.audio_session',
  );

  late _Backend backend;
  late AudioController audio;
  late MusicSession session;
  MusicPlayerEngine engine() => session.engine;

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioSessionChannel, (_) async => null);
    backend = _Backend();
    audio = AudioController();
    session = MusicSession(
      engine: MusicPlayerEngine(backendFactory: () => backend),
      audio: audio,
      hasSystemMediaSession: false,
      audiobook: _audiobook(),
      database: () => null,
      showMediaNotification: () => false,
    );
  });

  tearDown(() {
    session.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioSessionChannel, null);
  });

  /// 从停着的状态点开新曲，卡在取流中：isPlaying 为假、意图为真。
  Future<(Completer<void>, Future<void>)> openWhileStopped() async {
    final Completer<void> hold = backend.holdOpen = Completer<void>();
    final Future<void> queued = engine().playQueue(<MusicPlayItem>[
      _plugin('a'),
    ]);
    await _flush();
    expect(engine().resolving, isTrue);
    expect(engine().isPlaying, isFalse, reason: '取流中还没出声');
    expect(engine().playIntent, isTrue, reason: '落定后要出声');
    return (hold, queued);
  }

  group('按住看播放意图', () {
    test('取流中 acquire(audioInterruption)：落定后不出声，release 后出声', () async {
      final (Completer<void> hold, Future<void> queued) =
          await openWhileStopped();
      expect(
        session.holds.acquire(
          PlaybackHoldReason.audioInterruption,
          pause: true,
        ),
        isTrue,
        reason: '取流中的打开也要按住、欠续播',
      );
      expect(session.holds.resumeOwed, isTrue);
      hold.complete();
      await queued;
      await _flush();

      expect(backend.openPlays.single, isTrue);
      expect(backend.pauses, 1, reason: '后端按打开时的「播放」起播了，落定后停回暂停');
      expect(engine().isPlaying, isFalse);

      expect(
        session.holds.release(PlaybackHoldReason.audioInterruption),
        isTrue,
      );
      await _flush();
      expect(backend.plays, 1);
      expect(engine().isPlaying, isTrue);
    });

    test('系统打断走 applyAudioInterruption 同一份按住', () async {
      final (Completer<void> hold, Future<void> queued) =
          await openWhileStopped();
      applyAudioInterruption(
        session.holds,
        AudioInterruptionEvent(true, AudioInterruptionType.pause),
      );
      hold.complete();
      await queued;
      await _flush();
      expect(engine().isPlaying, isFalse);

      applyAudioInterruption(
        session.holds,
        AudioInterruptionEvent(false, AudioInterruptionType.pause),
      );
      await _flush();
      expect(engine().isPlaying, isTrue);
    });
  });

  test('取流中媒体会话被另一方认领：音乐落定后不出声', () async {
    final (Completer<void> hold, Future<void> queued) =
        await openWhileStopped();
    audio.claimSession(MediaSessionOwner.audiobook);
    expect(engine().playIntent, isFalse);
    hold.complete();
    await queued;
    await _flush();
    expect(backend.pauses, 1);
    expect(engine().isPlaying, isFalse);
  });

  group('togglePlayPause 读意图', () {
    test('取流中 toggle：暂停这次打开，落定后不出声', () async {
      final (Completer<void> hold, Future<void> queued) =
          await openWhileStopped();
      await engine().togglePlayPause();
      expect(engine().playIntent, isFalse);
      hold.complete();
      await queued;
      await _flush();
      expect(backend.plays, 0);
      expect(engine().isPlaying, isFalse);
    });

    test('取流中 toggle 两次：回到要出声，落定后照常出声', () async {
      final (Completer<void> hold, Future<void> queued) =
          await openWhileStopped();
      await engine().togglePlayPause();
      await engine().togglePlayPause();
      hold.complete();
      await queued;
      expect(backend.pauses, 0);
      expect(engine().isPlaying, isTrue);
    });
  });

  group('出声 / 暂停续体按最新意图落定', () {
    test('同首续播：等后端起播期间按了暂停，不写回「在播」', () async {
      await engine().playQueue(<MusicPlayItem>[_plugin('a')]);
      await engine().pause();
      expect(engine().isPlaying, isFalse);

      final Completer<void> hold = backend.holdPlay = Completer<void>();
      final Future<void> playing = engine().play();
      await _flush();
      await engine().pause();
      hold.complete();
      await playing;

      expect(engine().isPlaying, isFalse);
      expect(engine().playIntent, isFalse);
    });

    test('同首暂停：等后端暂停期间又按了播放，不把「在播」清掉', () async {
      await engine().playQueue(<MusicPlayItem>[_plugin('a')]);
      expect(engine().isPlaying, isTrue);

      final Completer<void> hold = backend.holdPause = Completer<void>();
      final Future<void> pausing = engine().pause();
      await _flush();
      await engine().play();
      hold.complete();
      await pausing;

      expect(engine().isPlaying, isTrue);
    });

    test('不出声的重开落定后补出声：等后端起播期间按了暂停，不写回「在播」', () async {
      await engine().playQueue(<MusicPlayItem>[_plugin('a')]);
      backend.controller.add(const MusicBackendCompleted());
      final Completer<void> hold = backend.holdOpen = Completer<void>();
      final Future<void> seeked = engine().seek(const Duration(seconds: 5));
      await _flush();
      expect(engine().resolving, isTrue);
      await engine().play();
      final Completer<void> playHold = backend.holdPlay = Completer<void>();
      hold.complete();
      await _flush();
      expect(backend.plays, 1, reason: '落定后已向后端起播，卡在起播中');
      await engine().pause();
      playHold.complete();
      await seeked;

      expect(engine().isPlaying, isFalse);
      expect(engine().playIntent, isFalse);
    });
  });

  // 复审 wave1j：意图在按键那一刻同步落地，不等后端起播 / 暂停回来。
  group('意图按键即落地', () {
    test(
      '同首 play() 卡在后端起播时 acquire(audioInterruption)：落定后不出声，release 后出声',
      () async {
        await engine().playQueue(<MusicPlayItem>[_plugin('a')]);
        await engine().pause();
        expect(backend.pauses, 1);

        final Completer<void> hold = backend.holdPlay = Completer<void>();
        final Future<void> playing = engine().play();
        await _flush();
        expect(engine().isPlaying, isFalse, reason: '起播命令还没回来');
        expect(engine().playIntent, isTrue, reason: '按下播放那一刻意图就是「要播」');

        expect(
          session.holds.acquire(
            PlaybackHoldReason.audioInterruption,
            pause: true,
          ),
          isTrue,
          reason: '起播在途也要按住、欠续播',
        );
        expect(session.holds.resumeOwed, isTrue);
        await _flush();
        expect(backend.pauses, 2, reason: '按住发了暂停，排在起播之后');
        hold.complete();
        await playing;
        await _flush();
        expect(engine().isPlaying, isFalse, reason: '起播的续体被按住顶掉，不写回「在出声」');
        expect(engine().playIntent, isFalse);

        expect(
          session.holds.release(PlaybackHoldReason.audioInterruption),
          isTrue,
        );
        await _flush();
        expect(backend.plays, 2);
        expect(engine().isPlaying, isTrue);
      },
    );

    test('后端暂停未回来时连按两次 toggle：回到在播', () async {
      await engine().playQueue(<MusicPlayItem>[_plugin('a')]);
      expect(engine().isPlaying, isTrue);

      final Completer<void> hold = backend.holdPause = Completer<void>();
      final Future<void> first = engine().togglePlayPause();
      await _flush();
      expect(engine().playIntent, isFalse);
      await engine().togglePlayPause();
      hold.complete();
      await first;

      expect(backend.pauses, 1);
      expect(backend.plays, 1, reason: '第二下读到的是「不播」，发的是播放而不是又一次暂停');
      expect(engine().playIntent, isTrue);
      expect(engine().isPlaying, isTrue);
    });

    test('后端起播未回来时连按两次 toggle：停在暂停', () async {
      await engine().playQueue(<MusicPlayItem>[_plugin('a')]);
      await engine().pause();

      final Completer<void> hold = backend.holdPlay = Completer<void>();
      final Future<void> first = engine().togglePlayPause();
      await _flush();
      expect(engine().playIntent, isTrue);
      await engine().togglePlayPause();
      hold.complete();
      await first;

      expect(backend.plays, 1);
      expect(backend.pauses, 2, reason: '第二下读到的是「要播」，发的是暂停');
      expect(engine().playIntent, isFalse);
      expect(engine().isPlaying, isFalse);
    });

    test('起播在途时后端报的旧播放态是回声：只改「在出声」，不改写意图', () async {
      await engine().playQueue(<MusicPlayItem>[_plugin('a')]);
      await engine().pause();
      final Completer<void> hold = backend.holdPlay = Completer<void>();
      final Future<void> playing = engine().play();
      await _flush();
      backend.controller.add(const MusicBackendPlaying(false));
      expect(engine().playIntent, isTrue);
      hold.complete();
      await playing;
      expect(engine().isPlaying, isTrue);
    });

    test('没有命令在途时后端自己停了（系统控制中心 / 线控）：意图跟着回落', () async {
      await engine().playQueue(<MusicPlayItem>[_plugin('a')]);
      backend.controller.add(const MusicBackendPlaying(false));
      expect(engine().isPlaying, isFalse);
      expect(engine().playIntent, isFalse);
      expect(
        session.holds.acquire(
          PlaybackHoldReason.audioInterruption,
          pause: true,
        ),
        isFalse,
        reason: '已经停了，不欠续播：放开时不能替用户播起来',
      );
      await engine().togglePlayPause();
      expect(backend.plays, 1, reason: '切换读到「不播」，发的是播放');
    });
  });

  test('取流中按跳转：落定后跳过去，不丢', () async {
    final (Completer<void> hold, Future<void> queued) =
        await openWhileStopped();
    await engine().seek(const Duration(seconds: 42));
    expect(engine().position, const Duration(seconds: 42));
    expect(backend.seeks, isEmpty, reason: '后端里还没有可跳的文件');
    hold.complete();
    await queued;
    expect(backend.seeks, <Duration>[const Duration(seconds: 42)]);
    expect(engine().position, const Duration(seconds: 42));
    expect(engine().isPlaying, isTrue);
  });
}
