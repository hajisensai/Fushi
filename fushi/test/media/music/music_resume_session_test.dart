// 音乐逐曲断点续播的写入 / 读取（MusicSession，反馈 QAondMh4M5）：真引擎 + 假后端 + 内存库。
import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_resume.dart';
import 'package:fushi/src/media/music/music_resume_points_watch.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/utils/misc/fushi_audio_handler.dart'
    show MediaPlayIntent;
import 'package:fushi_core/fushi_core.dart';

const StatCalendar _kCal = StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

class _Backend implements MusicOutputBackend {
  final StreamController<MusicBackendEvent> controller =
      StreamController<MusicBackendEvent>.broadcast(sync: true);
  final List<(String, Duration)> opened = <(String, Duration)>[];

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
  }) async => opened.add((current.trackUid, startAt));

  @override
  Future<void> replaceNext(
    MusicPlayItem? next, {
    MusicTransition transition = MusicTransition.gapless,
  }) async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seek(Duration position) async {}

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

  void position(int seconds) =>
      controller.add(MusicBackendPosition(Duration(seconds: seconds), null));
}

MusicPlayItem _item(String uid, {int minutes = 30}) => MusicPlayItem(
  trackUid: uid,
  path: '/m/$uid.flac',
  title: uid,
  durationMs: minutes * 60000,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel audioSessionChannel = MethodChannel(
    'com.ryanheise.audio_session',
  );

  late FushiDatabase db;
  late _Backend backend;
  late MusicSession session;
  late MusicResumeMode mode;

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioSessionChannel, (_) async => null);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    backend = _Backend();
    mode = MusicResumeMode.longTracks;
    session = MusicSession(
      engine: MusicPlayerEngine(backendFactory: () => backend),
      audio: AudioController(),
      hasSystemMediaSession: false,
      audiobook: AudiobookSession(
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
      ),
      database: () => db,
      showMediaNotification: () => false,
      resumeMode: () => mode,
    );
  });

  tearDown(() async {
    await session.resumeWritesIdle;
    session.dispose();
    await db.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioSessionChannel, null);
  });

  Future<int?> saved(String uid) async {
    await session.resumeWritesIdle;
    return (await db.getMusicResumePoint(uid))?.positionMs;
  }

  test('在播时每 5 秒写一次；换下一首按换下前的位置结算（不节流）', () async {
    await session.engine.playQueue(<MusicPlayItem>[_item('a'), _item('b')]);
    backend.position(61);
    expect(await saved('a'), 61000);
    backend.position(64);
    expect(await saved('a'), 61000, reason: '不到 5 秒不写');
    backend.position(66);
    expect(await saved('a'), 66000);
    backend.position(68);
    await session.engine.skipNext();
    expect(await saved('a'), 68000, reason: '换下时写换下前的精确位置');
  });

  test('再打开同一首从断点起播；读之前先等在途的写落库', () async {
    await session.engine.playQueue(<MusicPlayItem>[_item('a'), _item('b')]);
    backend.position(90);
    await session.engine.skipNext();
    // 不等写落库就切回来：读断点前会先等那笔写。
    await session.engine.jumpTo(0);
    expect(backend.opened.last, ('a', const Duration(seconds: 90)));
  });

  test('恢复没落地时打开期的 0 不写；落地前停止也不把断点冲掉', () async {
    await db.upsertMusicResumePoint('a', positionMs: 600000, updatedAt: 1);
    await session.engine.playQueue(<MusicPlayItem>[_item('a')]);
    expect(backend.opened.last, ('a', const Duration(minutes: 10)));
    backend.position(0);
    expect(await saved('a'), 600000);
    await session.stop();
    expect(await saved('a'), 600000);
  });

  test('暂停时拖动（系统媒体控件 / 耳机 / 进度条）立即写', () async {
    await session.engine.playQueue(<MusicPlayItem>[_item('a')]);
    backend.position(20);
    await session.engine.pause();
    await session.engine.seek(const Duration(minutes: 12));
    expect(await saved('a'), 720000);
  });

  test('flushResumePoint 写穿此刻的位置；听到片尾区删行', () async {
    await session.engine.playQueue(<MusicPlayItem>[_item('a', minutes: 60)]);
    backend.position(100);
    backend.position(102);
    await session.flushResumePoint();
    expect((await db.getMusicResumePoint('a'))?.positionMs, 102000);
    backend.position(59 * 60);
    await session.flushResumePoint();
    expect(await db.getMusicResumePoint('a'), isNull, reason: '读时也会从头放');
  });

  test('长曲目模式下歌曲（< 8 分钟）不记也不续；关掉模式不读断点', () async {
    await session.engine.playQueue(<MusicPlayItem>[_item('song', minutes: 4)]);
    backend.position(70);
    await session.flushResumePoint();
    expect(await db.getMusicResumePoint('song'), isNull);

    await db.upsertMusicResumePoint('a', positionMs: 300000, updatedAt: 1);
    mode = MusicResumeMode.off;
    await session.engine.playQueue(<MusicPlayItem>[_item('a')]);
    expect(backend.opened.last, ('a', Duration.zero));
  });

  test('clearResumePoint 删行', () async {
    await db.upsertMusicResumePoint('a', positionMs: 300000, updatedAt: 1);
    await session.clearResumePoint('a');
    expect(await db.getMusicResumePoint('a'), isNull);
  });

  test('交叉淡入 / 无缝推进换下的一首按听完删行（淡入起点离曲尾还有 12 s 也一样）', () async {
    mode = MusicResumeMode.all;
    await session.engine.playQueue(<MusicPlayItem>[
      _item('a', minutes: 9),
      _item('b', minutes: 9),
    ]);
    backend.position(100);
    expect(await saved('a'), 100000);
    // 12 s 交叉淡入：淡入开始（528 s / 540 s）时后端就报推进。
    backend.position(528);
    backend.controller.add(const MusicBackendAdvanced('b'));
    expect(await saved('a'), isNull, reason: '自然推进 = 听完，不留「停在最后 12 s」的断点');
    expect(session.engine.current?.trackUid, 'b');
  });

  /// 每首的收听结算（时长、次数、听完次数）；先等在途的播放事件落库。
  Future<({int listenedMs, int plays, int completed, int? lastStartedAt})>
  totals(String uid) async {
    await session.playEventWorkIdle;
    return db.musicListeningTotals(<String>[uid]);
  }

  test('BUG-7032 交叉淡入推进换下的一首记「听完」，时长按整首；手动切走的不算', () async {
    await session.engine.playQueue(<MusicPlayItem>[
      _item('a', minutes: 4),
      _item('b', minutes: 4),
      _item('c', minutes: 4),
    ]);
    // 12 s 交叉淡入：淡出起点（228 s / 240 s）就报推进。
    backend.position(228);
    backend.controller.add(const MusicBackendAdvanced('b'));
    final ({int listenedMs, int plays, int completed, int? lastStartedAt}) a =
        await totals('a');
    expect(a.plays, 1);
    expect(a.completed, 1);
    expect(a.listenedMs, 240000);

    // 同样停在 228 s，但是用户按的下一首：不算听完，时长是真放到的位置。
    backend.position(228);
    await session.engine.skipNext();
    final ({int listenedMs, int plays, int completed, int? lastStartedAt}) b =
        await totals('b');
    expect(b.completed, 0);
    expect(b.listenedMs, 228000);
  });

  test('BUG-7032 试听片段放完推进：没听完整首，不记「听完」', () async {
    await session.engine.playQueue(<MusicPlayItem>[
      const MusicPlayItem(
        trackUid: 'p',
        path: '/m/p.flac',
        title: 'p',
        durationMs: 240000,
        isPreview: true,
      ),
      _item('b', minutes: 4),
    ]);
    backend.controller.add(
      const MusicBackendPosition(Duration(seconds: 29), Duration(seconds: 30)),
    );
    backend.controller.add(const MusicBackendAdvanced('b'));
    expect((await totals('p')).completed, 0);
    expect((await totals('p')).listenedMs, 30000);
  });

  test('BUG-7032 停止时就结算：之后没再放别的，这一次也不会记成没听', () async {
    await session.engine.playQueue(<MusicPlayItem>[_item('a', minutes: 4)]);
    backend.position(100);
    await session.engine.stop();
    expect((await totals('a')).listenedMs, 100000);
  });

  test('「从头播放」打开、还没放：不删旧断点；放起来后才被新位置覆盖', () async {
    await session.engine.playQueue(<MusicPlayItem>[_item('a')]);
    backend.position(20 * 60);
    expect(await saved('a'), 1200000);
    // 在播 a 时点 a 的「从头播放」：先结算换下的 20:00，再从 0 打开。
    await session.engine.playQueue(<MusicPlayItem>[_item('a')], resume: false);
    expect(backend.opened.last, ('a', Duration.zero));
    backend.position(0);
    await session.engine.pause();
    backend.position(0);
    expect(await saved('a'), 1200000, reason: '打开期的 0 不是「回到开头」');
    await session.flushResumePoint();
    expect(await saved('a'), 1200000, reason: '进后台写穿也不拿打开期的 0 删断点');
    // 点错了，退回去：列表点开仍从断点接着放（换下时的 0 也不冲掉断点）。
    await session.engine.playQueue(<MusicPlayItem>[_item('a'), _item('b')]);
    expect(backend.opened.last, ('a', const Duration(minutes: 20)));
  });

  test('「从头播放」后真放起来：新位置覆盖断点；放过后拖回开头才删行', () async {
    await db.upsertMusicResumePoint('a', positionMs: 1200000, updatedAt: 1);
    await session.engine.playQueue(<MusicPlayItem>[_item('a')], resume: false);
    backend.position(0);
    backend.position(3);
    expect(await saved('a'), 3000);
    await session.engine.pause();
    await session.engine.seek(Duration.zero);
    expect(await saved('a'), isNull);
  });

  test('断点改动按曲目发：只看这几首的视图只收到它们的改动', () async {
    await db.upsertMusicResumePoint('x', positionMs: 500000, updatedAt: 1);
    final MusicResumePointsWatch watch = session.watchResumePoints(<String>[
      'a',
      'x',
    ]);
    addTearDown(watch.dispose);
    await watch.loaded;
    expect(watch['x']?.positionMs, 500000);
    int notified = 0;
    watch.addListener(() => notified++);

    await session.engine.playQueue(<MusicPlayItem>[_item('b'), _item('a')]);
    backend.position(70);
    await session.resumeWritesIdle;
    await Future<void>.delayed(Duration.zero);
    expect(notified, 0, reason: 'b 不在这组里：不通知、不重查');

    await session.engine.skipNext();
    backend.position(80);
    await session.resumeWritesIdle;
    await Future<void>.delayed(Duration.zero);
    expect(watch['a']?.positionMs, 80000);
    expect(notified, 1);

    await session.clearResumePoint('x');
    await Future<void>.delayed(Duration.zero);
    expect(watch['x'], isNull);
    expect(notified, 2);
  });
}
