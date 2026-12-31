// 曲库页把已配对设备的音乐与本机曲目排在一起（反馈 OS0rqfT2Yf）：歌曲 / 专辑 / 艺人 / 搜索四处
// 一致，带设备图标；设备离线时条目留着，点了提示并重新探测、不起播。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/server/interconnect_music_catalog.dart';
import 'package:fushi/src/media/music/server/interconnect_music_client.dart';
import 'package:fushi/src/media/music/server/music_device_library.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/music/music_device_badge.dart';
import 'package:fushi/src/pages/implementations/music/music_library_page.dart';
import 'package:fushi/src/pages/implementations/music/music_server_pages.dart';
import 'package:fushi/src/pages/implementations/music/music_unified_search.dart'
    show kMusicSearchDebounce, kMusicSearchLocalSource;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/server/music_server.dart';
import 'package:fushi_music/music_plugin_host.dart'
    show LocalMusicPluginManager;
import 'package:material_ui/material_ui.dart';

import '../../helpers/memory_prefs.dart';
import '../../helpers/shortcut_scope.dart';
import '../../helpers/test_platform_services.dart';

class _Catalog extends InterconnectMusicCatalog {
  _Catalog(super.hosts);

  List<MusicDeviceLibrary> _list = const <MusicDeviceLibrary>[];
  int forced = 0;

  @override
  List<MusicDeviceLibrary> get devices => _list;

  void show(List<MusicDeviceLibrary> next) {
    _list = next;
    notifyListeners();
  }

  @override
  Future<void> refresh({bool force = false}) async {
    if (force) forced++;
  }
}

MusicRemoteTrackRow _row(String uid) => MusicRemoteTrackRow(
  trackUid: uid,
  kind: 'fushi_host',
  sourceKey: 'h1',
  itemId: uid,
  title: 'Device Song $uid',
  artist: 'Aimer',
  albumId: 'al1',
  createdAt: 0,
  updatedAt: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final InterconnectMusicHosts hosts = InterconnectMusicHosts(
    () => throw StateError('no network in this test'),
  );

  MusicDeviceLibrary library({required bool online}) => MusicDeviceLibrary(
    device: MusicDeviceSource(hostKey: 'h1', name: 'Living PC', online: online),
    browser: hosts.browserHandle('h1', 'Living PC'),
    albums: const <MusicServerAlbum>[
      MusicServerAlbum(id: 'al1', title: 'Device Album', artist: 'Aimer'),
    ],
    artists: const <MusicServerArtist>[
      MusicServerArtist(id: 'ar1', name: 'Aimer', albumCount: 1),
    ],
    tracks: <MusicDeviceTrack>[
      (row: _row('d1'), artistIds: const <String>['ar1']),
    ],
    discAlbumIds: const <String>{'al1'},
  );

  Future<({_Catalog catalog, AppModel app})> pump(
    WidgetTester tester, {
    required bool online,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..musicHost.wireMusicPluginManagerForTesting(
        LocalMusicPluginManager(
          ensureWritable: (String _) {},
          rootDir: Directory(
            '${Directory.systemTemp.path}/fushi-music-devices-no-plugins',
          ),
          httpClientFactory: HttpClient.new,
          log: (_, _, _) {},
        ),
      );
    final _Catalog catalog = _Catalog(hosts);
    addTearDown(catalog.dispose);
    final InterconnectMusicCatalog? saved = InterconnectMusicCatalog.instance;
    addTearDown(() => InterconnectMusicCatalog.instance = saved);
    InterconnectMusicCatalog.instance = catalog;
    await ensureMemoryPrefs(app, tester: tester);
    LocaleSettings.setLocale(AppLocale.en);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
        child: TranslationProvider(
          child: withShortcutScope(
            MaterialApp(
              theme: ThemeData(useMaterial3: true),
              builder: (BuildContext context, Widget? child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              home: Scaffold(body: MusicLibraryPage(deviceCatalog: catalog)),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 本机曲库是空的：设备目录到了之前是空态。
    expect(find.text(t.music_library_empty), findsOneWidget);
    catalog.show(<MusicDeviceLibrary>[library(online: online)]);
    await tester.pumpAndSettle();
    return (catalog: catalog, app: app);
  }

  Future<void> section(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).first);
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle(const Duration(seconds: 5));
  }

  testWidgets('专辑 / 歌曲 / 艺人三个分区都列出设备上的内容并带设备图标', (WidgetTester tester) async {
    await pump(tester, online: true);
    expect(find.text(t.music_library_empty), findsNothing);
    expect(find.bySemanticsLabel(RegExp('Living PC')), findsWidgets);
    expect(
      find.byKey(const ValueKey<String>('music-server-album-h1-al1')),
      findsOneWidget,
    );

    await section(tester, t.music_section_songs);
    expect(find.text('Device Song d1'), findsOneWidget);
    expect(find.byType(MusicDeviceBadge), findsOneWidget);
    expect(find.textContaining('Living PC'), findsWidgets);

    await section(tester, t.music_section_artists);
    await tester.tap(find.byKey(const ValueKey<String>('music-artist-ar1')));
    await tester.pumpAndSettle();
    expect(find.text('Device Song d1'), findsOneWidget);
    await close(tester);
  });

  testWidgets('「光盘」页也列设备上的光盘专辑', (WidgetTester tester) async {
    await pump(tester, online: true);
    await section(tester, t.music_section_discs);
    expect(
      find.byKey(const ValueKey<String>('music-library-discs')),
      findsOneWidget,
    );
    expect(find.text('Device Album'), findsWidgets);
  });

  testWidgets('设备离线：条目留着，点歌曲 / 专辑只提示并重新探测，不起播、不推页面', (
    WidgetTester tester,
  ) async {
    final (:_Catalog catalog, :AppModel app) = await pump(
      tester,
      online: false,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('music-server-album-h1-al1')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MusicServerAlbumPage), findsNothing);
    expect(catalog.forced, 1);

    await section(tester, t.music_section_songs);
    await tester.tap(find.text('Device Song d1'));
    await tester.pumpAndSettle();
    expect(catalog.forced, 2);
    expect(app.musicHost.musicSession.engine.queue, isEmpty);

    // 设备回来：同一行变成可播，不用重开页面。
    catalog.show(<MusicDeviceLibrary>[library(online: true)]);
    await tester.pumpAndSettle();
    expect(find.text('Device Song d1'), findsOneWidget);
    expect(
      find.textContaining(t.music_device_offline_label(name: 'Living PC')),
      findsNothing,
    );
    await close(tester);
  });

  testWidgets('搜索：设备上的歌曲 / 专辑 / 艺人与本机一起搜；按「本地」过滤时不列', (
    WidgetTester tester,
  ) async {
    await pump(tester, online: false);
    await tester.tap(find.byKey(const ValueKey<String>('music_open_search')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('music-search-page-field')),
      'device',
    );
    await tester.pump(kMusicSearchDebounce + const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    final Finder song = find.byKey(
      const ValueKey<String>('music-search-song-device-h1-d1'),
    );
    final Finder album = find.byKey(
      const ValueKey<String>('music-search-server-album-h1-al1'),
    );
    expect(song, findsOneWidget);
    expect(album, findsOneWidget);

    // 离线设备也有自己的来源 chip。
    expect(
      find.byKey(const ValueKey<String>('music-search-source-h1')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(
        const ValueKey<String>('music-search-source-$kMusicSearchLocalSource'),
      ),
    );
    await tester.pumpAndSettle();
    expect(song, findsNothing);
    expect(album, findsNothing);
    await close(tester);
  });
}
