import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:fushi/src/media/music/music_view_style.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugin_collection_index.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugin_favorites.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugins.dart'
    show musicPluginTrackUid;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/music_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart' show kFushiDefaultSeed;
import 'package:fushi/src/pages/implementations/music/music_detail_layout.dart';
import 'package:fushi/src/pages/implementations/music/music_plugin_pages.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show ShellContentLayout;
import 'package:fushi/src/utils/components/fushi_cover_block.dart'
    show FushiCoverBlock;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:fushi_music/music_plugin_host.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/fushi_icon_fonts.dart';
import '../../helpers/shell_layout.dart';
import '../../helpers/shortcut_scope.dart';
import '../../helpers/test_music_host.dart';
import '../../helpers/test_platform_services.dart';

/// 在线音源的歌单 / 专辑 / 艺人详情页：与本地专辑 / 歌单同一套三栏，加上「在歌单里找」
/// 「常听的歌手」「定位到正在播」。真页面 + 真引擎，插件源与输出后端是内存替身（不出声）。
///
/// 设了 `FUSHI_MUSIC_DETAIL_PREVIEW_OUT=<目录>` 时另出真实像素预览图；
/// `FUSHI_MUSIC_DETAIL_PREVIEW_COVERS=<目录>` 是里面用的封面（`pl.jpg`、`t0.jpg`…）。
const String _pluginId = 'ne';

final String? _previewOut =
    Platform.environment['FUSHI_MUSIC_DETAIL_PREVIEW_OUT'];
final String? _previewCovers =
    Platform.environment['FUSHI_MUSIC_DETAIL_PREVIEW_COVERS'];

String? _cover(String name) =>
    _previewCovers == null ? null : '$_previewCovers/$name.jpg';

MusicPluginManifest _manifest() =>
    MusicPluginManifest.fromJson(<String, Object?>{
      'id': _pluginId,
      'name': '网易云音乐',
      'version': '1.0.0',
      'api': 1,
      'capabilities': <String>[
        'search',
        'album',
        'playlist',
        'artist',
        'stream',
        'collect',
        'mvStream',
        'artistAlbums',
        'artistMvs',
        'artistSimilar',
      ],
    });

MusicPluginArtistRef _by(String name, [String? id]) =>
    MusicPluginArtistRef(name: name, id: id ?? 'id-$name');

MusicPluginTrack _track(
  String id,
  String title,
  List<MusicPluginArtistRef> artists, {
  String? album,
  String? note,
  String? cover,
  int durationMs = 200000,
  int? trackNo,
  String? group,
  String? mvId,
}) => MusicPluginTrack(
  id: id,
  title: title,
  artists: artists,
  albumTitle: album,
  note: note,
  coverUrl: cover == null ? null : _cover(cover),
  durationMs: durationMs,
  trackNo: trackNo,
  group: group,
  mvId: mvId,
);

final List<MusicPluginTrack> _playlistTracks = <MusicPluginTrack>[
  _track(
    '1',
    '秒針を噛む',
    <MusicPluginArtistRef>[_by('ずっと真夜中でいいのに。')],
    album: '潜潜話',
    note: 'VIP',
    cover: 't0',
    durationMs: 260000,
  ),
  _track(
    '2',
    'Layla',
    <MusicPluginArtistRef>[_by('Eric Clapton'), _by('Derek and the Dominos')],
    album: 'Classic Eric Clapton',
    note: 'VIP',
    cover: 't1',
    durationMs: 423000,
  ),
  _track(
    '3',
    'ずうっといっしょ！',
    <MusicPluginArtistRef>[_by('キタニタツヤ')],
    album: 'ずうっといっしょ！',
    note: 'VIP',
    cover: 't2',
    durationMs: 184000,
    mvId: 'mv3',
  ),
  _track(
    '4',
    'Times Are Changing',
    <MusicPluginArtistRef>[_by('PROJECT ACES'), _by('Jon Underdown')],
    album: 'ACE COMBAT 8: WINGS OF THEVE',
    cover: 't4',
    durationMs: 301000,
  ),
  _track(
    '5',
    "I'm Awake",
    <MusicPluginArtistRef>[_by('Intervals')],
    album: 'The Shape Of Colour',
    note: 'VIP',
    cover: 't5',
    durationMs: 238000,
  ),
  _track(
    '6',
    'The Audacity',
    <MusicPluginArtistRef>[_by('Polyphia'), _by('Anomalie')],
    album: 'Remember That You Will Die',
    cover: 't6',
    durationMs: 144000,
  ),
  _track(
    '7',
    'Metamorphose',
    <MusicPluginArtistRef>[_by('初星学園'), _by('竹内アンナ')],
    album: 'メタモルフォーゼ',
    cover: 't7',
    durationMs: 204000,
  ),
  for (int i = 0; i < 53; i++)
    _track(
      'f$i',
      'Filler $i',
      <MusicPluginArtistRef>[
        _by(
          const <String>['初星学園', 'ずっと真夜中でいいのに。', 'Polyphia', 'Intervals'][i < 20
              ? 0
              : i < 34
              ? 1
              : i < 45
              ? 2
              : 3],
        ),
      ],
      album: 'Filler album ${i ~/ 4}',
      cover: 't${(i * 5 + 8) % 12}',
    ),
];

