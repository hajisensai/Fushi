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
import 'package:fushi/src/media/music/plugin_client/music_plugins.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/music/music_plugin_pages.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:fushi_music/music_plugin_host.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_music_host.dart';
import '../helpers/test_platform_services.dart';

/// 歌单详情页（[MusicPluginCollectionPage]）打开的是插件账号的「喜欢」歌单时，喜欢 /
/// 取消喜欢一首后要按喜欢集合修订号重拉曲目（`_onFavoritesChanged`）。
///
/// 真 [MusicPluginFavorites]（插件侧换成内存替身）、真 [MusicSession]、真页面；插件源
/// 的 `playlist` 按替身里的喜欢集合现算曲目，所以列表变化来自真实的重拉，而不是测试
/// 直接改 UI 数据。
const String _pluginId = 'ne';
const String _likedPlaylistId = 'fav-ne';

MusicPluginManifest _manifest() =>
    MusicPluginManifest.fromJson(<String, Object?>{
      'id': _pluginId,
      'name': 'NE',
      'version': '1.0.0',
      'api': 1,
      'capabilities': <String>['search', 'login', 'account', 'like'],
    });

MusicPluginTrack _track(String id) =>
    MusicPluginTrack(id: id, title: 'Track $id', artists: const []);

/// 平台账号侧：喜欢集合 + 喜欢 / 取消喜欢。
class _Platform implements MusicPluginLikeHost {
  final Set<String> liked = <String>{'1'};

  @override
  Future<List<MusicPluginManifest>> likeCapablePlugins() async =>
      <MusicPluginManifest>[_manifest()];

  @override
  Future<MusicPluginLikes?> likes(String pluginId) async => MusicPluginLikes(
    trackIds: <String>{...liked},
    playlist: const MusicPluginPlaylist(id: _likedPlaylistId, title: 'Liked'),
  );

  @override
  Future<void> setLiked(
    String pluginId,
    String trackId, {
    required bool liked,
  }) async {
    liked ? this.liked.add(trackId) : this.liked.remove(trackId);
  }
}

typedef _Playlist = ({
  MusicPluginPlaylist playlist,
  List<MusicPluginTrack> tracks,
});

/// 插件源：`playlist(id)` 的结果取自平台当前状态（喜欢歌单 = 喜欢集合）。
/// [_Manager.cached] 里有的歌单 `cachedPlaylist` 给它（上次的内容）；[_Manager.freshGate] 不为
/// null 时新结果等它放行，[_Manager.freshError] 不为 null 时新结果抛它。
class _Source extends MusicPluginSource {
  _Source(
    _Manager super.manager,
    super.pluginId,
    this.platform,
    this.calls,
    this.owner,
  );

  final _Platform platform;
  final List<String> calls;
  final _Manager owner;

  @override
  Future<_Playlist?> cachedPlaylist(String id) async => owner.cached[id];

  @override
  Future<_Playlist> playlist(String id) async {
    calls.add(id);
    if (owner.freshGate case final Completer<void> gate) await gate.future;
    if (owner.freshError case final Exception e) throw e;
    final List<String> ids = id == _likedPlaylistId
        ? (platform.liked.toList()..sort())
        : <String>['9'];
    return (
      playlist: MusicPluginPlaylist(id: id, title: 'Liked'),
      tracks: <MusicPluginTrack>[for (final String t in ids) _track(t)],
    );
  }
}

class _Manager extends LocalMusicPluginManager {
  _Manager(this.platform, Directory root)
    : super(
        ensureWritable: (String _) {},
        rootDir: root,
        httpClientFactory: HttpClient.new,
        log: (String _, String __, String ___) {},
      );

  final _Platform platform;
  final List<String> playlistCalls = <String>[];
  final Map<String, _Playlist> cached = <String, _Playlist>{};
  Completer<void>? freshGate;
  Exception? freshError;

