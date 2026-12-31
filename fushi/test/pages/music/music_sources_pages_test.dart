// 音乐「在线 › 来源」视图与「推荐」来源 chip：排序 / 开关写回偏好时保留暂时不在场的来源；
// 「全部」里服务器那排专辑跟着数据源（换 storefront = 换浏览器）重新拉取；选中的来源消失后
// chip 与内容一起回到「全部」；服务器从推荐页 chip 进入：专辑 → 曲目。

import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/lyrics/lyrics_provider_list.dart';
import 'package:fushi/src/media/music/music_online_sources.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/pages/implementations/music/apple/apple_music_sources_layout.dart';
import 'package:fushi/src/utils/components/fushi_reorderable_column.dart'
    show FushiReorderableDragHandle;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/pages/implementations/music/apple/apple_music_list_layout.dart';
import 'package:fushi/src/utils/components/settings_shared.dart'
    show AdaptiveSettingsSection, SettingsFieldGroup;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:fushi/src/pages/implementations/music/music_apple_music_pages.dart';
import 'package:fushi/src/pages/implementations/music/music_server_pages.dart';
import 'package:fushi/src/pages/implementations/music/music_sources_page.dart';
import 'package:fushi/src/pages/implementations/music/music_server_settings.dart';
import 'package:fushi/src/pages/implementations/music/music_sources_recommend.dart';
import 'package:fushi/src/settings/settings_detail_page.dart';
import 'package:fushi/src/settings/settings_schema_services.dart'
    show buildMusicServersDestination;
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/server/music_server.dart';
import 'package:fushi_engine/media/music/server/subsonic_server_config.dart';
import 'package:fushi_music/fushi_music.dart' show MusicPluginRelay;
import 'package:fushi_music/music_plugin_host.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/cover_block_title_finder.dart';
import '../../helpers/fake_music_plugin_relay.dart';
import '../../helpers/pump_real_until.dart';
import '../../helpers/test_platform_services.dart';
import '../../helpers/shortcut_scope.dart';

/// 假服务器：记 [listAlbums] 调了几次，专辑名带 serverId 以区分数据源。
class _FakeBrowser implements MusicServerBrowser {
  _FakeBrowser(this.serverId);

  @override
  final String serverId;

  @override
  String get displayName => 'Navidrome';

  int listAlbumsCalls = 0;

  @override
  MusicServerKind get kind => MusicServerKind.subsonic;

  @override
  Future<MusicServerPage<MusicServerAlbum>> listAlbums({
    int offset = 0,
    int limit = kMusicServerPageSize,
    MusicServerAlbumSort sort = MusicServerAlbumSort.name,
  }) async {
    listAlbumsCalls++;
    return MusicServerPage<MusicServerAlbum>(
      items: <MusicServerAlbum>[
        MusicServerAlbum(id: 'a1', title: 'Album $serverId', artist: 'Band'),
      ],
    );
  }

  @override
  Future<List<MusicServerTrack>> albumTracks(
    String albumId,
  ) async => const <MusicServerTrack>[
    MusicServerTrack(id: 't1', title: 'First', trackNo: 1, durationMs: 61000),
    MusicServerTrack(id: 't2', title: 'Second', trackNo: 2),
  ];

  @override
  Future<List<MusicServerArtist>> listArtists() async =>
      const <MusicServerArtist>[];

  @override
  Future<List<MusicServerAlbum>> artistAlbums(String artistId) async =>
      const <MusicServerAlbum>[];

  @override
  Future<MusicServerPage<MusicServerPlaylist>> listPlaylists({
    int offset = 0,
    int limit = kMusicServerPageSize,
  }) async => const MusicServerPage<MusicServerPlaylist>(
    items: <MusicServerPlaylist>[],
  );

  @override
  Future<List<MusicServerTrack>> playlistTracks(String playlistId) async =>
      const <MusicServerTrack>[];

  @override
  Future<MusicServerSearchResult> search(
    String query, {
    int limit = 30,
  }) async => const MusicServerSearchResult();

