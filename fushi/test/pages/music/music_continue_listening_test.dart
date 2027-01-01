import 'dart:async';
import 'dart:io';

import 'package:fushi/src/models/music_host.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/music/music_library_page.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_page.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/music_plugin_host.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../../helpers/test_music_host.dart';
import '../../helpers/popup_mining_target_overrides.dart';
import '../../helpers/pump_real_until.dart';
import '../../helpers/test_platform_services.dart';
import '../../helpers/shortcut_scope.dart';

/// 记下每次整队打开（[openPair]）的假后端：重建队列 = 多一次 openPair。
class _Backend implements MusicOutputBackend {
  final StreamController<MusicBackendEvent> controller =
      StreamController<MusicBackendEvent>.broadcast(sync: true);
  final List<String> opened = <String>[];
  int plays = 0;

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
    opened.add(current.trackUid);
  }

  @override
  Future<void> replaceNext(
    MusicPlayItem? next, {
    MusicTransition transition = MusicTransition.gapless,
  }) async {}

  @override
  Future<void> play() async {
    plays++;
  }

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

class _AppModel extends AppModel {
  _AppModel({
    required this.db,
    required PreferencesRepository prefs,
    required Directory dir,
    required this.backend,
  }) : super(testPlatformServices()) {
    themeNotifier = _AppModelTheme();
    wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: dir);
    wireDatabaseForTesting(db);
    musicHost.wireMusicPluginManagerForTesting(
      LocalMusicPluginManager(
        ensureWritable: (String _) {},
        rootDir: Directory('${dir.path}/no-plugins'),
        httpClientFactory: HttpClient.new,
        log: (_, _, _) {},
      ),
    );
  }

  final FushiDatabase db;
  final _Backend backend;

  late final MusicSession _session = MusicSession(
    engine: MusicPlayerEngine(backendFactory: () => backend),
    audio: audioCtrl,
    hasSystemMediaSession: platformServices.hasSystemMediaSession,
    audiobook: audiobookHost.audiobookSession,
    database: () => db,
    showMediaNotification: () => false,
  );

  @override
  MusicHost createMusicHost() => TestMusicHost(this, session: () => _session);
}

/// [_AppModel] 覆写的 [ThemeNotifier] 成员。
class _AppModelTheme extends Fake implements ThemeNotifier {
  // 播放页（BaseSourcePage）的查词层读界面缩放；测试替身没跑 initialise、没有主题。
  @override
  double get appUiScale => 1.0;
}

MusicTracksCompanion _track(String uid, int no) => MusicTracksCompanion.insert(
  trackUid: uid,
  path: rootRegistry.toStored('/m/$uid.flac'),
  title: 'Song $uid',
  albumUid: const Value<String?>('al'),
  artistCredit: const Value<String?>('Singer'),
  discNo: const Value<int?>(1),
  trackNo: Value<int?>(no),
  durationMs: const Value<int?>(185000),
  fileMtimeAt: 1,
  fileSize: 1,
  addedAt: 1,
);

/// 建曲库（专辑 al：t1、t2；最近听过 t2）+ 假后端，挂上音乐库页。[before] 在挂页前
/// 拿引擎做准备（模拟迷你条上已经在放的那首）。
Future<({MusicPlayerEngine engine, _Backend backend})> _pumpLibrary(
  WidgetTester tester, {
  Future<void> Function(MusicPlayerEngine engine)? before,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1400, 900);
  addTearDown(tester.view.reset);
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final Directory dir = Directory.systemTemp.createTempSync(
    'fushi_music_continue_',
  );
  addTearDown(() => dir.deleteSync(recursive: true));
  final _Backend backend = _Backend();
  late final _AppModel app;
  await tester.runAsync(() async {
    await db.writeMusicScanBatch(
      MusicScanBatchWrite(
        tracks: <MusicTracksCompanion>[_track('t1', 1), _track('t2', 2)],
        albums: <MusicAlbumsCompanion>[
          MusicAlbumsCompanion.insert(
            albumUid: 'al',
            title: 'Night Album',
            albumArtistCredit: const Value<String?>('Singer'),
            addedAt: 1,
            updatedAt: 1,
          ),
        ],
        artists: const <MusicArtistsCompanion>[],
        credits: const <MusicTrackCreditsCompanion>[],
      ),
    );
    await db.startMusicPlayEvent(trackUid: 't2', startedAt: 1);
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    app = _AppModel(db: db, prefs: prefs, dir: dir, backend: backend);
    await before?.call(app.musicHost.musicSession.engine);
    // 准备里开播的那首：播放事件轮换与动态封面查询是真 IO，落定后再挂页（挂页后的假时钟
    // 推不动它们，曲库页读库会排在后面读不到）。
    await app.musicHost.musicSession.playEventWorkIdle;
  });

  LocaleSettings.setLocale(AppLocale.en);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        appProvider.overrideWith((Ref ref) => app),
        ...popupMiningTargetTestOverrides(),
      ],
      child: TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            theme: ThemeData(useMaterial3: true),
            builder: (BuildContext context, Widget? child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: const Scaffold(body: MusicLibraryPage()),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (engine: app.musicHost.musicSession.engine, backend: backend);
}

