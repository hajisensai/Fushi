// 有声书在 app 窗口外（系统媒体卡 / 桌面小组件 / 实时活动）与音乐同一口径：上锁的不露、
// NSFW 的不给封面，标记一变就重发；没有活动会话时桌面小组件也要跟着重采。
import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_channel.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_live.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/media/privacy/media_surface_privacy.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/audiobook_session_host.dart';
import 'package:fushi/src/models/music_host.dart';
import 'package:fushi/src/platform/home_widgets/home_widget_channel.dart';
import 'package:fushi/src/platform/home_widgets/home_widget_live_activities.dart';
import 'package:fushi/src/platform/widget_snapshot.dart';
import 'package:fushi/src/platform/widget_snapshot_source.dart';
import 'package:fushi/src/utils/misc/fushi_audio_handler.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/real_until.dart';
import '../helpers/fake_just_audio.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

const StatCalendar _kCal = StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

class _Channel extends HomeWidgetChannel {
  final List<Map<String, Object?>> playback = <Map<String, Object?>>[];
  int ended = 0;

  @override
  Future<bool> activitiesEnabled() async => true;
  @override
  Future<String?> startPlayback({
    required Map<String, Object?> attributes,
    required Map<String, Object?> state,
  }) async {
    playback.add(state);
    return 'a${playback.length}';
  }

  @override
  Future<void> updatePlayback(String id, Map<String, Object?> state) async =>
      playback.add(state);
  @override
  Future<void> endActivity(
    String id, {
    double? dismissAfter,
    Map<String, Object?>? finalState,
  }) async => ended++;
  @override
  Future<void> endAllActivities() async {}
}