  @override
  MusicServerStream streamFor(MusicServerTrack track, {int? maxBitrateKbps}) =>
      MusicServerStream(
        uri: Uri.parse('http://navi/rest/stream?id=${track.id}'),
        transcoded: false,
      );

  @override
  Uri? coverUri(String? coverRef, {int size = kMusicServerCoverSize}) => null;

  @override
  void close() {}
}

LocalMusicPluginManager _noPlugins({MusicPluginRelay? relay}) =>
    LocalMusicPluginManager(
      relay: relay,
      ensureWritable: (String _) {},
      rootDir: Directory(
        '${Directory.systemTemp.path}/fushi-music-sources-test-no-plugins',
      ),
      httpClientFactory: HttpClient.new,
      log: (_, _, _) {},
    );

typedef _Env = ({AppModel app, PreferencesRepository prefs});

/// YouTube 启用开关的写入卡在 [gate] 上，直到测试放行：用来造「写入途中切走」。
class _GatedPrefs extends PreferencesRepository {
  _GatedPrefs(super.db);

  final Completer<void> gate = Completer<void>();

  @override
  Future<void> setPref(String key, dynamic value) async {
    if (key == 'music_youtube_enabled') {
      await gate.future;
    }
    await super.setPref(key, value);
  }
}

/// 真 IO / 数据库在 testWidgets 的假时钟里不会完成：环境搭建与偏好写入一律走 runAsync。
Future<_Env> _env(
  WidgetTester tester, {
  bool gatedPrefs = false,
  MusicPluginRelay? relay,
}) async {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final PreferencesRepository prefs = gatedPrefs
      ? _GatedPrefs(db)
      : PreferencesRepository(db);
  await tester.runAsync(prefs.loadFromDb);
  // 不建临时目录：这些页面不碰数据库目录下的文件。
  final Directory dir = Directory.systemTemp;
  final AppModel app = AppModel(testPlatformServices())
    ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: dir)
    ..wireDatabaseForTesting(db)
    ..musicHost.wireMusicPluginManagerForTesting(_noPlugins(relay: relay));
  return (app: app, prefs: prefs);
}