/// 等点按的结果到位：起播、读歌词是真 IO，交替放真实时间与推帧，只看 [done] 这个状态。
Future<void> _until(WidgetTester tester, bool Function() done, String what) =>
    pumpRealUntil(
      tester,
      done,
      what: what,
      pumpStep: const Duration(milliseconds: 20),
    );

/// 拆掉页面，等会话把播放事件写完（真 IO）再收尾。
Future<void> _leave(WidgetTester tester) async {
  final MusicSession session = ProviderScope.containerOf(
    tester.element(find.byType(MusicLibraryPage, skipOffstage: false)),
    listen: false,
  ).read(musicHostProvider).musicSession;
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(() => session.playEventWorkIdle);
  await tester.pump(const Duration(milliseconds: 500));
}

final Finder _hero = find.byKey(const ValueKey<String>('music-continue-hero'));

void main() {
  testWidgets('「继续收听」主卡：引擎空闲时从专辑那一首起播并进播放页（BUG-5259）', (
    WidgetTester tester,
  ) async {
    final (:MusicPlayerEngine engine, :_Backend backend) = await _pumpLibrary(
      tester,
    );
    expect(_hero, findsOneWidget);

    await tester.tap(_hero);
    await _until(
      tester,
      () =>
          find.byType(MusicLyricsPage).evaluate().isNotEmpty &&
          backend.opened.isNotEmpty,
      '进播放页并起播',
    );
    expect(find.byType(MusicLyricsPage), findsOneWidget, reason: '点卡进播放页');
    expect(backend.opened, <String>['t2']);
    expect(engine.current?.trackUid, 't2');
    expect(engine.queue.map((MusicPlayItem i) => i.trackUid), <String>[
      't1',
      't2',
    ]);

    await _leave(tester);
  });

  testWidgets('「继续收听」主卡：当前曲已是这首时不重建队列、暂停着就接着放，并进播放页（BUG-5259）', (
    WidgetTester tester,
  ) async {
    // 迷你条上已经是这首：随机播放的队列（t2 排第一），暂停着。
    final (:MusicPlayerEngine engine, :_Backend backend) = await _pumpLibrary(
      tester,
      before: (MusicPlayerEngine engine) async {
        await engine.playQueue(
          <MusicPlayItem>[
            MusicPlayItem(trackUid: 't1', path: '/m/t1.flac', title: 'Song t1'),
            MusicPlayItem(trackUid: 't2', path: '/m/t2.flac', title: 'Song t2'),
          ],
          startIndex: 1,
          shuffle: true,
        );
        await engine.pause();
      },
    );
    expect(engine.current?.trackUid, 't2');
    expect(engine.isPlaying, isFalse);
    final List<String> queueBefore = <String>[
      for (final MusicPlayItem i in engine.queue) i.trackUid,
    ];

    await tester.tap(_hero);
    await _until(
      tester,
      () =>
          find.byType(MusicLyricsPage).evaluate().isNotEmpty &&
          engine.isPlaying,
      '进播放页并接着放',
    );
    expect(find.byType(MusicLyricsPage), findsOneWidget, reason: '点卡进播放页');
    expect(backend.opened, <String>['t2'], reason: '没有再整队打开、从头重放');
    expect(engine.shuffled, isTrue, reason: '原队列原样保留');
    expect(<String>[
      for (final MusicPlayItem i in engine.queue) i.trackUid,
    ], queueBefore);
    expect(engine.current?.trackUid, 't2');
    expect(backend.plays, 1, reason: '暂停着就接着放');
    expect(engine.isPlaying, isTrue);

    await _leave(tester);
  });

  testWidgets('点歌曲：默认只在播放条里放；开了「点播放直接进播放页」就打开播放页（反馈 OS0rqfT2Yf）', (
    WidgetTester tester,
  ) async {
    final (:MusicPlayerEngine engine, backend: _) = await _pumpLibrary(tester);
    final PreferencesRepository prefs = ProviderScope.containerOf(
      tester.element(find.byType(MusicLibraryPage)),
      listen: false,
    ).read(appProvider).prefsRepo;
    final MusicPreferences musicPrefs = MusicPreferences(prefs);
    expect(musicPrefs.musicPlayOpensPlayer, isFalse, reason: '默认保持现状');
    await tester.tap(find.text(t.music_section_songs).first);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Song t1'));
    await _until(tester, () => engine.current?.trackUid == 't1', '起播点的那首');
    expect(engine.current?.trackUid, 't1');
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(MusicLyricsPage), findsNothing);

    await tester.runAsync(() => musicPrefs.setMusicPlayOpensPlayer(true));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Song t1').first);
    await _until(
      tester,
      () => find.byType(MusicLyricsPage).evaluate().isNotEmpty,
      '打开播放页',
    );
    expect(find.byType(MusicLyricsPage), findsOneWidget);

    await _leave(tester);
  });

  testWidgets('「继续收听」在曲库各分区是列表首块、随内容一起滚，不钉在列表上方', (WidgetTester tester) async {
    await _pumpLibrary(tester);
    Finder verticalScrollerOf(Finder child) => find.ancestor(
      of: child,
      matching: find.byWidgetPredicate(
        (Widget w) =>
            w is Scrollable &&
            axisDirectionToAxis(w.axisDirection) == Axis.vertical,
      ),
    );

    // 有条目的分区（默认停在「专辑」）：主卡与条目在同一个纵向滚动视图里、排在
    // 条目前面，跟着一起滚。艺人分区没有条目，主卡照样是它滚动视图的首块。
    final List<(String?, String?)> scrolling = <(String?, String?)>[
      (null, 'Night Album'),
      (t.music_section_songs, 'Song t1'),
      (t.music_section_artists, null),
    ];
    for (final (String? tab, String? itemText) in scrolling) {
      if (tab != null) {
        await tester.tap(find.text(tab).first);
        await tester.pumpAndSettle();
      }
      expect(_hero, findsOneWidget, reason: '分区 $tab');
      final Finder scroller = verticalScrollerOf(_hero);
      expect(scroller, findsWidgets, reason: '分区 $tab：主卡在分区的滚动视图里');
      if (itemText != null) {
        // 主卡自己也写着曲名 / 专辑名：只认主卡外面的条目。
        final Set<Element> inHero = find
            .descendant(of: _hero, matching: find.text(itemText))
            .evaluate()
            .toSet();
        final Finder item = find.descendant(
          of: scroller.first,
          matching: find.byElementPredicate(
            (Element e) =>
                !inHero.contains(e) &&
                e.widget is Text &&
                (e.widget as Text).data == itemText,
          ),
        );
        expect(item, findsWidgets, reason: '分区 $tab：条目与主卡同一个滚动视图');
        expect(
          tester.getRect(_hero).bottom,
          lessThanOrEqualTo(tester.getRect(item.first).top),
          reason: '分区 $tab：主卡排在条目前面',
        );
      }
    }

    // 空态分区（没有歌单 / 作品）：没有滚动视图，主卡排在最上面、占位语在下方。
    final List<(String, String)> empty = <(String, String)>[
      (t.music_section_playlists, t.music_playlists_empty),
      (t.music_section_works, t.music_works_empty),
    ];
    for (final (String tab, String placeholder) in empty) {
      await tester.tap(find.text(tab).first);
      await tester.pumpAndSettle();
      expect(_hero, findsOneWidget, reason: '分区 $tab');
      expect(
        tester.getRect(_hero).bottom,
        lessThan(tester.getRect(find.text(placeholder)).top),
        reason: '分区 $tab',
      );
    }

    await _leave(tester);
  });
}
