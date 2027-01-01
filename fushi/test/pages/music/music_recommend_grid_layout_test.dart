import 'dart:async';
import 'dart:io';

import 'package:fushi/src/models/music_host.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugin_favorites.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/music/music_library_page.dart';
import 'package:fushi/src/pages/implementations/music/music_plugin_pages.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show ShellContentLayout;
import 'package:fushi/src/utils/components/fushi_cover_block.dart'
    show FushiCoverBlock;
import 'package:fushi/src/utils/components/fushi_poster_block.dart'
    show FushiPosterBlock;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart'
    show FushiIcon;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:fushi_music/music_plugin_host.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_music_host.dart';
import '../../helpers/test_platform_services.dart';
import '../../helpers/shell_layout.dart';
import '../../helpers/shortcut_scope.dart';

/// 推荐页「封面网格」版式（设计稿 2026-12-25 定稿）：每日推荐直接排当天的歌、内容
/// 重复的歌单栏目并成一栏、榜单带前三首、其余曲目段宽窗两两并排，不出现取色色块。
const String _pluginId = 'netease';

MusicPluginManifest _manifest({String name = '网易云音乐'}) =>
    MusicPluginManifest.fromJson(<String, Object?>{
      'id': _pluginId,
      'name': name,
      'version': '1.0.0',
      'api': 1,
      'capabilities': <String>['search', 'home', 'radio', 'playlist'],
    });

MusicPluginTrack _track(
  String id,
  String title,
  String artist, {
  String? cover,
}) => MusicPluginTrack(
  id: id,
  title: title,
  artists: <MusicPluginArtistRef>[MusicPluginArtistRef(name: artist)],
  durationMs: 200000,
  coverUrl: cover,
);

MusicPluginPlaylist _playlist(
  int i, {
  String? title,
  String? cover,
  int preview = 0,
}) => MusicPluginPlaylist(
  id: 'p$i',
  title: title ?? '歌单 $i',
  coverUrl: cover,
  previewTracks: <MusicPluginTrack>[
    for (int k = 0; k < preview; k++) _track('p$i-$k', '曲 $i-$k', '歌手'),
  ],
);

MusicPluginHomeSection _section(
  String id,
  String title,
  MusicPluginHomeKind kind,
  List<Object> items, {
  MusicPluginBrowseQuery? more,
}) => MusicPluginHomeSection(
  id: id,
  title: title,
  kind: kind,
  items: items,
  more: more,
);

class _NoLikes implements MusicPluginLikeHost {
  @override
  Future<List<MusicPluginManifest>> likeCapablePlugins() async =>
      const <MusicPluginManifest>[];

  @override
  Future<MusicPluginLikes?> likes(String pluginId) async => null;

  @override
  Future<void> setLiked(
    String pluginId,
    String trackId, {
    required bool liked,
  }) async {}
}

class _Source extends MusicPluginSource {
  _Source(super.manager, super.pluginId, this.sections, this.opened);

  final List<MusicPluginHomeSection> sections;
  final List<String> opened;

  @override
  Future<List<MusicPluginHomeSection>> home({bool refresh = false}) async =>
      sections;

  @override
  Future<({MusicPluginPlaylist playlist, List<MusicPluginTrack> tracks})>
  playlist(String id) async {
    opened.add(id);
    return (
      playlist: MusicPluginPlaylist(id: id, title: id),
      tracks: const <MusicPluginTrack>[],
    );
  }
}

class _Manager extends LocalMusicPluginManager {
  _Manager(Directory root)
    : super(
        ensureWritable: (String _) {},
        rootDir: root,
        httpClientFactory: HttpClient.new,
        log: (String _, String __, String ___) {},
      );

  List<MusicPluginHomeSection> sections = _sections;
  final List<String> opened = <String>[];
  List<InstalledMusicPlugin> installed = const <InstalledMusicPlugin>[];