Widget _host(AppModel app, Widget home, {bool glass = false}) {
  LocaleSettings.setLocale(AppLocale.en);
  return ProviderScope(
    overrides: [appProvider.overrideWith((Ref ref) => app)],
    child: TranslationProvider(
      child: withShortcutScope(
        MaterialApp(
          theme: glass
              ? buildFushiThemeData(
                  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
                  textTheme: Typography.material2021().black,
                  glassDesign: true,
                ).copyWith(platform: TargetPlatform.macOS)
              : ThemeData(useMaterial3: true),
          builder: (BuildContext context, Widget? child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: glass
              ? FushiGlassScope(child: Scaffold(body: home))
              : Scaffold(body: home),
        ),
      ),
    ),
  );
}

SubsonicServerConfig _subsonic(String id, {bool enabled = true}) =>
    SubsonicServerConfig(
      id: id,
      name: 'Server $id',
      serverUrl: Uri.parse('https://$id.example.invalid'),
      apiKey: 'k',
      enabled: enabled,
    );

List<LyricsProviderEntry> _stored(PreferencesRepository prefs) =>
    parseLyricsProviders(MusicPreferences(prefs).musicOnlineSourcesRaw);

bool _chipSelected(WidgetTester tester, String key) =>
    tester.widget<FushiChoiceChip>(find.byKey(ValueKey<String>(key))).selected;

/// 让真 IO（插件目录、内存库查询）在真时钟里落地，再把帧推平。
Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 3; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('来源页「添加 › 服务器」推的是 设置 › 在线服务 › 媒体服务器 里那一页（同一棵树）', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1600);
    addTearDown(tester.view.reset);
    final _Env env = await _env(tester);
    await tester.pumpWidget(_host(env.app, const MusicOnlineSourcesView()));
    await _settle(tester);

    await tester.tap(find.text(t.music_sources_add));
    await _settle(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('music_sources_add_server')),
    );
    await _settle(tester);

    final SettingsDetailPage page = tester.widget<SettingsDetailPage>(
      find.byType(SettingsDetailPage),
    );
    expect(page.subPageBuilder, equals(buildMusicServersDestination));
    expect(find.byType(MusicServerSettingsBody), findsOneWidget);
    expect(find.text(t.music_server_bitrate_title), findsOneWidget);

    // 添加服务器弹窗：地址 / 名称 / 账号 / 口令 / 密钥与明文开关是同一张分组卡。
    await tester.tap(
      find.byKey(const ValueKey<String>('music_server_add_subsonic')),
    );
    await _settle(tester);
    expect(tester.takeException(), isNull);
    final Finder group = find.byType(SettingsFieldGroup);
    expect(group, findsOneWidget);
    expect(
      find.descendant(of: group, matching: find.byType(EditableText)),
      findsNWidgets(5),
    );
    expect(
      find.descendant(
        of: group,
        matching: find.text(t.music_server_field_api_key_hint),
      ),
      findsOneWidget,
    );
    await _teardown(tester);
  });

  testWidgets('来源页：排序 / 开关写回时，停用中的服务器的顺序与隐藏原样保留', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1600);
    addTearDown(tester.view.reset);
    final _Env env = await _env(tester);
    // b 被停用（这次加载不到），它在偏好里排最前且被隐藏。
    await tester.runAsync(() async {
      final MusicPreferences musicPrefs = MusicPreferences(env.prefs);
      await musicPrefs.setMusicSubsonicServers(<SubsonicServerConfig>[
        _subsonic('a'),
        _subsonic('b', enabled: false),
        _subsonic('c'),
      ]);
      await musicPrefs.setMusicOnlineSourcesRaw(
        serializeLyricsProviders(const <LyricsProviderEntry>[
          LyricsProviderEntry(id: 'server:subsonic-b', enabled: false),
          LyricsProviderEntry(id: 'server:subsonic-a', enabled: true),
          LyricsProviderEntry(id: 'server:subsonic-c', enabled: true),
        ]),
      );
    });
    await tester.pumpWidget(_host(env.app, const MusicOnlineSourcesView()));
    await _settle(tester);

    expect(
      find.byKey(const ValueKey<String>('music-source-server:subsonic-b')),
      findsNothing,
    );
    // a 下移一位：可见顺序 c, a, apple-music, youtube（后两者是关着时的占位行）。
    await tester.tap(
      find.byKey(const ValueKey<String>('music-source-down-server:subsonic-a')),
    );
    await _settle(tester);
    expect(
      _stored(env.prefs).map((LyricsProviderEntry e) => e.id).toList(),
      <String>[
        'server:subsonic-b',
        'server:subsonic-c',
        'server:subsonic-a',
        kAppleMusicSourceKey,
        kYoutubeMusicSourceKey,
      ],
    );
    expect(_stored(env.prefs).first.enabled, isFalse);

    // 关掉 c 的显示。
    await tester.tap(
      find.descendant(
        of: find.byKey(
          const ValueKey<String>('music-source-toggle-server:subsonic-c'),
        ),
        matching: find.byType(Switch),
      ),
    );
    await _settle(tester);
    final Map<String, bool> enabled = <String, bool>{
      for (final LyricsProviderEntry e in _stored(env.prefs)) e.id: e.enabled,
    };
    expect(enabled['server:subsonic-c'], isFalse);
    expect(enabled['server:subsonic-b'], isFalse, reason: '不在场的条目不被改动');
    expect(enabled['server:subsonic-a'], isTrue);

    // 重新启用 b：回到最前、仍隐藏。
    final List<MusicOrderedSource> back = (await tester.runAsync(() async {
      await MusicPreferences(env.prefs).setMusicSubsonicServers(
        <SubsonicServerConfig>[_subsonic('a'), _subsonic('b'), _subsonic('c')],
      );
      return loadOrderedMusicOnlineSources(env.app);
    }))!;
    expect(back.first.source.key, 'server:subsonic-b');
    expect(back.first.enabled, isFalse);
    await _teardown(tester);
  });

  testWidgets('来源页：中继目录变化时旧列表留到新列表读完，不清成加载态', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1600);
    addTearDown(tester.view.reset);
    final FakeMusicPluginRelay relay = FakeMusicPluginRelay();
    final _Env env = await _env(tester, relay: relay);
    await tester.pumpWidget(_host(env.app, const MusicOnlineSourcesView()));
    final Finder row = find.byKey(
      const ValueKey<String>('music-source-$kAppleMusicSourceKey'),
    );
    await pumpRealUntil(
      tester,
      () => row.evaluate().isNotEmpty,
      what: '来源列表读完',
    );

    relay.gate = Completer<void>();
    relay.controller.add(null);
    for (int i = 0; i < 5; i++) {
      await tester.pump();
      expect(row, findsOneWidget);
    }
    // 新列表多了一个插件：等它出现才算读完换上，旧行仍在原处。
    relay.plugins.add(fakeRelayedMusicPlugin('demo'));
    relay.gate!.complete();
    await pumpRealUntil(
      tester,
      () => find
          .byKey(const ValueKey<String>('music-source-plugin:demo'))
          .evaluate()
          .isNotEmpty,
      what: '新列表换上',
    );
    expect(row, findsOneWidget);
    await _teardown(tester);
  });

  testWidgets('来源页：YouTube 占位行的开关就是启用开关（反馈 0tRY-D2JgG）', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1600);
    addTearDown(tester.view.reset);
    final _Env env = await _env(tester);
    final MusicPreferences musicPrefs = MusicPreferences(env.prefs);
    expect(musicPrefs.musicYoutubeEnabled, isFalse, reason: '默认关（显式 opt-in）');
    int changed = 0;
    await tester.pumpWidget(
      _host(env.app, MusicOnlineSourcesView(onChanged: () => changed++)),
    );
    await _settle(tester);

    final Finder toggle = find.descendant(
      of: find.byKey(
        const ValueKey<String>('music-source-toggle-$kYoutubeMusicSourceKey'),
      ),
      matching: find.byType(Switch),
    );
    expect(toggle, findsOneWidget);
    expect(tester.widget<Switch>(toggle).value, isFalse);

    await tester.tap(toggle);
    await _settle(tester);
    expect(musicPrefs.musicYoutubeEnabled, isTrue);
    expect(tester.widget<Switch>(toggle).value, isTrue);
    expect(changed, greaterThan(0), reason: '启用开关一变就告诉曲库页重读推荐 / 搜索来源');
    final List<MusicOrderedSource> loaded = (await tester.runAsync(
      () => loadOrderedMusicOnlineSources(env.app),
    ))!;
    final MusicOrderedSource yt = loaded.singleWhere(
      (MusicOrderedSource o) => o.source.key == kYoutubeMusicSourceKey,
    );
    expect(yt.enabled, isTrue);
    expect(
      (yt.source as MusicServerOnlineSource).browser.kind,
      MusicServerKind.youtube,
    );
    // 只有搜索、没有浏览树：不进「推荐」。
    expect(musicSourceHasRecommend(yt.source), isFalse);
    await _teardown(tester);
  });

  // HBK-AUDIT-218：来源视图嵌在曲库页「在线」组里，切页签就 dispose。启用开关的写入
  // 还没落地时切走，写完宿主仍要收到通知（推荐 / 统一搜索的来源由宿主重读），且不抛。
  testWidgets('来源页：启用开关写入途中切走，写完照样通知宿主', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1600);
    addTearDown(tester.view.reset);
    final _Env env = await _env(tester, gatedPrefs: true);
    int changed = 0;
    void onChanged() => changed++;
    await tester.pumpWidget(
      _host(env.app, MusicOnlineSourcesView(onChanged: onChanged)),
    );
    await _settle(tester);

    final Finder toggle = find.descendant(
      of: find.byKey(
        const ValueKey<String>('music-source-toggle-$kYoutubeMusicSourceKey'),
      ),
      matching: find.byType(Switch),
    );
    await tester.tap(toggle);
    // 写入（真 IO）还没落地就切到别的页签：来源视图 dispose，宿主还在。
    await tester.pumpWidget(_host(env.app, const SizedBox.shrink()));
    expect(find.byType(MusicOnlineSourcesView), findsNothing);
    expect(changed, 0);
    (env.prefs as _GatedPrefs).gate.complete();
    await _settle(tester);

    expect(MusicPreferences(env.prefs).musicYoutubeEnabled, isTrue);
    expect(changed, 1, reason: '写完必须告诉宿主，宿主才会按新来源重读');
    expect(tester.takeException(), isNull);
    await _teardown(tester);
  });

  // 写完之后还要重读来源（插件目录要等配对设备应答），这段时间切走同样不能漏通知。
  testWidgets('来源页：开关写完、重读来源途中切走，照样通知宿主且不抛', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1600);
    addTearDown(tester.view.reset);
    final FakeMusicPluginRelay relay = FakeMusicPluginRelay();
    final _Env env = await _env(tester, relay: relay);
    int changed = 0;
    await tester.pumpWidget(
      _host(env.app, MusicOnlineSourcesView(onChanged: () => changed++)),
    );
    final Finder toggle = find.descendant(
      of: find.byKey(
        const ValueKey<String>('music-source-toggle-$kYoutubeMusicSourceKey'),
      ),
      matching: find.byType(Switch),
    );
    await pumpRealUntil(
      tester,
      () => toggle.evaluate().isNotEmpty,
      what: '来源列表读完',
    );

    final int listsBefore = relay.listCalls;
    relay.gate = Completer<void>();
    await tester.tap(toggle);
    await pumpRealUntil(
      tester,
      () => relay.listCalls > listsBefore,
      what: '开关写完、重读卡在配对设备的插件目录上',
    );
    expect(MusicPreferences(env.prefs).musicYoutubeEnabled, isTrue);
    expect(changed, 0);
    await tester.pumpWidget(_host(env.app, const SizedBox.shrink()));
    expect(find.byType(MusicOnlineSourcesView), findsNothing);

    relay.gate!.complete();
    await pumpRealUntil(tester, () => changed > 0, what: '宿主收到来源变更通知');
    expect(changed, 1);
    expect(tester.takeException(), isNull);
    await _teardown(tester);
  });

  testWidgets('来源页：首次读来源途中切走不抛', (WidgetTester tester) async {
    final FakeMusicPluginRelay relay = FakeMusicPluginRelay()
      ..gate = Completer<void>();
    final _Env env = await _env(tester, relay: relay);
    await tester.pumpWidget(_host(env.app, const MusicOnlineSourcesView()));
    await pumpRealUntil(
      tester,
      () => relay.listCalls > 0,
      what: '首次读来源卡在配对设备的插件目录上',
    );
    await tester.pumpWidget(_host(env.app, const SizedBox.shrink()));

    relay.gate!.complete();
    // 视图已卸载，读完没有可见结果：多转几轮让它的尾活跑完。
    await pumpRealUntil(
      tester,
      () => relay.gate!.isCompleted,
      what: '放行插件目录',
      minRounds: 20,
    );
    expect(tester.takeException(), isNull);
    await _teardown(tester);
  });

  testWidgets('推荐「全部」：换数据源（如 Apple Music 换地区）后服务器那排专辑按新来源重新拉取', (
    WidgetTester tester,
  ) async {
    final _Env env = await _env(tester);
    final _FakeBrowser jp = _FakeBrowser('apple-music:jp');
    await tester.pumpWidget(
      _host(
        env.app,
        MusicSourcesRecommendView(
          sources: <MusicOnlineSource>[MusicServerOnlineSource(jp)],
          onSourcesChanged: () {},
        ),
      ),
    );
    await _settle(tester);
    expect(findCoverBlockTitle('Album apple-music:jp'), findsOneWidget);
    expect(jp.listAlbumsCalls, 1);

    final _FakeBrowser us = _FakeBrowser('apple-music:us');
    await tester.pumpWidget(
      _host(
        env.app,
        MusicSourcesRecommendView(
          sources: <MusicOnlineSource>[MusicServerOnlineSource(us)],
          onSourcesChanged: () {},
        ),
      ),
    );
    await _settle(tester);
    expect(us.listAlbumsCalls, 1);
    expect(findCoverBlockTitle('Album apple-music:us'), findsOneWidget);
    expect(findCoverBlockTitle('Album apple-music:jp'), findsNothing);

    // 同一 serverId、新浏览器实例（连接配置变了）也按新实例重新取。
    final _FakeBrowser us2 = _FakeBrowser('apple-music:us');
    await tester.pumpWidget(
      _host(
        env.app,
        MusicSourcesRecommendView(
          sources: <MusicOnlineSource>[MusicServerOnlineSource(us2)],
          onSourcesChanged: () {},
        ),
      ),
    );
    await _settle(tester);
    expect(us2.listAlbumsCalls, 1);
    await _teardown(tester);
  });

  testWidgets('推荐：选中的来源消失后，chip 与内容一起回到「全部」', (WidgetTester tester) async {
    final _Env env = await _env(tester);
    final _FakeBrowser navi = _FakeBrowser('subsonic-1');
    final String chipKey =
        'music-recommend-source-${musicServerSourceKey(navi)}';
    await tester.pumpWidget(
      _host(
        env.app,
        MusicSourcesRecommendView(
          sources: <MusicOnlineSource>[MusicServerOnlineSource(navi)],
          onSourcesChanged: () {},
        ),
      ),
    );
    await _settle(tester);
    await tester.tap(find.byKey(ValueKey<String>(chipKey)));
    await _settle(tester);
    expect(_chipSelected(tester, chipKey), isTrue);
    expect(_chipSelected(tester, 'music-recommend-source-all'), isFalse);

    await tester.pumpWidget(
      _host(
        env.app,
        MusicSourcesRecommendView(
          sources: const <MusicOnlineSource>[],
          onSourcesChanged: () {},
        ),
      ),
    );
    await _settle(tester);
    expect(_chipSelected(tester, 'music-recommend-source-all'), isTrue);
    await _teardown(tester);
  });

  testWidgets('服务器入口：推荐页选中服务器 chip → 内嵌专辑 → 曲目', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1600);
    addTearDown(tester.view.reset);
    final _Env env = await _env(tester);
    final _FakeBrowser navi = _FakeBrowser('subsonic-1');
    await tester.pumpWidget(
      _host(
        env.app,
        MusicSourcesRecommendView(
          sources: <MusicOnlineSource>[MusicServerOnlineSource(navi)],
          onSourcesChanged: () {},
        ),
      ),
    );
    await _settle(tester);
    // 「全部」里这台服务器一排专辑，「查看全部」切到它。
    expect(findCoverBlockTitle('Album subsonic-1'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('music-recommend-view-all-subsonic-1')),
    );
    await _settle(tester);
    expect(
      _chipSelected(
        tester,
        'music-recommend-source-${musicServerSourceKey(navi)}',
      ),
      isTrue,
    );
    expect(findCoverBlockTitle('Album subsonic-1'), findsOneWidget);
    await tester.tap(
      findCoverBlockTitle('Album subsonic-1'),
      // 装盒大字在 IgnorePointer 里，点到的是它下面的卡片本身。
      warnIfMissed: false,
    );
    await _settle(tester);
    expect(find.text('First'), findsOneWidget);
    expect(find.text('Second'), findsOneWidget);
    expect(find.text('1:01'), findsOneWidget);
    await _teardown(tester);
  });

  testWidgets('横排货架行高随卡片副行走：两行标题 + 副行的专辑卡在放大字号下也不溢出', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1600);
    addTearDown(tester.view.reset);
    final _Env env = await _env(tester);
    final _FakeBrowser navi = _FakeBrowser('subsonic-1');
    await tester.pumpWidget(
      _host(
        env.app,
        Builder(
          builder: (BuildContext context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: MusicShelfRow(
              title: 'Recently added',
              children: <Widget>[
                for (int i = 0; i < 3; i++)
                  MusicServerAlbumCard(
                    browser: navi,
                    album: MusicServerAlbum(
                      id: 'a$i',
                      title: 'A rather long album title that wraps $i',
                      artist: 'Band',
                      year: 2020,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    // 写死 220 的行高在这里会报 RenderFlex overflow。
    expect(tester.takeException(), isNull);
    expect(find.text('Band · 2020'), findsNWidgets(3));
    await _teardown(tester);
  });

  testWidgets(
    '来源页 Cupertino：Apple 分组（组头 / 组脚 / 开关行 / + 添加行），编辑态 ≡ 把手 Alt+↓ 重排写回',
    (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 1600);
      addTearDown(tester.view.reset);
      final _Env env = await _env(tester);
      await tester.runAsync(() async {
        await MusicPreferences(env.prefs).setMusicSubsonicServers(
          <SubsonicServerConfig>[_subsonic('a'), _subsonic('c')],
        );
      });
      await tester.pumpWidget(
        _host(env.app, const MusicOnlineSourcesView(), glass: true),
      );
      await _settle(tester);

      expect(find.byType(AppleMusicSourcesLayout), findsOneWidget);
      expect(find.text(t.music_sources_section_title), findsOneWidget);
      expect(find.text(t.music_sources_online_hint), findsOneWidget);
      // 行尾只有开关：没有 M3E 的 ↑↓ 键与常驻拖把。
      expect(
        find.byKey(
          const ValueKey<String>('music-source-toggle-server:subsonic-a'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const ValueKey<String>('music-source-down-server:subsonic-a'),
        ),
        findsNothing,
      );
      expect(find.byType(FushiReorderableDragHandle), findsNothing);
      // 「添加来源…」是组内强调色动作行（与歌单页「新建歌单…」同款），不是胶囊按钮；
      // 行是歌单同款列表行，不是「设置」式 inset grouped 卡片。
      expect(find.text('${t.music_sources_add}…'), findsOneWidget);
      expect(find.byType(AppleMusicListActionRow), findsWidgets);
      expect(find.byType(FushiOutlinedButton), findsNothing);
      expect(find.byType(FushiFilledButton), findsNothing);
      expect(find.byType(AdaptiveSettingsSection), findsNothing);
      expect(find.byType(AppleMusicListSectionHeader), findsWidgets);
      expect(
        find.byWidgetPredicate(
          (Widget w) =>
              w is AppleMusicListRow &&
              w.key ==
                  const ValueKey<String>(
                    'music-source-toggle-server:subsonic-a',
                  ),
        ),
        findsOneWidget,
      );
      // macOS 档内容限宽。
      expect(
        tester
            .getSize(find.byKey(const ValueKey<String>('music-sources-group')))
            .width,
        lessThanOrEqualTo(kAppleMusicSourcesMaxWidth * 1.15 + 0.5),
      );

      // 编辑：行尾换 ≡ 把手；Alt+↓ 把 a 移到 c 后面并写回偏好。
      await tester.tap(
        find.byKey(const ValueKey<String>('music-sources-edit')),
      );
      await _settle(tester);
      final Finder handle = find.byKey(
        const ValueKey<String>('music-source-handle-server:subsonic-a'),
      );
      expect(handle, findsOneWidget);
      Focus.of(
        tester.element(
          find.descendant(
            of: handle,
            matching: find.byType(FushiReorderableDragHandle),
          ),
        ),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await _settle(tester);
      final List<String> order = _stored(
        env.prefs,
      ).map((LyricsProviderEntry e) => e.id).toList();
      expect(
        order.indexOf('server:subsonic-a'),
        greaterThan(order.indexOf('server:subsonic-c')),
      );
      await _teardown(tester);
    },
  );
}