final List<MusicPluginTrack> _albumTracks = <MusicPluginTrack>[
  for (final (int i, String title) in const <String>[
    'Times Are Changing',
    'Skies Above Theve',
    'Stratosphere (piano)',
    'Carrier ~reprise~',
    'Afterburner (short ver.)',
    'Homecoming ~finale~',
  ].indexed)
    _track(
      'a$i',
      title,
      <MusicPluginArtistRef>[
        _by('PROJECT ACES'),
        if (i != 3) _by('Jon Underdown'),
      ],
      album: 'ACE COMBAT 8: WINGS OF THEVE Selected Tracks',
      trackNo: i + 1,
      group: i < 4 ? 'Main' : 'Bonus',
      durationMs: 130000 + i * 37000,
    ),
];

const String _bio =
    'Polyphia 是一支来自美国得克萨斯州普莱诺的前卫摇滚乐队，成立于 2010 年，以融合嘻哈节拍、'
    '流行旋律与高难度指弹的器乐作品著称，吉他手 Tim Henson 与 Scott LePage 的双吉他编排是他们最'
    '鲜明的标志。';

class _Source extends MusicPluginSource {
  _Source(this._owner, String id) : super(_owner, id);

  final _Manager _owner;

  @override
  Future<({MusicPluginPlaylist playlist, List<MusicPluginTrack> tracks})>
  playlist(String id) async => (
    playlist: MusicPluginPlaylist(
      id: id,
      title: 'shishamo_111喜欢的音乐',
      coverUrl: _cover('pl'),
      owner: 'shishamo_111',
      playCount: 2048,
      trackCount: _owner.trackCount ?? _playlistTracks.length,
    ),
    tracks: _playlistTracks,
  );

  @override
  Future<({MusicPluginAlbum album, List<MusicPluginTrack> tracks})> album(
    String id,
  ) async => (
    album: MusicPluginAlbum(
      id: id,
      title: 'ACE COMBAT 8: WINGS OF THEVE Selected Tracks',
      coverUrl: _cover('t4'),
      artists: <MusicPluginArtistRef>[
        _by('PROJECT ACES'),
        _by('Jon Underdown'),
      ],
      releaseDate: '2026-10-02',
      company: 'Bandai Namco Entertainment',
      description:
          '空战游戏《ACE COMBAT 8: WINGS OF THEVE》的精选曲集，收录游戏预告与主线任务中使用的六首曲目。',
      sourceUrl: 'https://example.com/a',
      related: <MusicPluginRelatedAlbum>[
        MusicPluginRelatedAlbum(
          album: MusicPluginAlbum(
            id: 'r1',
            title: 'ACE COMBAT 7 Original Soundtrack',
            coverUrl: _cover('t9'),
          ),
        ),
        MusicPluginRelatedAlbum(
          album: MusicPluginAlbum(
            id: 'r2',
            title: 'Aces at War',
            coverUrl: _cover('t5'),
          ),
          label: '同系列',
        ),
      ],
    ),
    tracks: _albumTracks,
  );

  @override
  Future<
    ({
      MusicPluginArtist artist,
      List<MusicPluginAlbum> albums,
      List<MusicPluginTrack> tracks,
    })
  >
  artist(String id) async => (
    artist: MusicPluginArtist(
      id: id,
      name: 'Polyphia',
      coverUrl: _cover('p0'),
      description: _bio,
      intro: _owner.withIntro
          ? const <MusicPluginIntroSection>[
              MusicPluginIntroSection(title: 'History', text: 'Long story.'),
            ]
          : const <MusicPluginIntroSection>[],
      stats: const MusicPluginArtistStats(
        trackCount: 143,
        albumCount: 21,
        fanCount: 128000,
      ),
    ),
    albums: const <MusicPluginAlbum>[],
    tracks: <MusicPluginTrack>[
      for (int i = 0; i < 5; i++)
        _track(
          'p$i',
          const <String>[
            'The Audacity',
            'Playing God',
            'G.O.A.T.',
            'Ego Death',
            'ABC',
          ][i],
          <MusicPluginArtistRef>[_by('Polyphia'), if (i == 0) _by('Anomalie')],
          album: i < 2 ? 'Remember That You Will Die' : 'New Levels New Devils',
          cover: 'p${i % 4}',
          durationMs: 144000 + i * 21000,
        ),
    ],
  );

