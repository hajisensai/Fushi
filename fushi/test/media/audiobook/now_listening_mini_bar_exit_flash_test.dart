import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_channel.dart';
import 'package:fushi/src/media/audiobook/now_listening_mini_bar.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/models/music_host.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../../helpers/test_platform_services.dart';
import '../../helpers/memory_prefs.dart';
import '../../helpers/test_music_host.dart';

/// TODO-831 行为守卫：关「退出后续播」(audiobookBackgroundPlay=false) 退出有声书时，
/// 书架 [NowListeningMiniBar] 不得「先显一帧播放条再收起」。
///
/// 根因是退出时序：旧实现只在 reader dispose() 才 stop 会话（pop 动画结束后才跑），
/// pop 动画期间下层书架已重建、session 仍存活 → 迷你条显示一帧；dispose 跑 stop 后
/// 才收起 → 一显一隐＝闪。修复把「退出即停」提前到 onSourcePagePop（pop 前 await），
/// 并让 [AudiobookSession.stop] 在第一个 await 前就同步清空会话 + notifyListeners。
///
/// 本测试在 host 上钉住**结果不变量**：一旦会话 stop（同步段一跑完即清空 +
/// 通知），监听 [appProvider] / 会话的迷你条 rebuild 时必须立刻见空会话并收成
/// [SizedBox.shrink]——没有任何「会话已 stop 却仍渲染播放条」的中间可见帧。
/// pop 动画期间下层可见的完整跨页竞态需要真 WebView reader 栈（host 跑不起），
/// 那条原始路径留真机复测；这里覆盖时序契约里可落地的最强一层。
class _MiniBarAppModel extends AppModel {
  _MiniBarAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _MiniBarAppModelPrefs
            ? prefsRepo
            : _MiniBarAppModelPrefs(prefsRepo),
      );

  late final _MusicSession music = _MusicSession(
    engine: MusicPlayerEngine(
      backendFactory: () => throw StateError('本测试不放音乐'),
    ),
    audio: audioCtrl,
    hasSystemMediaSession: false,
    audiobook: audiobookHost.audiobookSession,
    database: () => throw StateError('本测试不读库'),
    showMediaNotification: () => false,
  );

  @override
  MusicHost createMusicHost() => TestMusicHost(this, session: () => music);
}

/// 只有「在不在放」可控的音乐会话。
class _MusicSession extends MusicSession {
  _MusicSession({
    required super.engine,
    required super.audio,
    required super.hasSystemMediaSession,
    required super.audiobook,
    required super.database,
    required super.showMediaNotification,
  });

  bool active = false;

  @override
  bool get isActive => active;

  void setActive(bool value) {
    active = value;
    notifyListeners();
  }
}