  @override
  MusicPluginSource source(String id) =>
      _Source(this, id, platform, playlistCalls, this);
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

void main() {
  late FushiDatabase db;
  late Directory dir;
  late _Platform platform;
  late MusicPluginFavorites favorites;
  late _AppModel app;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    dir = Directory.systemTemp.createTempSync('fushi_plugin_collection_');
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    platform = _Platform();
    favorites = MusicPluginFavorites(platform);
    await favorites.refresh();
    app = _AppModel(
      db: db,
      favorites: favorites,
      manager: _Manager(platform, dir),
      prefs: prefs,
      dir: dir,
    );
  });

  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<void> pumpPage(
    WidgetTester tester,
    String playlistId, {
    bool settle = true,
  }) async {
    LocaleSettings.setLocale(AppLocale.en);
    final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
    FushiToast.navigatorKey = navigator;
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigator,
            theme: ThemeData(useMaterial3: true),
            builder: (BuildContext context, Widget? child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: MusicPluginCollectionPage.playlist(
              manifest: _manifest(),
              playlist: MusicPluginPlaylist(id: playlistId, title: 'Liked'),
            ),
          ),
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  Finder trackRow(String id) =>
      find.byKey(ValueKey<String>('music-plugin-track-$id'));

  testWidgets('喜欢歌单：喜欢 / 取消喜欢后按修订号重拉曲目，列表跟着变', (WidgetTester tester) async {
    await pumpPage(tester, _likedPlaylistId);
    expect(app.manager.playlistCalls, <String>[_likedPlaylistId]);
    expect(trackRow('1'), findsOneWidget);
    expect(trackRow('2'), findsNothing);

    unawaited(favorites.toggle(musicPluginPlayItem(_pluginId, _track('2'))));
    await tester.pumpAndSettle();
    expect(app.manager.playlistCalls, <String>[
      _likedPlaylistId,
      _likedPlaylistId,
    ], reason: '喜欢集合修订号变了：喜欢歌单要重拉');
    expect(trackRow('2'), findsOneWidget, reason: '新喜欢的歌出现在列表里');

    unawaited(favorites.toggle(musicPluginPlayItem(_pluginId, _track('1'))));
    await tester.pumpAndSettle();
    expect(app.manager.playlistCalls, hasLength(3));
    expect(trackRow('1'), findsNothing, reason: '取消喜欢的歌从列表消失');
    expect(trackRow('2'), findsOneWidget);

    // 重拉到相同内容不算变化：修订号不动，不白白重拉。
    unawaited(favorites.refreshPlugin(_pluginId));
    await tester.pumpAndSettle();
    expect(app.manager.playlistCalls, hasLength(3));

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('首次打开先显示上次的内容，新结果到了换上', (WidgetTester tester) async {
    app.manager.cached['other'] = (
      playlist: const MusicPluginPlaylist(id: 'other', title: 'Liked'),
      tracks: <MusicPluginTrack>[_track('old')],
    );
    final Completer<void> gate = app.manager.freshGate = Completer<void>();
    await pumpPage(tester, 'other', settle: false);
    await tester.pumpAndSettle();
    expect(trackRow('old'), findsOneWidget, reason: '新结果还没到：先显示缓存');
    expect(trackRow('9'), findsNothing);

    gate.complete();
    await tester.pumpAndSettle();
    expect(trackRow('9'), findsOneWidget, reason: '新结果到了换上');
    expect(trackRow('old'), findsNothing);
    expect(app.manager.playlistCalls, <String>['other']);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('显示着缓存时新结果失败：保留缓存并提示', (WidgetTester tester) async {
    app.manager.cached['other'] = (
      playlist: const MusicPluginPlaylist(id: 'other', title: 'Liked'),
      tracks: <MusicPluginTrack>[_track('old')],
    );
    final Completer<void> gate = app.manager.freshGate = Completer<void>();
    app.manager.freshError = const MusicPluginException('network down');
    await pumpPage(tester, 'other', settle: false);
    await tester.pumpAndSettle();
    expect(trackRow('old'), findsOneWidget);

    gate.complete();
    await tester.pump();
    await tester.pump();
    expect(trackRow('old'), findsOneWidget, reason: '保留上次的内容，不换成错误页');
    expect(find.textContaining('network down'), findsOneWidget);

    FushiToast.debugReset();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('没有缓存时等新结果；新结果失败照常显示错误页', (WidgetTester tester) async {
    app.manager.freshError = const MusicPluginException('network down');
    await pumpPage(tester, 'other');
    expect(trackRow('9'), findsNothing);
    expect(find.textContaining('network down'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('普通歌单：喜欢集合变化不触发重拉', (WidgetTester tester) async {
    await pumpPage(tester, 'other');
    expect(app.manager.playlistCalls, <String>['other']);
    expect(trackRow('9'), findsOneWidget);

    unawaited(favorites.toggle(musicPluginPlayItem(_pluginId, _track('2'))));
    await tester.pumpAndSettle();
    expect(app.manager.playlistCalls, <String>['other']);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