  @override
  Future<MusicPluginPage<MusicPluginAlbum>> artistAlbums(
    String artistId, {
    int page = 0,
    int pageSize = 30,
  }) async {
    _owner.albumPages.add(page);
    return MusicPluginPage<MusicPluginAlbum>(
      items: <MusicPluginAlbum>[
        for (int i = 0; i < 30; i++)
          MusicPluginAlbum(
            id: 'al$page-$i',
            title: page == 0 && i == 0
                ? 'Remember That You Will Die'
                : 'Album ${page * 30 + i}',
            coverUrl: _cover('t${(i + 5) % 12}'),
            year: 2022 - i % 9,
          ),
      ],
      hasMore: page < 2,
    );
  }

  @override
  Future<MusicPluginPage<MusicPluginMv>> artistMvs(
    String artistId, {
    int page = 0,
    int pageSize = 30,
  }) async => const MusicPluginPage<MusicPluginMv>(
    items: <MusicPluginMv>[MusicPluginMv(id: 'mv1', title: 'Playing God MV')],
    hasMore: false,
  );

  @override
  Future<List<MusicPluginArtist>> similarArtists(String artistId) async =>
      <MusicPluginArtist>[
        for (int i = 0; i < _owner.similarCount; i++)
          MusicPluginArtist(
            id: 's$i',
            name: const <String>[
              'Intervals',
              'G5 Project',
              'Christone "Kingfish" Ingram',
            ][i % 3],
            coverUrl: _cover('s${i % 4}'),
          ),
      ];
}

class _Manager extends LocalMusicPluginManager {
  _Manager(Directory root)
    : super(
        ensureWritable: (String _) {},
        rootDir: root,
        httpClientFactory: HttpClient.new,
        log: (String _, String __, String ___) {},
      );

  int? trackCount;
  int similarCount = 3;
  bool withIntro = false;
  final List<int> albumPages = <int>[];

  @override
  MusicPluginSource source(String id) => _Source(this, id);
}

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

/// 静音后端：只记下开了哪首。
class _Backend implements MusicOutputBackend {
  final StreamController<MusicBackendEvent> controller =
      StreamController<MusicBackendEvent>.broadcast(sync: true);
  final List<String> opened = <String>[];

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
  }) async => opened.add(current.title);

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
    required this.manager,
    required PreferencesRepository prefs,
    required Directory dir,
  }) : super(testPlatformServices()) {
    wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: dir);
    wireDatabaseForTesting(db);
  }

  final FushiDatabase db;
  final _Manager manager;
  final _Backend backend = _Backend();

  late final MusicSession session = MusicSession(
    engine: MusicPlayerEngine(backendFactory: () => backend),
    audio: audioCtrl,
    hasSystemMediaSession: platformServices.hasSystemMediaSession,
    audiobook: audiobookHost.audiobookSession,
    database: () => db,
    showMediaNotification: () => false,
    favorites: MusicPluginFavorites(_NoLikes()),
  );

  @override
  MusicHost createMusicHost() =>
      TestMusicHost(this, session: () => session, pluginManager: () => manager);
}

enum _Skin { fushi, apple, eink }

ThemeData _theme(
  _Skin skin, {
  Brightness brightness = Brightness.dark,
  TextStyle base = const TextStyle(),
}) => buildFushiThemeData(
  scheme: buildFushiColorScheme(
    seedColor: kFushiDefaultSeed,
    brightness: skin == _Skin.eink ? Brightness.light : brightness,
  ),
  textTheme: FushiTypeScale.buildTextTheme(base),
  eink: skin == _Skin.eink,
  glassDesign: skin == _Skin.apple,
);

/// 拼贴布局：曲目在这里才有「色块」画法。
final ThemeData collage = shellLayoutTheme(
  ShellContentLayout.collage,
  base: _theme(_Skin.fushi),
);

final ThemeData coverGrid = gridShellTheme(base: _theme(_Skin.fushi));

ValueKey<String> _key(String v) => ValueKey<String>(v);