  @override
  Future<List<InstalledMusicPlugin>> listInstalled() async => installed;

  @override
  MusicPluginSource source(String id) => _Source(this, id, sections, opened);
}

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

class _AppModel extends AppModel {
  _AppModel({
    required this.db,
    required this.favorites,
    required this.manager,
    required PreferencesRepository prefs,
    required Directory dir,
  }) : super(testPlatformServices()) {
    wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: dir);
    wireDatabaseForTesting(db);
  }

  final FushiDatabase db;
  final MusicPluginFavorites favorites;
  final _Manager manager;
  final _Backend backend = _Backend();

  late final MusicSession _session = MusicSession(
    engine: MusicPlayerEngine(backendFactory: () => backend),
    audio: audioCtrl,
    hasSystemMediaSession: platformServices.hasSystemMediaSession,
    audiobook: audiobookHost.audiobookSession,
    database: () => db,
    showMediaNotification: () => false,
    favorites: favorites,
  );

  @override
  MusicHost createMusicHost() => TestMusicHost(
    this,
    session: () => _session,
    pluginManager: () => manager,
  );
}

final List<MusicPluginHomeSection> _sections = <MusicPluginHomeSection>[
  _section('daily-songs', '每日推荐', MusicPluginHomeKind.tracks, <Object>[
    for (int i = 0; i < 32; i++) _track('d$i', '日推 $i', '歌手 $i'),
  ]),
  _section('daily-playlists', '每日推荐歌单', MusicPluginHomeKind.playlists, <Object>[
    for (int i = 0; i < 12; i++) _playlist(i),
  ]),
  _section('recent-songs', '最近播放', MusicPluginHomeKind.tracks, <Object>[
    for (int i = 0; i < 20; i++) _track('r$i', '最近 $i', '歌手 $i'),
  ]),
  _section('personalized', '推荐歌单', MusicPluginHomeKind.playlists, <Object>[
    for (int i = 1; i < 14; i++) _playlist(i),
  ]),
  _section('toplist', '排行榜', MusicPluginHomeKind.playlists, <Object>[
    for (int i = 100; i < 114; i++) _playlist(i, preview: 3),
  ]),
  _section('new-songs', '新歌速递', MusicPluginHomeKind.tracks, <Object>[
    for (int i = 0; i < 20; i++) _track('n$i', '新歌 $i', '歌手 $i'),
  ]),
];

