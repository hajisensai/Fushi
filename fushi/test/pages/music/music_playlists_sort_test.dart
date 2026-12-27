// 曲库「歌单」分区的排序（反馈 E6JyQQf6Qy）：顶栏排序键选名称 / 创建 / 最近修改 / 手动；
// 手动时每行有拖拽把手，拖完落库；Fushi 与 Apple 两种外观都要有。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/pages/implementations/music/music_library_page.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart'
    show ShortcutBindingScope;
import 'package:fushi/src/shortcuts/shortcut_registry.dart'
    show FushiShortcutRegistry;
import 'package:fushi/src/pages/implementations/music/music_track_list.dart'
    show MusicPlaylistDragHandle;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_playlist_sort.dart';
import 'package:fushi_music/music_plugin_host.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_platform_services.dart';

LocalMusicPluginManager _noPlugins() => LocalMusicPluginManager(
  ensureWritable: (String _) {},
  rootDir: Directory(
    '${Directory.systemTemp.path}/fushi-music-playlists-apple-no-plugins',
  ),
  httpClientFactory: HttpClient.new,
  log: (_, _, _) {},
);

ThemeData _theme({required bool glass, required TargetPlatform platform}) =>
    buildFushiThemeData(
      scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
      textTheme: Typography.material2021().black,
      glassDesign: glass,
    ).copyWith(platform: platform);

/// 一份有一首歌（曲库非空）+ [playlists] 个本地歌单的库，打开音乐页切到「歌单」。
Future<FushiDatabase> _pumpLibrary(
  WidgetTester tester, {
  required bool glass,
  required List<String> playlists,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(420, 900);
  addTearDown(tester.view.reset);
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  await tester.runAsync(() async {
    await db.writeMusicScanBatch(
      MusicScanBatchWrite(
        tracks: <MusicTracksCompanion>[
          MusicTracksCompanion.insert(
            trackUid: 't1',
            path: rootRegistry.toStored('/m/t1.flac'),
            title: 'Song t1',
            fileMtimeAt: 1,
            fileSize: 1,
            addedAt: 1,
          ),
        ],
        albums: const <MusicAlbumsCompanion>[],
        artists: const <MusicArtistsCompanion>[],
        credits: const <MusicTrackCreditsCompanion>[],
      ),
    );
    for (int i = 0; i < playlists.length; i++) {
      await db.createMusicPlaylist(playlists[i], at: i + 1);
    }
  });
  final PreferencesRepository prefs = PreferencesRepository(db);
  await tester.runAsync(prefs.loadFromDb);
  final AppModel app = AppModel(testPlatformServices())
    ..wireDatabaseForTesting(db)
    ..wirePreferencesForTesting(prefs)
    ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
  LocaleSettings.setLocale(AppLocale.en);
  // 宽窗：排序键平铺在页头，不收进「⋮」。
  tester.view.physicalSize = const Size(1424, 951);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final FushiShortcutRegistry shortcuts = FushiShortcutRegistry()
    ..loadDefaults(TargetPlatform.windows);
  addTearDown(shortcuts.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
      child: TranslationProvider(
        child: MaterialApp(
          theme: _theme(glass: glass, platform: TargetPlatform.iOS),
          builder: (BuildContext context, Widget? child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: ShortcutBindingScope(
            registry: shortcuts,
            child: FushiGlassScope(
              child: const Scaffold(body: MusicLibraryPage()),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  // 窄窗下页签行横滑：先滚到可见再点。
  final Finder tab = find.text(t.music_section_playlists).first;
  await tester.ensureVisible(tab);
  await tester.pumpAndSettle();
  await tester.tap(tab);
  await tester.pumpAndSettle();
  return db;
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

/// 页面上歌单从上到下的名字。
List<String> _shown(WidgetTester tester, List<String> names) =>
    names.toList()..sort(
      (String a, String b) => tester
          .getTopLeft(find.text(a))
          .dy
          .compareTo(tester.getTopLeft(find.text(b)).dy),
    );

Future<void> _pick(WidgetTester tester, MusicPlaylistSort sort) async {
  await tester.tap(find.byKey(const ValueKey<String>('music-playlist-sort')));
  await tester.pumpAndSettle();
  await tester.tap(
    find.byKey(ValueKey<String>('music-playlist-sort-${sort.wire}')),
  );
  await tester.pumpAndSettle();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final bool glass in <bool>[false, true]) {
    testWidgets('换排序立即重排；手动可拖动并落库（glass=$glass）', (WidgetTester tester) async {
      const List<String> names = <String>['Beta', 'Gamma', 'Alpha'];
      final FushiDatabase db = await _pumpLibrary(
        tester,
        glass: glass,
        playlists: names,
      );
      expect(_shown(tester, names), <String>['Alpha', 'Beta', 'Gamma']);
      expect(find.byType(MusicPlaylistDragHandle), findsNothing);

      await _pick(tester, MusicPlaylistSort.created);
      expect(_shown(tester, names), <String>['Alpha', 'Gamma', 'Beta']);

      // 切到手动：先保持刚才看到的次序，行尾多出把手。
      await _pick(tester, MusicPlaylistSort.manual);
      expect(_shown(tester, names), <String>['Alpha', 'Gamma', 'Beta']);
      final Finder handles = find.byType(MusicPlaylistDragHandle);
      expect(handles, findsNWidgets(3));

      final Offset start = tester.getCenter(handles.at(0));
      final Offset end = tester.getCenter(handles.at(2));
      final TestGesture gesture = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gesture.moveTo(Offset.lerp(start, end, 0.6)!);
      await tester.pump();
      await gesture.moveTo(end + const Offset(0, 8));
      await tester.pump();
      await gesture.up();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(_shown(tester, names), <String>['Gamma', 'Beta', 'Alpha']);
      expect(
        <String>[
          for (final MusicPlaylistRow p in (await tester.runAsync(
            () => listMusicPlaylistsSorted(db),
          ))!)
            p.name,
        ],
        <String>['Gamma', 'Beta', 'Alpha'],
      );
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });
  }
}