/// [_MiniBarAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _MiniBarAppModelPrefs extends PreferencesRepository {
  _MiniBarAppModelPrefs(super.base) : super.sharing();

  // 迷你条 build 在 Windows host 上会进入 `Platform.isWindows` 分支读
  // showFloatingLyric（走 prefsRepo，本未 wire），覆写成关，避免空指针。
  @override
  bool get showFloatingLyric => false;

  // audiobookSession 的后台 surface 回调读 showMediaNotification（走 prefsRepo，
  // 本未 wire），覆写成关让 start/stop 的 surface 路径是 host 安全的惰性空操作。
  @override
  bool get showMediaNotification => false;

  // 退出即停语义：关后台续播。
  @override
  bool get audiobookBackgroundPlay => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Audiobook ab(String key) => Audiobook()
    ..bookKey = key
    ..audioPaths = const <String>[]
    ..audioRoot = null
    ..alignmentFormat = 'srt'
    ..alignmentPath = '';

  File makeFile(String name) {
    final File f = File('${Directory.systemTemp.path}/$name');
    if (!f.existsSync()) f.writeAsBytesSync(const <int>[0]);
    addTearDown(() {
      if (f.existsSync()) f.deleteSync();
    });
    return f;
  }

  void installPlatform() {
    const MethodChannel ch = MethodChannel('com.ryanheise.audio_session');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ch, null);
    });
    final JustAudioPlatform prev = JustAudioPlatform.instance;
    JustAudioPlatform.instance = _FakePlatform();
    addTearDown(() => JustAudioPlatform.instance = prev);
  }

  SessionPersistCallbacks persist() => SessionPersistCallbacks(
    onPositionWrite: (_, __) async {},
    onDelayPersist: (_) async {},
    onSpeedPersist: (_) async {},
    onVolumePersist: (_) async {},
    onFollowAudioPersist: (_) async {},
  );

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    // 悬浮窗在 host 不可用：override 成不支持，所有悬浮窗调用短路。
    FloatingLyricChannel.platformOverride = false;
  });
  tearDown(() {
    FloatingLyricChannel.platformOverride = null;
  });

  testWidgets(
    'mini bar collapses to SizedBox.shrink the same frame the session stops '
    '(no flash of the play bar on exit) — TODO-831',
    (tester) async {
      installPlatform();
      final _MiniBarAppModel appModel = _MiniBarAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      // ProviderScope 拥有该 appModel 的生命周期，scope 拆除时会 dispose 它；这里
      // 不再额外 addTearDown(dispose)，否则二次 dispose 触发 ChangeNotifier 断言。

      final AudiobookSession session = appModel.audiobookHost.audiobookSession;
      await session.start(
        info: SessionBookInfo(
          bookKey: 'a',
          audiobook: ab('a'),
          title: 'Test Book',
          mediaIdentifier: 'fushi://book/a',
        ),
        audioFiles: <File>[makeFile('fushi-minibar-flash.mp3')],
        prefs: const SessionPrefs(
          followAudio: true,
          delayMs: 0,
          speed: 1.0,
          positionMs: 0,
          volume: 1.0,
        ),
        persist: persist(),
      );

      expect(session.book, isNotNull);
      expect(session.controller, isNotNull);

      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
          child: TranslationProvider(
            child: const MaterialApp(
              home: Scaffold(body: NowListeningMiniBar()),
            ),
          ),
        ),
      );

      // 初始：活动会话 → 迷你条可见（书名 + 播放条交互层渲染出来）。
      expect(find.text('Test Book'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(NowListeningMiniBar),
          matching: find.byType(InkWell),
        ),
        findsWidgets,
        reason: '活动会话时迷你条渲染可点击的播放条',
      );

      // 退出即停：stop 同步段一跑完就清空会话 + notifyListeners（修复前清空被拖到
      // 末尾 await 之后）。
      // TODO-1212 起 stop() 会 await just_audio 播放器的真实异步释放
      // （disposeAndRelease → _player.dispose/stop，依赖真实定时器/流事件才 settle）；
      // 在 testWidgets 的 FakeAsync 时钟下直接 await 会死锁（假时钟不推进这些定时器）。
      // 用 tester.runAsync 让停止 teardown 在真实异步区跑（与生产同路径），停止的同步段
      // （清空会话 + notifyListeners）仍在其中同步跑，本测试钉的结果不变量不受影响。
      await tester.runAsync(() => session.stop());
      await tester.pump();

      // 结果不变量：会话已空 → 迷你条收成 SizedBox.shrink，播放条整个消失。
      expect(session.book, isNull);
      expect(session.controller, isNull);
      expect(find.text('Test Book'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(NowListeningMiniBar),
          matching: find.byType(InkWell),
        ),
        findsNothing,
        reason: '会话停后迷你条收成 SizedBox.shrink，不再渲染播放条',
      );
    },
  );

  testWidgets('音乐拿走媒体会话时让位，还回来后再出现', (WidgetTester tester) async {
    installPlatform();
    final _MiniBarAppModel appModel = _MiniBarAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    final AudiobookSession session = appModel.audiobookHost.audiobookSession;
    await session.start(
      info: SessionBookInfo(
        bookKey: 'a',
        audiobook: ab('a'),
        title: 'Test Book',
        mediaIdentifier: 'fushi://book/a',
      ),
      audioFiles: <File>[makeFile('fushi-minibar-yield.mp3')],
      prefs: const SessionPrefs(
        followAudio: true,
        delayMs: 0,
        speed: 1.0,
        positionMs: 0,
        volume: 1.0,
      ),
      persist: persist(),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
        child: TranslationProvider(
          child: const MaterialApp(home: Scaffold(body: NowListeningMiniBar())),
        ),
      ),
    );
    expect(find.text('Test Book'), findsOneWidget);

    // 两个条件由不同的对象通知，先后都可能：各自到齐时都要跟上。
    appModel.audioCtrl.sessionOwner.value = MediaSessionOwner.music;
    await tester.pump();
    expect(find.text('Test Book'), findsOneWidget);
    appModel.music.setActive(true);
    await tester.pump();
    expect(find.text('Test Book'), findsNothing);

    appModel.audioCtrl.sessionOwner.value = MediaSessionOwner.audiobook;
    await tester.pump();
    expect(find.text('Test Book'), findsOneWidget);
    await tester.runAsync(() => session.stop());
    await tester.pump();
  });

  testWidgets(
    'mini bar defers session notifications during tree finalization',
    (tester) async {
      installPlatform();
      final _MiniBarAppModel appModel = _MiniBarAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final AudiobookSession session = appModel.audiobookHost.audiobookSession;
      await session.start(
        info: SessionBookInfo(
          bookKey: 'a',
          audiobook: ab('a'),
          title: 'Test Book',
          mediaIdentifier: 'fushi://book/a',
        ),
        audioFiles: <File>[makeFile('fushi-minibar-locked-tree.mp3')],
        prefs: const SessionPrefs(
          followAudio: true,
          delayMs: 0,
          speed: 1.0,
          positionMs: 0,
          volume: 1.0,
        ),
        persist: persist(),
      );

      Widget harness({required bool includeStopper}) => ProviderScope(
        overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
        child: TranslationProvider(
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: <Widget>[
                  const NowListeningMiniBar(),
                  if (includeStopper) _StopSessionOnDispose(session),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(harness(includeStopper: true));
      expect(find.text('Test Book'), findsOneWidget);

      await tester.pumpWidget(harness(includeStopper: false));
      expect(tester.takeException(), isNull);

      await tester.pump();
      expect(find.text('Test Book'), findsNothing);
    },
  );

  testWidgets('post-frame session notifications request a follow-up frame', (
    tester,
  ) async {
    installPlatform();
    final _MiniBarAppModel appModel = _MiniBarAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    final AudiobookSession session = appModel.audiobookHost.audiobookSession;
    await session.start(
      info: SessionBookInfo(
        bookKey: 'a',
        audiobook: ab('a'),
        title: 'Test Book',
        mediaIdentifier: 'fushi://book/a',
      ),
      audioFiles: <File>[makeFile('fushi-minibar-post-frame.mp3')],
      prefs: const SessionPrefs(
        followAudio: true,
        delayMs: 0,
        speed: 1.0,
        positionMs: 0,
        volume: 1.0,
      ),
      persist: persist(),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
        child: TranslationProvider(
          child: const MaterialApp(home: Scaffold(body: NowListeningMiniBar())),
        ),
      ),
    );
    expect(find.text('Test Book'), findsOneWidget);

    Future<void>? stopping;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // stop() 的同步段（清空会话 + notifyListeners）在此 post-frame（非 idle 调度
      // 相位）内同步跑，正是要触发的 _onSessionChanged 延后分支；用 tester.runAsync
      // 让其后 TODO-1212 引入的真实异步播放器 teardown（FakeAsync 下会死锁）在真实
      // 异步区完成，不改变同步 notify 落在 post-frame 相位这一被测行为。
      stopping = tester.runAsync(() => session.stop());
    });

    await tester.pump();
    expect(stopping, isNotNull);
    final Future<void> pendingStop = stopping!;
    expect(
      tester.binding.hasScheduledFrame,
      isTrue,
      reason: 'post-frame stop 通知被延后 setState 时必须主动安排下一帧',
    );

    await tester.pump();
    await pendingStop;
    // 延后分支的 setState 以 post-frame 回调形式安排，需再 pump 一帧真正重建，
    // 迷你条才收成 SizedBox.shrink——这正是本测试要证明的「安排的后续帧真生效」。
    await tester.pump();
    expect(find.text('Test Book'), findsNothing);
  });

  test('AudiobookSession.stop clears book/controller and notifies before the '
      'slow teardown (TODO-831 方案3)', () async {
    installPlatform();
    final _MiniBarAppModel appModel = _MiniBarAppModel();
    addTearDown(appModel.dispose);
    final AudiobookSession session = appModel.audiobookHost.audiobookSession;
    await session.start(
      info: SessionBookInfo(
        bookKey: 'a',
        audiobook: ab('a'),
        title: 'Test Book',
        mediaIdentifier: 'fushi://book/a',
      ),
      audioFiles: <File>[makeFile('fushi-minibar-notify.mp3')],
      prefs: const SessionPrefs(
        followAudio: true,
        delayMs: 0,
        speed: 1.0,
        positionMs: 0,
        volume: 1.0,
      ),
      persist: persist(),
    );
    expect(session.book, isNotNull);
    expect(session.controller, isNotNull);

    int notifyBefore = 0;
    SessionBookInfo? bookAtNotify;
    AudiobookPlayerController? controllerAtNotify;
    void listener() {
      notifyBefore++;
      bookAtNotify = session.book;
      controllerAtNotify = session.controller;
    }

    session.addListener(listener);
    addTearDown(() => session.removeListener(listener));

    // 触发 stop 但**不 await**。stop() 自 PR#583 起经生命周期串行队列
    // （`_enqueueLifecycle`，保证旧控制器 stop/dispose 完成后新一代才发布），
    // 清空 + notify 的同步段从「stop() 的同步前缀」挪到了「队列派发的那一跳」。
    // 队列空闲时那一跳就是一个 microtask —— 早于任何一帧，迷你条不会闪。
    // 本测试钉的是**不变量**而非那条已过时的实现细节：清空 + notify 必须发生在
    // 慢速 teardown（stopPlayback → disposeAndRelease → surfaces，依赖真实平台
    // 定时器/流事件才 settle）之前，而不是拖到 stop 全部跑完。
    bool stopSettled = false;
    final Future<void> stopping = session.stop();
    unawaited(stopping.then((_) => stopSettled = true));

    // 只排干 microtask（不推进真实时间），慢速 teardown 无法在此期间 settle。
    int hops = 0;
    while (notifyBefore == 0 && hops < 8) {
      hops++;
      await Future<void>.value();
    }

    expect(
      notifyBefore,
      greaterThanOrEqualTo(1),
      reason: 'stop 清空会话后必须立即 notifyListeners（方案3），不得拖到 teardown 之后',
    );
    expect(
      stopSettled,
      isFalse,
      reason: '这次 notify 必须早于慢速 teardown 完成，否则迷你条会在退出期间残留',
    );
    expect(bookAtNotify, isNull, reason: '首个通知里监听者就该见到空 book');
    expect(controllerAtNotify, isNull, reason: '首个通知里监听者就该见到空 controller');
    expect(session.book, isNull, reason: '慢速 teardown 前会话字段已清空');
    expect(session.controller, isNull, reason: '慢速 teardown 前会话字段已清空');

    await stopping;
    expect(session.isActive, isFalse);
  });
}

