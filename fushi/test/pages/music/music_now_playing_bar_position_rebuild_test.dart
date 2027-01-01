// BUG-5897：播放中后端每个位置采样（mpv `time-pos`）都让引擎、会话各通知一次。底部
// 播放条以前对会话的每次通知都整条重建（局部主题 copyWith、取色配色、封面、按钮组），
// 音乐页一边放歌一边滚动时这些重建挤进滚动帧，掉帧。进度环自己按时钟定时读位置，
// 位置采样不该让整条重建；曲目 / 播放态变了照常重建。
import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' as widgets show debugOnRebuildDirtyWidget;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/music_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/music/music_now_playing_bar.dart';
import 'package:fushi/src/utils/components/fushi_now_playing_bar.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_music_host.dart';
import '../../helpers/test_platform_services.dart';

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
  Future<void> dispose() => controller.close();

  @override
  Future<MusicSignalPathSnapshot?> readSignalPath() async => null;

  @override
  Future<List<MusicAudioDevice>> listAudioDevices() async =>
      const <MusicAudioDevice>[];
}

class _BarAppModel extends AppModel {
  _BarAppModel({
    required FushiDatabase db,
    required this.backend,
    required PreferencesRepository prefs,
    required Directory dir,
  }) : _db = db,
       super(testPlatformServices()) {
    wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: dir);
    wireDatabaseForTesting(db);
  }

  final FushiDatabase _db;
  final _Backend backend;

  late final MusicPlayerEngine _engine = MusicPlayerEngine(
    backendFactory: () => backend,
  );

  late final MusicSession _session = MusicSession(
    engine: _engine,
    audio: audioCtrl,
    hasSystemMediaSession: false,
    audiobook: audiobookHost.audiobookSession,
    database: () => _db,
    showMediaNotification: () => false,
  );

  @override
  MusicHost createMusicHost() => TestMusicHost(this, session: () => _session);
}

void main() {
  late FushiDatabase db;
  late Directory dir;
  late _Backend backend;
  late _BarAppModel app;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    dir = Directory.systemTemp.createTempSync('fushi_bar_rebuild_');
    File(
      '${dir.path}${Platform.pathSeparator}song.flac',
    ).writeAsBytesSync(<int>[0]);
    backend = _Backend();
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    app = _BarAppModel(db: db, backend: backend, prefs: prefs, dir: dir);
  });

  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  MusicPlayItem item() => MusicPlayItem(
    trackUid: 'uid-1',
    path: '${dir.path}${Platform.pathSeparator}song.flac',
    title: 'Night Run',
    artist: 'YOASOBI',
    durationMs: 240000,
  );

  test('位置采样不升引擎 / 会话的状态修订号，但照常通知；播放态变了才升', () async {
    final MusicPlayerEngine engine = app.musicHost.musicSession.engine;
    await engine.playQueue(<MusicPlayItem>[item()]);
    backend.controller.add(
      const MusicBackendPosition(Duration(seconds: 1), Duration(minutes: 4)),
    );
    final int engineRev = engine.stateRevision;
    final int sessionRev = app.musicHost.musicSession.stateRevision;
    int engineTicks = 0;
    int sessionTicks = 0;
    void onEngine() => engineTicks++;
    void onSession() => sessionTicks++;
    engine.addListener(onEngine);
    app.musicHost.musicSession.addListener(onSession);
    addTearDown(() {
      engine.removeListener(onEngine);
      app.musicHost.musicSession.removeListener(onSession);
    });

    for (int i = 2; i < 30; i++) {
      backend.controller.add(
        MusicBackendPosition(Duration(seconds: i), const Duration(minutes: 4)),
      );
    }
    expect(engine.position, const Duration(seconds: 29));
    expect(engineTicks, 28, reason: '位置采样仍要通知（歌词、进度类监听方要它）');
    expect(sessionTicks, 28);
    expect(engine.stateRevision, engineRev, reason: '只是位置往前走，不是状态变化');
    expect(app.musicHost.musicSession.stateRevision, sessionRev);

    backend.controller.add(const MusicBackendPlaying(false));
    expect(engine.stateRevision, greaterThan(engineRev));
    expect(app.musicHost.musicSession.stateRevision, greaterThan(sessionRev));

    final int beforeDuration = engine.stateRevision;
    backend.controller.add(
      const MusicBackendPosition(Duration(seconds: 30), Duration(minutes: 5)),
    );
    expect(
      engine.stateRevision,
      greaterThan(beforeDuration),
      reason: '时长变了是状态变化（能否拖动、进度总长都看它）',
    );
  });

  testWidgets('底部播放条：位置采样不重建整条，播放态变了照常重建', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(tester.view.reset);
    await app.musicHost.musicSession.engine.playQueue(<MusicPlayItem>[item()]);
    backend.controller.add(const MusicBackendPlaying(true));
    LocaleSettings.setLocale(AppLocale.en);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
        child: TranslationProvider(
          child: MaterialApp(
            theme: ThemeData(useMaterial3: true),
            home: const Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: MusicNowPlayingBar(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(FushiNowPlayingBar), findsOneWidget);

    int barBuilds = 0;
    widgets.debugOnRebuildDirtyWidget = (Element e, bool _) {
      if (e.widget is FushiNowPlayingBar) barBuilds++;
    };
    addTearDown(() => widgets.debugOnRebuildDirtyWidget = null);

    for (int i = 1; i <= 40; i++) {
      backend.controller.add(
        MusicBackendPosition(
          Duration(milliseconds: i * 50),
          const Duration(minutes: 4),
        ),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    // 第一次采样带来了时长（状态变化），之后 39 次只是位置。
    expect(
      barBuilds,
      lessThanOrEqualTo(1),
      reason: '40 次位置采样把播放条整条重建了 $barBuilds 次（BUG-5897）',
    );

    barBuilds = 0;
    backend.controller.add(const MusicBackendPlaying(false));
    await tester.pump(const Duration(milliseconds: 16));
    expect(barBuilds, greaterThanOrEqualTo(1), reason: '暂停了：播放键要跟着换图标');

    widgets.debugOnRebuildDirtyWidget = null;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