class _Engine extends ChangeNotifier implements MusicPlayerEngine {
  @override
  MusicPlayItem? get current => null;
  @override
  bool get isPlaying => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Music extends ChangeNotifier implements MusicSession {
  @override
  final MusicPlayerEngine engine = _Engine();
  @override
  Future<MusicSurfaceRecent?> recentForSurfaces() async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lyrics extends ChangeNotifier implements MusicLyricsLive {
  @override
  void setLiveActivityWanted(bool wanted) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MusicHost extends Fake implements MusicHost {
  @override
  final MusicSession musicSession = _Music();
  @override
  final MusicLyricsLive musicLyricsLive = _Lyrics();
}

class _AudiobookHost extends Fake implements AudiobookSessionHost {
  _AudiobookHost(this.audiobookSession);
  @override
  final AudiobookSession audiobookSession;
}

class _App extends Fake implements AppModel {
  _App(AudiobookSession session) : audiobookHost = _AudiobookHost(session);
  @override
  final AudiobookSessionHost audiobookHost;
  @override
  final MusicHost musicHost = _MusicHost();
  @override
  bool get isDatabaseReady => false;
}

class _Ref extends Fake implements WidgetRef {
  _Ref(this.container);
  final ProviderContainer container;
  @override
  T read<T>(ProviderListenable<T> provider) => container.read(provider);
  @override
  ProviderSubscription<T> listenManual<T>(
    ProviderListenable<T> provider,
    void Function(T? previous, T next) listener, {
    void Function(Object error, StackTrace stackTrace)? onError,
    bool fireImmediately = false,
  }) => container.listen(
    provider,
    listener,
    onError: onError,
    fireImmediately: fireImmediately,
  );
}

class _CountingSource extends WidgetSnapshotSource {
  _CountingSource({required super.ref})
    : super(
        isActive: () => true,
        publisher: WidgetSnapshotPublisher(platformSupported: true),
      );
  int requests = 0;
  @override
  void requestRefresh() => requests++;
  @override
  Future<void> refreshNow() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel audioSession = MethodChannel(
    'com.ryanheise.audio_session',
  );
  setUp(() {
    FloatingLyricChannel.platformOverride = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioSession, (_) async => null);
  });
  tearDown(() {
    FloatingLyricChannel.platformOverride = null;
    MediaLockSession.instance.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioSession, null);
  });

  /// 等真实的表变更流把 [done] 推到位（内存库），再让同一轮通知的其余监听走完。
  Future<void> settle(bool Function() done, String what) async {
    await untilReal(done, what: what);
    await pumpEventQueue();
  }

  group('正在听的书', () {
    late FushiDatabase db;
    late Directory tmp;
    late File cover;
    late ValueNotifier<bool> blur;
    late MediaSurfacePrivacy privacy;
    late FushiAudioHandler handler;
    late AudiobookSession session;

    setUp(() async {
      installFakeJustAudio();
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      tmp = await Directory.systemTemp.createTemp('audiobook_surface');
      cover = await File('${tmp.path}/c.jpg').writeAsBytes(<int>[1]);
      blur = ValueNotifier<bool>(false);
      privacy = MediaSurfacePrivacy(database: () => db, blurNsfwCovers: blur);
      handler = FushiAudioHandler(
        onPlayIntent: (_) {},
        onSeek: (_) {},
        onRewind: () {},
        onFastForward: () {},
      );
      session = AudiobookSession(
        audioHandler: () => handler,
        showFloatingLyric: () => false,
        showMediaNotification: () => true,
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
        surfacePrivacy: privacy,
      );
      // 字幕书会话：自己的键是 srt uid，正文书的 bookKey 只在媒体标识里。
      await session.start(
        info: SessionBookInfo(
          bookKey: 'srt-uid',
          audiobook: Audiobook()
            ..bookKey = 'srt-uid'
            ..alignmentFormat = 'srt'
            ..alignmentPath = '',
          title: 'Secret Book',
          author: 'Author',
          coverPath: cover.path,
          mediaIdentifier: 'fushi://book/body-key',
          isSrtBookSource: true,
        ),
        audioFiles: const <File>[],
        prefs: const SessionPrefs(
          followAudio: true,
          delayMs: 0,
          speed: 1,
          positionMs: 0,
          volume: 1,
        ),
        persist: SessionPersistCallbacks(
          onPositionWrite: (_, __) async {},
          onDelayPersist: (_) async {},
          onSpeedPersist: (_) async {},
          onVolumePersist: (_) async {},
          onFollowAudioPersist: (_) async {},
        ),
      );
      await settle(() => !session.hiddenFromSurfaces, '首份上锁快照读完');
    });

    tearDown(() async {
      session.dispose();
      privacy.dispose();
      blur.dispose();
      await db.close();
      tmp.deleteSync(recursive: true);
    });

    test('媒体卡：上锁即去掉书名 / 作者 / 封面，解除后补回；会话已解锁也不露', () async {
      expect(handler.mediaItem.value?.title, 'Secret Book');
      expect(handler.mediaItem.value?.artUri, cover.uri);

      MediaLockSession.instance.unlock();
      await db.setMediaLocked(TagHostKind.srt, 'srt-uid', true);
      await settle(() => session.hiddenFromSurfaces, '上锁标记生效');
      expect(session.hiddenFromSurfaces, isTrue);
      expect(session.surfaceCover, isNull);
      expect(handler.mediaItem.value?.title, 'Fushi');
      expect(handler.mediaItem.value?.artist, isNull);
      expect(handler.mediaItem.value?.artUri, isNull);

      await db.setMediaLocked(TagHostKind.srt, 'srt-uid', false);
      await settle(
        () => handler.mediaItem.value?.title == 'Secret Book',
        '解除后媒体卡补回书名',
      );
      expect(handler.mediaItem.value?.title, 'Secret Book');
    });

    test('锁在正文书上也算；NSFW 只撤封面、开关关着照给', () async {
      await db.setMediaNsfw(TagHostKind.srt, 'srt-uid', true);
      await pumpEventQueue();
      expect(session.surfaceCover, cover.path);
      blur.value = true;
      await settle(() => session.surfaceCover == null, 'NSFW 撤掉封面');
      expect(session.surfaceCover, isNull);
      expect(handler.mediaItem.value?.title, 'Secret Book');
      expect(handler.mediaItem.value?.artUri, isNull);
      blur.value = false;
      expect(handler.mediaItem.value?.artUri, cover.uri);

      await db.setMediaLocked(TagHostKind.epub, 'body-key', true);
      await settle(() => session.hiddenFromSurfaces, '上锁标记生效');
      expect(session.hiddenFromSurfaces, isTrue);
    });

    test('桌面小组件：上锁不给「正在播放」，去重键跟着变所以会立刻重发', () async {
      final WidgetSnapshotSource source = WidgetSnapshotSource(
        ref: _Ref(ProviderContainer()),
        isActive: () => true,
      );
      final _App app = _App(session);
      final WidgetNowPlayingInput? shown = await source.collectNowPlaying(
        app.musicHost.musicSession,
        session,
      );
      expect(shown?.title, 'Secret Book');
      expect(shown?.coverPath, cover.path);
      final String openKey = WidgetSnapshotSource.playbackKey(
        app.musicHost.musicSession,
        session,
      );

      blur.value = true;
      await db.setMediaNsfw(TagHostKind.srt, 'srt-uid', true);
      // 屏障：collectNowPlaying 现读会话的判定，判定到位后采到的必是新值。
      await settle(() => session.surfaceCover == null, 'NSFW 撤掉封面');
      expect(
        (await source.collectNowPlaying(
          app.musicHost.musicSession,
          session,
        ))?.coverPath,
        isEmpty,
      );
      final String blurredKey = WidgetSnapshotSource.playbackKey(
        app.musicHost.musicSession,
        session,
      );
      expect(blurredKey, isNot(openKey));

      await db.setMediaLocked(TagHostKind.srt, 'srt-uid', true);
      // 屏障：同上，采集现读会话的上锁判定。
      await settle(() => session.hiddenFromSurfaces, '上锁标记生效');
      expect(
        await source.collectNowPlaying(app.musicHost.musicSession, session),
        isNull,
      );
      expect(
        WidgetSnapshotSource.playbackKey(app.musicHost.musicSession, session),
        isNot(blurredKey),
      );
    });

    test('实时活动：上锁即收掉、解除后重新出现，NSFW 不带封面', () async {
      final _Channel channel = _Channel();
      final HomeWidgetLiveActivities activities = HomeWidgetLiveActivities(
        appModel: _App(session),
        channel: channel,
      );
      addTearDown(activities.dispose);
      // 停着的会话不起活动：开播后再看。
      final AudiobookPlayerController c = session.controller!;
      unawaited(c.play());
      await activities.start();
      await settle(() => channel.playback.isNotEmpty, '活动开始');
      expect(channel.playback.last['title'], 'Secret Book');
      expect(channel.playback.last['cover'], cover.path);

      await db.setMediaNsfw(TagHostKind.srt, 'srt-uid', true);
      blur.value = true;
      await settle(() => channel.playback.last['cover'] == null, '活动撤掉封面');
      expect(channel.playback.last['cover'], isNull);

      await db.setMediaLocked(TagHostKind.srt, 'srt-uid', true);
      await settle(() => channel.ended > 0, '活动收掉');
      expect(channel.ended, 1);
      final int before = channel.playback.length;
      await db.setMediaLocked(TagHostKind.srt, 'srt-uid', false);
      await settle(() => channel.playback.length > before, '活动重新出现');
      expect(channel.playback.length, greaterThan(before));
    });
  });

  test('没有活动会话：专辑上锁 / 标 NSFW、模糊开关、重新上锁都让小组件重采', () async {
    final FushiDatabase db = await openLoadedMemoryDb();
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db);
    await wireMemoryPrefs(app, db: db);
    app.forwardPreferenceChangesForTesting();
    final ProviderContainer container = ProviderContainer(
      overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
    );
    addTearDown(container.dispose);
    final _CountingSource source = _CountingSource(ref: _Ref(container));
    addTearDown(source.dispose);
    source.start();
    // 上锁、NSFW 的首份快照各通知一次：都到了再开始数，免得算进第一个触发里。
    await settle(() => source.requests >= 2, '两份首份快照');

    Future<void> triggers(String what, FutureOr<void> Function() change) async {
      source.requests = 0;
      await change();
      await settle(() => source.requests > 0, what);
      expect(source.requests, greaterThan(0), reason: what);
    }

    await triggers(
      '上锁',
      () => db.setMediaLocked(TagHostKind.musicAlbum, 'al', true),
    );
    await triggers(
      'NSFW',
      () => db.setMediaNsfw(TagHostKind.musicAlbum, 'al', true),
    );
    await triggers(
      '模糊开关',
      () => app.prefsRepo.setBlurNsfwCovers(!app.prefsRepo.blurNsfwCovers),
    );
    MediaLockSession.instance.unlock();
    await triggers('重新上锁', MediaLockSession.instance.relock);
  });
}
