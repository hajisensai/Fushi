// 音乐会话的 Discord 动态来源：开播报曲目事实与播放锚点，正常推进不刷新，跳转 / 暂停
// 重报，刮削到的 Cover Art Archive 封面补进动态，释放会话关槽。
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/presence/presence_hub.dart';
import 'package:fushi/src/utils/misc/fushi_audio_handler.dart';
import 'package:fushi_core/fushi_core.dart';

const StatCalendar _kCal = StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

class _Backend implements MusicOutputBackend {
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
  }) async {}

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
}

/// 不走 `AudioService.init`（测试里没有平台实现，它会起 flutter_cache_manager 抛异步
/// 错）：直接给一个本地 [FushiAudioHandler]，与 init 失败时的退路同形。
class _Audio extends AudioController {
  final FushiAudioHandler handler = FushiAudioHandler(
    onPlayIntent: (_) {},
    onSeek: (_) {},
    onRewind: () {},
    onFastForward: () {},
  );

  @override
  FushiAudioHandler? get audioHandler => handler;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel audioSessionChannel = MethodChannel(
    'com.ryanheise.audio_session',
  );

  late FushiDatabase db;
  late _Backend backend;
  late PresenceHub hub;
  late MusicSession session;
  bool disposed = false;

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioSessionChannel, (_) async => null);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    hub = PresenceHub();
    disposed = false;
    session = MusicSession(
      engine: MusicPlayerEngine(backendFactory: () => backend = _Backend()),
      audio: _Audio(),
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
      presenceHub: hub,
    );
  });

  tearDown(() async {
    if (!disposed) session.dispose();
    hub.dispose();
    await db.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioSessionChannel, null);
  });

  const MusicPlayItem track = MusicPlayItem(
    trackUid: 't1',
    path: '/m/t1.flac',
    title: 'Track One',
    artist: 'Artist',
    album: 'Album',
    albumUid: 'a1',
    coverPath: '/m/cover.jpg',
    embeddedCoverPath: '/m/t1.flac',
    durationMs: 240000,
  );

  test('开播报曲目事实（隐私主体与快照入参一致），暂停即不再生效', () async {
    await session.engine.playQueue(<MusicPlayItem>[track]);
    await pumpEventQueue();
    final PresenceActivity? a = hub.current;
    expect(a, isNotNull);
    expect(a!.kind, PresenceKind.music);
    expect(
      a.subject,
      const PresenceMusicSubject(
        albumUid: 'a1',
        trackUid: 't1',
        coverPath: '/m/cover.jpg',
        embeddedFromPath: '/m/t1.flac',
      ),
    );
    expect(a.title, 'Track One');
    expect(
      a.progress,
      const PresenceTrackProgress(artist: 'Artist', album: 'Album'),
    );
    expect(a.playing, isTrue);
    expect(a.playbackDuration, const Duration(minutes: 4));
    expect(a.remoteCoverUrl, isNull, reason: '没有刮削封面时不报，本地封面绝不上传');
    expect(a.studyMediaKey, 't1');

    await session.engine.pause();
    expect(hub.current, isNull, reason: '播放类只在播放中有效');
  });

  test('正常推进不刷新动态，跳转重报锚点', () async {
    await session.engine.playQueue(<MusicPlayItem>[track]);
    await pumpEventQueue();
    final PresenceActivity first = hub.current!;
    backend.controller.add(
      const MusicBackendPosition(
        Duration(milliseconds: 500),
        Duration(minutes: 4),
      ),
    );
    expect(identical(hub.current, first), isTrue);
    backend.controller.add(
      const MusicBackendPosition(Duration(minutes: 2), Duration(minutes: 4)),
    );
    expect(hub.current!.playbackPosition, const Duration(minutes: 2));
  });

  test('刮削到的封面补进动态；释放会话关槽', () async {
    await db
        .into(db.musicScrapeMeta)
        .insert(
          MusicScrapeMetaCompanion.insert(
            trackUid: 't1',
            status: 'matched',
            scraperVersion: 1,
            scrapedAt: 0,
            coverUrl: const Value<String>(
              'https://coverartarchive.org/release/x/front-500',
            ),
          ),
        );
    await session.engine.playQueue(<MusicPlayItem>[track]);
    await pumpEventQueue();
    expect(
      hub.current?.remoteCoverUrl,
      Uri.parse('https://coverartarchive.org/release/x/front-500'),
    );
    expect(hub.debugSlotCount, 1);

    session.dispose();
    disposed = true;
    expect(hub.debugSlotCount, 0);
    expect(hub.current, isNull);
  });
}