class _StopSessionOnDispose extends StatefulWidget {
  const _StopSessionOnDispose(this.session);

  final AudiobookSession session;

  @override
  State<_StopSessionOnDispose> createState() => _StopSessionOnDisposeState();
}

class _StopSessionOnDisposeState extends State<_StopSessionOnDispose> {
  @override
  void dispose() {
    unawaited(widget.session.stop());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _FakePlatform extends JustAudioPlatform {
  _FakePlayer? player;
  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    player = _FakePlayer(request.id);
    return player!;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(
    DisposePlayerRequest request,
  ) async {
    await player?.dispose(DisposeRequest());
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
    DisposeAllPlayersRequest request,
  ) async {
    await player?.dispose(DisposeRequest());
    return DisposeAllPlayersResponse();
  }
}

class _FakePlayer extends AudioPlayerPlatform {
  _FakePlayer(super.id);
  final StreamController<PlaybackEventMessage> _events =
      StreamController<PlaybackEventMessage>.broadcast();

  void emit(int ms, ProcessingStateMessage state, {required bool playing}) {
    _events.add(
      PlaybackEventMessage(
        processingState: state,
        updateTime: DateTime.now(),
        updatePosition: Duration(milliseconds: ms),
        bufferedPosition: Duration(milliseconds: ms),
        duration: const Duration(seconds: 100),
        icyMetadata: null,
        currentIndex: 0,
        androidAudioSessionId: null,
      ),
    );
  }

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    emit(
      request.initialPosition?.inMilliseconds ?? 0,
      ProcessingStateMessage.ready,
      playing: false,
    );
    return LoadResponse(duration: const Duration(seconds: 100));
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async => PauseResponse();
  @override
  Future<PlayResponse> play(PlayRequest request) async => PlayResponse();
  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    emit(
      request.position?.inMilliseconds ?? 0,
      ProcessingStateMessage.ready,
      playing: false,
    );
    return SeekResponse();
  }

  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
    SetAndroidAudioAttributesRequest request,
  ) async => SetAndroidAudioAttributesResponse();
  @override
  Future<SetAutomaticallyWaitsToMinimizeStallingResponse>
  setAutomaticallyWaitsToMinimizeStalling(
    SetAutomaticallyWaitsToMinimizeStallingRequest request,
  ) async => SetAutomaticallyWaitsToMinimizeStallingResponse();
  @override
  Future<SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse>
  setCanUseNetworkResourcesForLiveStreamingWhilePaused(
    SetCanUseNetworkResourcesForLiveStreamingWhilePausedRequest request,
  ) async => SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse();
  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async =>
      SetLoopModeResponse();
  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async =>
      SetPitchResponse();
  @override
  Future<SetPreferredPeakBitRateResponse> setPreferredPeakBitRate(
    SetPreferredPeakBitRateRequest request,
  ) async => SetPreferredPeakBitRateResponse();
  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest request,
  ) async => SetShuffleModeResponse();
  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
    SetShuffleOrderRequest request,
  ) async => SetShuffleOrderResponse();
  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
    SetSkipSilenceRequest request,
  ) async => SetSkipSilenceResponse();
  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async =>
      SetSpeedResponse();
  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async =>
      SetVolumeResponse();
  @override
  Future<SetWebCrossOriginResponse> setWebCrossOrigin(
    SetWebCrossOriginRequest request,
  ) async => SetWebCrossOriginResponse();
  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async {
    if (!_events.isClosed) await _events.close();
    return DisposeResponse();
  }
}