void main() {
  group('musicRecommendMergeSections', () {
    test('合并后的栏目用后一栏的标题', () {
      expect(musicRecommendMergeSections(_sections)[1].title, '推荐歌单');
    });

    test('大半重复的歌单栏目并进前一栏：去重、保序，榜单与曲目不参与', () {
      final List<MusicPluginHomeSection> merged = musicRecommendMergeSections(
        _sections,
      );
      expect(merged.map((MusicPluginHomeSection s) => s.id), <String>[
        'daily-songs',
        'daily-playlists',
        'recent-songs',
        'toplist',
        'new-songs',
      ]);
      expect(
        merged[1].items.map((Object o) => (o as MusicPluginPlaylist).id),
        <String>[for (int i = 0; i < 14; i++) 'p$i'],
      );
    });

    test('重复不到一半、种类不同、带浏览条件的栏目各自保留', () {
      final MusicPluginHomeSection a = _section(
        'a',
        'A',
        MusicPluginHomeKind.playlists,
        <Object>[for (int i = 0; i < 6; i++) _playlist(i)],
      );
      final MusicPluginHomeSection few = _section(
        'few',
        'Few',
        MusicPluginHomeKind.playlists,
        <Object>[for (int i = 5; i < 12; i++) _playlist(i)],
      );
      final MusicPluginHomeSection filtered = _section(
        'filtered',
        'Filtered',
        MusicPluginHomeKind.playlists,
        a.items,
        more: const MusicPluginBrowseQuery(),
      );
      final MusicPluginHomeSection albums = _section(
        'albums',
        'Albums',
        MusicPluginHomeKind.albums,
        <Object>[
          for (int i = 0; i < 6; i++) MusicPluginAlbum(id: 'p$i', title: '$i'),
        ],
      );
      expect(
        musicRecommendMergeSections(<MusicPluginHomeSection>[
          a,
          few,
          filtered,
          albums,
        ]),
        <MusicPluginHomeSection>[a, few, filtered, albums],
      );
    });
  });

  test('封面列数随宽度增加，宽窗 10 列', () {
    expect(musicRecommendGridColumns(2234), 10);
    expect(musicRecommendGridColumns(600), 3);
    int last = 0;
    for (double w = 320; w < 4000; w += 20) {
      final int n = musicRecommendGridColumns(w);
      expect(n, greaterThanOrEqualTo(last));
      last = n;
    }
  });

  late FushiDatabase db;
  late Directory dir;
  late _AppModel app;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    dir = Directory.systemTemp.createTempSync('fushi_recommend_grid_');
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    app = _AppModel(
      db: db,
      favorites: MusicPluginFavorites(_NoLikes()),
      manager: _Manager(dir),
      prefs: prefs,
      dir: dir,
    );
  });

  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<void> pump(
    WidgetTester tester,
    Size size, {
    ShellContentLayout layout = ShellContentLayout.grid,
    double textScale = 1,
    Widget? body,
  }) async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
        child: TranslationProvider(
          child: withShortcutScope(
            MaterialApp(
              theme: shellLayoutTheme(layout),
              builder: (BuildContext context, Widget? child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  disableAnimations: true,
                  textScaler: TextScaler.linear(textScale),
                ),
                child: child!,
              ),
              home: Scaffold(
                body:
                    body ??
                    MusicPluginRecommendView(
                      sources: <MusicPluginManifest>[_manifest()],
                      showPersonal: false,
                    ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder key(String k) => find.byKey(ValueKey<String>(k));

  testWidgets('宽窗：日推封面与歌单同列对齐、曲目段并排、没有色块', (WidgetTester tester) async {
    await pump(tester, const Size(2274, 2400));

    // 2234 宽 10 列：文字占 2 列，日推排 8 首，第一首与歌单第三张左缘对齐。
    expect(key('music-plugin-daily-d7'), findsOneWidget);
    expect(key('music-plugin-daily-d8'), findsNothing);
    expect(
      tester.getTopLeft(key('music-plugin-daily-d0')).dx,
      moreOrLessEquals(
        tester.getTopLeft(key('music-plugin-card-playlist-p2')).dx,
        epsilon: 0.5,
      ),
    );
    expect(
      tester.getTopRight(key('music-plugin-daily-d7')).dx,
      moreOrLessEquals(
        tester.getTopRight(key('music-plugin-card-playlist-p9')).dx,
        epsilon: 0.5,
      ),
    );
    // 按键找：每月 1～8 号，日期和歌曲序号是同一个字。
    expect(
      tester
          .widget<Text>(key('music-plugin-daily-date-${_manifest().id}'))
          .data,
      '${DateTime.now().day}',
    );
    expect(find.text('推荐歌单'), findsOneWidget);
    expect(find.text('每日推荐歌单'), findsNothing);
    // 并排的曲目段各 2 列 5 行。
    expect(find.text('新歌 9'), findsOneWidget);
    expect(find.text('新歌 10'), findsNothing);

    // 榜单：4 张带前三首，其余 10 个缩成小图。
    expect(find.text('曲 103-2'), findsOneWidget);
    expect(find.text('曲 104-0'), findsNothing);
    expect(key('music-plugin-card-playlist-p113'), findsOneWidget);

    final Offset recent = tester.getTopLeft(find.text('最近播放'));
    final Offset fresh = tester.getTopLeft(find.text('新歌速递'));
    expect(recent.dy, fresh.dy);
    expect(fresh.dx, greaterThan(recent.dx + 1000));

    expect(find.byType(FushiPosterBlock), findsNothing);
    expect(find.byType(FushiCoverBlock), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('各种宽度与放大字号都不溢出', (WidgetTester tester) async {
    for (final double width in <double>[360, 620, 800, 1000, 1300, 1700]) {
      for (final double scale in <double>[1, 1.5]) {
        await pump(tester, Size(width, 6000), textScale: scale);
        expect(tester.takeException(), isNull, reason: '$width x $scale');
        expect(key('music-plugin-daily-d0'), findsOneWidget);
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('封面悬停才有播放键：点它播放歌单、不进详情', (WidgetTester tester) async {
    await pump(tester, const Size(1700, 2400));
    final Finder card = key('music-plugin-card-playlist-p0');
    final Finder play = find.descendant(
      of: card,
      matching: find.byTooltip(t.music_play_all),
    );
    expect(play.hitTestable(), findsNothing);

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(card));
    await tester.pumpAndSettle();
    expect(play.hitTestable(), findsOneWidget);
    await tester.tap(play);
    await tester.pump();
    expect(app.manager.opened, <String>['p0']);
    expect(find.byType(MusicPluginCollectionPage), findsNothing);
    // 空歌单会弹「不可播放」提示，等它收起。
    await tester.pumpAndSettle(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('手机窄屏：选中的来源名很长时下拉省略，不挤没页签、不溢出', (WidgetTester tester) async {
    final String longName = '很' * 30;
    app.manager.installed = <InstalledMusicPlugin>[
      InstalledMusicPlugin(
        id: _pluginId,
        enabled: true,
        info: MusicPluginPackageInfo(
          manifest: _manifest(name: longName),
          digest: 'd',
          signer: null,
          files: const <String>[],
        ),
      ),
    ];
    for (final double scale in <double>[1, 1.5]) {
      await pump(
        tester,
        const Size(360, 800),
        textScale: scale,
        body: MusicLibraryPage(key: ValueKey<double>(scale)),
      );
      await tester.tap(key('music-library-online-tab'));
      await tester.pumpAndSettle();

      final Finder menu = key('music-recommend-source-menu');
      final double shortWidth = tester.getSize(menu).width;
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(key('music-recommend-source-plugin:$_pluginId'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'x $scale');
      expect(
        find.descendant(of: menu, matching: find.text(longName)),
        findsOneWidget,
      );

      // 下拉整枚（含箭头）在屏内，点得到。
      final Finder arrow = find.descendant(
        of: menu,
        matching: find.byType(FushiIcon),
      );
      expect(tester.getSize(menu).width, greaterThan(shortWidth));
      expect(tester.getRect(arrow).right, lessThanOrEqualTo(360));
      expect(menu.hitTestable(), findsOneWidget);
      // 页签至少留住与下拉一样宽的一段（减去两者的间距），三个都点得到。
      final Finder tabs = key('music-library-online-subtabs');
      expect(
        tester.getSize(tabs).width,
        greaterThanOrEqualTo(tester.getSize(menu).width - 12.5),
      );
      for (final MusicLibrarySection s in <MusicLibrarySection>[
        MusicLibrarySection.recommend,
        MusicLibrarySection.sources,
        MusicLibrarySection.plugins,
      ]) {
        final Finder tab = key('music-online-tab-${s.name}');
        await tester.ensureVisible(tab);
        await tester.pumpAndSettle();
        expect(tab.hitTestable(), findsOneWidget, reason: '${s.name} x $scale');
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('拼贴布局仍是色块版式', (WidgetTester tester) async {
    await pump(
      tester,
      const Size(1700, 1600),
      layout: ShellContentLayout.collage,
    );
    expect(key('music-plugin-hero-poster-$_pluginId'), findsOneWidget);
    expect(key('music-plugin-daily-d0'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