void main() {
  group('MusicPluginCollectionIndex', () {
    MusicPluginCollectionIndex index(
      List<MusicPluginTrack> tracks, {
      int? declared,
    }) => MusicPluginCollectionIndex(tracks, declaredCount: declared);

    test('找歌：曲名 / 歌手 / 专辑都能命中，多个词要都命中，回原下标', () {
      final MusicPluginCollectionIndex i = index(_playlistTracks);
      expect(i.find('layla'), <int>[1]);
      expect(i.find('derek'), <int>[1], reason: '第二位歌手');
      expect(i.find('SHAPE of'), <int>[4], reason: '专辑名，不分大小写');
      expect(i.find('audacity polyphia'), <int>[5], reason: '分别落在曲名和歌手');
      expect(i.find('layla polyphia'), isEmpty);
      expect(i.find('  '), hasLength(_playlistTracks.length));
    });

    test('常听的歌手：合唱各算一首，按首数再按先出现的排，只有一首的不算', () {
      final List<MusicPluginTopArtist> top = index(<MusicPluginTrack>[
        _track('1', 'a', <MusicPluginArtistRef>[_by('A'), _by('B')]),
        _track('2', 'b', <MusicPluginArtistRef>[_by('B')]),
        _track('3', 'c', <MusicPluginArtistRef>[_by('C'), _by('C')]),
        _track('4', 'd', <MusicPluginArtistRef>[_by('D'), _by('B')]),
        _track('5', 'e', <MusicPluginArtistRef>[_by('A'), _by('D')]),
      ]).topArtists;
      expect(
        <(String, int)>[
          for (final MusicPluginTopArtist a in top) (a.artist.name, a.count),
        ],
        <(String, int)>[('B', 3), ('A', 2), ('D', 2)],
        reason: 'C 在同一首里写了两遍仍只算一首',
      );
    });

    test('常听的歌手：同名不同 id 是两位；没有 id 的并进唯一同名的那位', () {
      const MusicPluginArtistRef bare = MusicPluginArtistRef(name: 'X');
      final List<MusicPluginTopArtist> merged = index(<MusicPluginTrack>[
        _track('1', 'a', const <MusicPluginArtistRef>[bare]),
        _track('2', 'b', <MusicPluginArtistRef>[_by('X', 'x1')]),
      ]).topArtists;
      expect(merged.single.count, 2);
      expect(merged.single.artist.id, 'x1');
      final List<MusicPluginTopArtist> split = index(<MusicPluginTrack>[
        for (final String id in const <String>['x1', 'x2', 'x1', 'x2', 'x1'])
          _track('t$id', 'a', <MusicPluginArtistRef>[_by('X', id)]),
      ]).topArtists;
      expect(
        <(String?, int)>[
          for (final MusicPluginTopArtist a in split) (a.artist.id, a.count),
        ],
        <(String?, int)>[('x1', 3), ('x2', 2)],
      );
    });

    test('平台说的总数比回来的多才算没加载全', () {
      expect(index(_playlistTracks, declared: 3011).partial, isTrue);
      expect(index(_playlistTracks, declared: 3011).total, 3011);
      expect(index(_playlistTracks, declared: 3).partial, isFalse);
      expect(index(_playlistTracks).total, _playlistTracks.length);
    });
  });

  late FushiDatabase db;
  late Directory dir;
  late _AppModel app;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    dir = Directory.systemTemp.createTempSync('fushi_plugin_detail_');
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    app = _AppModel(db: db, manager: _Manager(dir), prefs: prefs, dir: dir);
  });

  tearDown(() async {
    MusicViewStyleStore.instance.resetForTesting();
    await db.close();
    dir.deleteSync(recursive: true);
  });

  final Map<String, Widget> pages = <String, Widget>{
    '歌单': MusicPluginCollectionPage.playlist(
      manifest: _manifest(),
      playlist: const MusicPluginPlaylist(id: 'pl', title: 'Playlist'),
    ),
    '专辑': MusicPluginCollectionPage.album(
      manifest: _manifest(),
      album: const MusicPluginAlbum(id: 'al', title: 'Album'),
    ),
    '艺人': MusicPluginArtistPage(
      manifest: _manifest(),
      artist: const MusicPluginArtist(id: 'ar', name: 'Polyphia'),
    ),
  };

  Future<void> pump(
    WidgetTester tester,
    Widget home, {
    Size size = const Size(1720, 930),
    _Skin skin = _Skin.fushi,
    double textScale = 1,
    ThemeData? theme,
    Key? boundary,
    bool settle = true,
    EdgeInsets? padding,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
        child: TranslationProvider(
          child: withShortcutScope(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                key: UniqueKey(),
                debugShowCheckedModeBanner: false,
                theme: theme ?? _theme(skin),
                builder: (BuildContext context, Widget? child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    disableAnimations: true,
                    textScaler: TextScaler.linear(textScale),
                    padding: padding,
                  ),
                  child: child!,
                ),
                // 同一个测试里换页 / 换尺寸都从头挂 MaterialApp（根不拆：拆了会把
                // 应用模型一起 dispose）；底下垫一页，详情页才有返回键。
                initialRoute: '/detail',
                locale: const Locale('zh', 'CN'),
                supportedLocales: const <Locale>[Locale('zh', 'CN')],
                localizationsDelegates: GlobalMaterialLocalizations.delegates,
                routes: <String, WidgetBuilder>{
                  '/': (_) => const SizedBox.shrink(),
                  '/detail': (_) => home,
                },
              ),
            ),
          ),
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  /// 让引擎播 [id]（静音后端）。
  Future<void> playing(WidgetTester tester, String id) async {
    unawaited(
      app.session.engine.playQueue(<MusicPlayItem>[
        MusicPlayItem(
          trackUid: musicPluginTrackUid(_pluginId, id),
          title: 'Times Are Changing',
          artist: 'PROJECT ACES / Jon Underdown',
          path: '',
          durationMs: 301000,
          coverPath: _cover('t4'),
        ),
      ]),
    );
    await tester.pumpAndSettle();
  }

  Finder inColumn(Finder f) => find.descendant(
    of: find.byType(BookDetailLayout),
    matching: f,
    skipOffstage: false,
  );

  group('三栏布局', () {
    for (final MapEntry<String, Widget> page in pages.entries) {
      for (final _Skin skin in _Skin.values) {
        testWidgets('${page.key} · ${skin.name}：宽 / 中 / 窄与 360 大字号都不溢出', (
          WidgetTester tester,
        ) async {
          LocaleSettings.setLocale(AppLocale.zhCn);
          for (final (Size size, double scale) in const <(Size, double)>[
            (Size(1720, 930), 1),
            (Size(1000, 800), 1),
            (Size(390, 844), 1),
            (Size(360, 720), 1.6),
          ]) {
            await pump(
              tester,
              page.value,
              size: size,
              skin: skin,
              textScale: scale,
            );
            expect(
              tester.takeException(),
              isNull,
              reason: '$size × $scale 不溢出',
            );
            expect(find.byType(BookDetailLayout), findsOneWidget);
            // 滚到底也不溢出。
            await tester.drag(
              find.byKey(_key('media-poster-detail-scroll')),
              const Offset(0, -2400),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          }
          await unmount(tester);
        });
      }
    }
  });

  testWidgets('歌单：排法切换在「曲目」那一行，不在右上角；切成色块再切回', (WidgetTester tester) async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    final Finder blocks = find.byKey(_key('music-detail-style-blocks'));
    // 封面网格布局下曲目只有单列行一种画法：不出按了没反应的切换键。
    await pump(tester, pages['歌单']!, theme: coverGrid);
    expect(blocks, findsNothing);
    await pump(tester, pages['歌单']!, theme: collage);
    expect(blocks, findsOneWidget);
    expect(find.byType(FushiCoverBlock), findsNothing);
    final double heading = tester
        .getCenter(find.text(t.music_detail_tracks_heading))
        .dy;
    expect(tester.getCenter(blocks).dy, closeTo(heading, 12));
    // 图标外面包着分段控件自己的命中区，点的是那一段。
    await tester.tap(blocks, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(
      MusicViewStyleStore.instance.effective(
        MusicViewKind.tracks,
        MusicViewStyle.list,
      ),
      MusicViewStyle.blocks,
    );
    expect(find.byType(FushiCoverBlock), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.tap(
      find.byKey(_key('music-detail-style-list')),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    expect(find.byType(FushiCoverBlock), findsNothing);
    await unmount(tester);
  });

  testWidgets('专辑：单列 / 双列切换，封面网格布局下也生效', (WidgetTester tester) async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    await pump(tester, pages['专辑']!, theme: coverGrid);
    double top(String id) =>
        tester.getTopLeft(find.byKey(_key('music-plugin-track-$id'))).dy;
    expect(top('a1'), greaterThan(top('a0')));
    await tester.tap(
      find.byKey(_key('music-detail-style-columns')),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    expect(top('a1'), top('a0'), reason: '双列：两首同一行');
    expect(top('a2'), greaterThan(top('a0')));
    expect(tester.takeException(), isNull);
    await tester.tap(
      find.byKey(_key('music-detail-style-list')),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    expect(top('a1'), greaterThan(top('a0')));
    await unmount(tester);
  });

  testWidgets('歌单：找歌只滤列表，点一首仍以整张歌单为队列', (WidgetTester tester) async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    await pump(tester, pages['歌单']!);
    final Finder field = find.descendant(
      of: find.byKey(_key('music-detail-find')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, 'polyphia audacity');
    await tester.pumpAndSettle();
    expect(find.text(t.music_detail_tracks_found(count: 1)), findsOneWidget);
    expect(find.byKey(_key('music-plugin-track-6')), findsOneWidget);
    expect(find.byKey(_key('music-plugin-track-1')), findsNothing);
    await tester.tap(find.text('The Audacity'));
    await tester.pumpAndSettle();
    expect(app.backend.opened, <String>['The Audacity']);
    expect(app.session.engine.queue, hasLength(_playlistTracks.length));
    await tester.enterText(field, 'zzz');
    await tester.pumpAndSettle();
    expect(find.text(t.music_detail_find_empty(query: 'zzz')), findsOneWidget);
    unawaited(app.session.engine.stop());
    await unmount(tester);
  });

  testWidgets('歌单：常听的歌手按曲目数排；没加载全时说明口径', (WidgetTester tester) async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    await pump(tester, pages['歌单']!);
    expect(find.text(t.music_detail_top_artists), findsOneWidget);
    Finder row(String name) =>
        find.byKey(_key('music-plugin-top-artist-id-$name'));
    // 初星学園 1 + 20，ずっと真夜中 1 + 14，Polyphia 1 + 11，Intervals 1 + 8。
    for (final (String name, int count) in const <(String, int)>[
      ('初星学園', 21),
      ('ずっと真夜中でいいのに。', 15),
      ('Polyphia', 12),
      ('Intervals', 9),
    ]) {
      expect(
        find.descendant(
          of: row(name),
          matching: find.text(t.music_tracks_count(count: count)),
        ),
        findsOneWidget,
      );
    }
    final int loaded = _playlistTracks.length;
    expect(
      find.text(t.music_detail_top_artists_partial(count: loaded)),
      findsNothing,
    );

    app.manager.trackCount = 3011;
    await pump(tester, pages['歌单']!);
    expect(find.text(t.music_tracks_count(count: 3011)), findsOneWidget);
    expect(
      find.text(t.music_detail_tracks_loaded(loaded: loaded, total: 3011)),
      findsOneWidget,
    );
    expect(
      find.text(t.music_detail_top_artists_partial(count: loaded)),
      findsOneWidget,
    );
    await unmount(tester);
  });

  testWidgets('歌单：定位到正在播——不在本歌单时没有，被滤掉时先清过滤，两种排法都滚得到', (
    WidgetTester tester,
  ) async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    await pump(tester, pages['歌单']!);
    final Finder locate = find.byKey(_key('music-plugin-collection-locate'));
    expect(locate, findsNothing);
    await playing(tester, 'elsewhere');
    expect(locate, findsNothing);
    await playing(tester, 'f50');
    expect(locate, findsOneWidget);
    final Finder target = find.byKey(_key('music-plugin-track-f50'));
    expect(target, findsNothing, reason: '懒列表还没建到');
    await tester.tap(locate);
    await tester.pumpAndSettle();
    expect(target.hitTestable(), findsOneWidget);

    // 色块排法。
    unawaited(
      MusicViewStyleStore.instance.set(
        MusicViewKind.tracks,
        MusicViewStyle.blocks,
      ),
    );
    await tester.pumpAndSettle();
    final ScrollableState scroll = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byKey(_key('media-poster-detail-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    scroll.position.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.tap(locate);
    await tester.pumpAndSettle();
    expect(target.hitTestable(), findsOneWidget);

    // 被过滤掉：清掉再滚过去。
    scroll.position.jumpTo(0);
    await tester.pumpAndSettle();
    final Finder field = find.descendant(
      of: find.byKey(_key('music-detail-find')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, 'layla');
    await tester.pumpAndSettle();
    await tester.tap(locate);
    await tester.pumpAndSettle();
    expect(target.hitTestable(), findsOneWidget);
    unawaited(app.session.engine.stop());
    await unmount(tester);
  });

  testWidgets('窄屏歌单：找歌收成图标，点开才出输入框，再点收起并清空', (WidgetTester tester) async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    await pump(tester, pages['歌单']!, size: const Size(390, 844));
    expect(find.byKey(_key('music-detail-find')), findsNothing);
    expect(find.byKey(_key('music-detail-style-toggle')), findsOneWidget);
    final Finder toggle = find.byKey(_key('music-detail-find-toggle'));
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byKey(_key('music-detail-find')),
        matching: find.byType(EditableText),
      ),
      'layla',
    );
    await tester.pumpAndSettle();
    expect(find.text(t.music_detail_tracks_found(count: 1)), findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.byKey(_key('music-detail-find')), findsNothing);
    expect(find.text(t.music_detail_tracks_found(count: 1)), findsNothing);
    await unmount(tester);
  });

  testWidgets('封面与播放那一行左右边对齐，快捷动作同一条左边线', (WidgetTester tester) async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    for (final MapEntry<String, Widget> page in pages.entries) {
      for (final _Skin skin in _Skin.values) {
        await pump(tester, page.value, skin: skin);
        final Finder poster = find.byKey(_key('book-detail-poster'));
        final Rect cover = tester.getRect(poster);
        final Rect row = tester.getRect(find.byType(MusicDetailPlayButtons));
        final String where = '${page.key} · ${skin.name}';
        expect(cover.left, row.left, reason: where);
        expect(cover.right, row.right, reason: where);
        expect(
          tester
              .getRect(
                find.byKey(
                  _key(
                    page.key == '艺人'
                        ? 'music-plugin-artist-follow'
                        : 'music-plugin-collection-download',
                  ),
                ),
              )
              .left,
          row.left,
          reason: where,
        );
        // 图没出来时也有底色撑满整个封面位，不是只露出内收的投影。
        final DecoratedBox base = tester.widget<DecoratedBox>(
          find.ancestor(of: poster, matching: find.byType(DecoratedBox)).first,
        );
        expect((base.decoration as BoxDecoration).color, isNotNull);
        expect(tester.takeException(), isNull);
      }
      // 手机：封面左边与播放键左边对齐。
      await pump(tester, page.value, size: const Size(390, 844));
      expect(
        tester.getRect(find.byKey(_key('book-detail-poster'))).left,
        tester.getRect(find.byType(MusicDetailPlayButtons)).left,
      );
    }
    await unmount(tester);
  });

  testWidgets('有没有 MV 键，各行的专辑列左边与时长右边都对齐', (WidgetTester tester) async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    Finder inRow(String id, String text) => find.descendant(
      of: find.byKey(_key('music-plugin-track-$id')),
      matching: find.text(text),
    );
    for (final _Skin skin in <_Skin>[_Skin.fushi, _Skin.apple]) {
      await pump(tester, pages['歌单']!, skin: skin);
      expect(find.byKey(_key('music-plugin-track-mv-3')), findsOneWidget);
      // 第 3 首曲名与专辑同名，专辑列是后一个。
      expect(
        tester.getRect(inRow('3', 'ずうっといっしょ！').last).left,
        tester.getRect(inRow('2', 'Classic Eric Clapton')).left,
        reason: skin.name,
      );
      expect(
        tester.getRect(inRow('3', '3:04')).right,
        tester.getRect(inRow('2', '7:03')).right,
        reason: skin.name,
      );
      await pump(tester, pages['歌单']!, skin: skin, size: const Size(390, 844));
      expect(
        tester.getRect(inRow('3', '3:04')).right,
        tester.getRect(inRow('2', '7:03')).right,
        reason: '手机 · ${skin.name}',
      );
    }
    await unmount(tester);
  });

  testWidgets('专辑：编号行、分组标题、资料、关联作品、打开原站都在', (WidgetTester tester) async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    await pump(tester, pages['专辑']!);
    for (final String key in const <String>[
      'music_plugin_collection_play',
      'music_plugin_collection_shuffle',
      'music-plugin-collection-collect',
      'music_plugin_album_open_source',
      'music-plugin-album-related',
      'music-plugin-related-r1',
      'music-plugin-related-r2',
      'music-plugin-track-group-Main',
      'music-plugin-track-group-Bonus',
      'music-plugin-artist-link-id-PROJECT ACES',
    ]) {
      expect(inColumn(find.byKey(_key(key))), findsOneWidget, reason: key);
    }
    expect(find.text('2026-10-02'), findsOneWidget);
    expect(find.text('Bandai Namco Entertainment'), findsOneWidget);
    expect(find.byKey(_key('music-detail-find')), findsNothing);
    // 与专辑同一组歌手的行不再逐行写歌手；不同的才写。
    expect(
      find.descendant(
        of: find.byKey(_key('music-plugin-track-a0')),
        matching: find.textContaining('PROJECT ACES'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(_key('music-plugin-track-a3')),
        matching: find.text('PROJECT ACES'),
      ),
      findsOneWidget,
    );
    await unmount(tester);
  });

  testWidgets('艺人：热门下有专辑横排，「全部」进专辑页签并按滚动续页', (WidgetTester tester) async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    await pump(tester, pages['艺人']!);
    expect(app.manager.albumPages, <int>[0]);
    expect(find.byKey(_key('music-plugin-artist-strip-al0-0')), findsOneWidget);
    expect(find.byKey(_key('music-plugin-artist-follow')), findsOneWidget);
    // 三位相似艺人右栏放得下，不另出页签；简介是一段普通文字，也没有「详情」页签。
    expect(find.byKey(_key('music-plugin-similar-s2')), findsOneWidget);
    expect(find.text(t.music_artist_similar), findsOneWidget);
    expect(find.text(t.music_plugin_artist_tab_details), findsNothing);
    final Finder all = find.byKey(_key('music-plugin-artist-albums-all'));
    await tester.ensureVisible(all);
    await tester.pumpAndSettle();
    await tester.tap(all);
    await tester.pumpAndSettle();
    expect(find.byKey(_key('music-plugin-artist-strip-al0-0')), findsNothing);
    for (int i = 0; i < 20; i++) {
      await tester.drag(
        find.byKey(_key('media-poster-detail-scroll')),
        const Offset(0, -900),
      );
      await tester.pumpAndSettle();
    }
    expect(app.manager.albumPages, <int>[0, 1, 2]);
    await unmount(tester);
  });

  testWidgets('艺人：相似艺人多了进页签，有分段介绍时有「详情」页签', (WidgetTester tester) async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    app.manager
      ..similarCount = 9
      ..withIntro = true;
    await pump(tester, pages['艺人']!);
    expect(find.byKey(_key('music-plugin-similar-s5')), findsOneWidget);
    expect(find.byKey(_key('music-plugin-similar-s6')), findsNothing);
    await tester.tap(find.byKey(_key('music-plugin-similar-all')));
    await tester.pumpAndSettle();
    expect(find.byKey(_key('music-plugin-artist-s8')), findsOneWidget);
    await tester.tap(find.text(t.music_plugin_artist_tab_details));
    await tester.pumpAndSettle();
    expect(find.text('Long story.'), findsOneWidget);
    await unmount(tester);
  });

  final String? out = _previewOut;
  if (out == null || out.isEmpty) return;

  group('预览图', () {
    setUpAll(() async {
      await loadFushiIconFonts();
      final List<Object?> manifest =
          jsonDecode(await rootBundle.loadString('FontManifest.json'))
              as List<Object?>;
      for (final Map<String, Object?> f
          in manifest.cast<Map<String, Object?>>()) {
        final FontLoader loader = FontLoader(f['family']! as String);
        for (final Object? font in f['fonts']! as List<Object?>) {
          loader.addFont(
            rootBundle.load(
              (font! as Map<String, Object?>)['asset']! as String,
            ),
          );
        }
        await loader.load();
      }
      Future<void> load(String family, List<String> files) async {
        final FontLoader loader = FontLoader(family);
        for (final String f in files.where(
          (String f) => File(f).existsSync(),
        )) {
          loader.addFont(
            Future<ByteData>.value(
              ByteData.sublistView(File(f).readAsBytesSync()),
            ),
          );
        }
        await loader.load();
      }

      final String root = Platform.environment['FLUTTER_ROOT'] ?? '';
      await load('PreviewLatin', <String>[
        for (final String w in const <String>['Regular', 'Medium', 'Bold'])
          '$root/bin/cache/artifacts/material_fonts/Roboto-$w.ttf',
      ]);
      await load('PreviewCJK', const <String>[
        r'C:\Windows\Fonts\msyh.ttc',
        r'C:\Windows\Fonts\msyhbd.ttc',
      ]);
      await load('PreviewJP', const <String>[
        r'C:\Windows\Fonts\YuGothM.ttc',
        r'C:\Windows\Fonts\YuGothB.ttc',
      ]);
    });

    const TextStyle base = TextStyle(
      fontFamily: 'PreviewLatin',
      fontFamilyFallback: <String>['PreviewCJK', 'PreviewJP'],
    );
    for (final (String name, String page, Size size, _Skin skin, String track)
        in const <(String, String, Size, _Skin, String)>[
          ('playlist-wide', '歌单', Size(1720, 930), _Skin.fushi, '4'),
          ('album-wide', '专辑', Size(1720, 930), _Skin.fushi, 'a0'),
          ('artist-wide', '艺人', Size(1720, 930), _Skin.fushi, ''),
          ('playlist-phone', '歌单', Size(390, 844), _Skin.fushi, '4'),
          ('playlist-medium', '歌单', Size(1040, 930), _Skin.fushi, '4'),
          ('playlist-apple', '歌单', Size(1720, 930), _Skin.apple, '4'),
          ('artist-apple', '艺人', Size(1720, 930), _Skin.apple, ''),
          ('playlist-eink', '歌单', Size(1720, 930), _Skin.eink, '4'),
          ('artist-phone', '艺人', Size(390, 844), _Skin.fushi, ''),
        ]) {
      testWidgets(name, (WidgetTester tester) async {
        LocaleSettings.setLocale(AppLocale.zhCn);
        const Key boundary = ValueKey<String>('preview');
        // 前面的用例在假时钟里起的同一张图的加载永远不会完成，却还占着缓存键。
        imageCache
          ..clear()
          ..clearLiveImages();
        await pump(
          tester,
          pages[page]!,
          size: size,
          theme: _theme(skin, base: base).copyWith(
            platform: size.width < 600
                ? TargetPlatform.android
                : TargetPlatform.windows,
          ),
          boundary: boundary,
          settle: false,
          padding: EdgeInsets.only(top: size.width < 600 ? 32 : 40),
        );
        if (track.isNotEmpty) await playing(tester, track);
        // 封面解码与取色在真实异步里完成。
        for (int i = 0; i < 80; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        final RenderRepaintBoundary box = tester
            .renderObject<RenderRepaintBoundary>(find.byKey(boundary));
        await tester.runAsync(() async {
          final ui.Image image = await box.toImage(
            pixelRatio: size.width < 600 ? 2 : 1,
          );
          final ByteData? png = await image.toByteData(
            format: ui.ImageByteFormat.png,
          );
          File('$out/$name.png')
            ..createSync(recursive: true)
            ..writeAsBytesSync(png!.buffer.asUint8List());
        });
        unawaited(app.session.engine.stop());
        await unmount(tester);
      });
    }
  });
}
