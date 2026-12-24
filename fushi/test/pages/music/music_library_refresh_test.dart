import 'dart:io';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/music_library_data.dart';
import 'package:fushi/src/media/music/server/interconnect_music_catalog.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/music/music_album_page.dart';
import 'package:fushi/src/pages/implementations/music/music_library_page.dart';
import 'package:fushi/src/pages/implementations/music/music_local_playlist_page.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/music_plugin_host.dart'
    show LocalMusicPluginManager;
import 'package:material_ui/material_ui.dart';

import '../../helpers/cover_block_title_finder.dart';
import '../../helpers/memory_prefs.dart';
import '../../helpers/shortcut_scope.dart';
import '../../helpers/test_platform_services.dart';

MusicScanBatchWrite _scan(
  String album,
  String title, {
  List<String> tracks = const <String>['1', '2'],
}) => MusicScanBatchWrite(
  tracks: <MusicTracksCompanion>[
    for (final (int i, String n) in tracks.indexed)
      MusicTracksCompanion.insert(
        trackUid: '$album-$n',
        path: rootRegistry.toStored('/m/$album/$n.flac'),
        title: 'Song $album $n',
        albumUid: Value<String?>(album),
        trackNo: Value<int?>(i + 1),
        fileMtimeAt: 1,
        fileSize: 1,
        addedAt: 1,
      ),
  ],
  albums: <MusicAlbumsCompanion>[
    MusicAlbumsCompanion.insert(
      albumUid: album,
      title: title,
      addedAt: 1,
      updatedAt: 1,
    ),
  ],
  artists: const <MusicArtistsCompanion>[],
  credits: const <MusicTrackCreditsCompanion>[],
);

/// 音乐页跟着共用的曲库读缓存走：任何来路的写入落库后都要刷新；画面用不到的写入（测响度、
/// 播放时长）不重建；看不见时不干活，露出时补齐。
void main() {
  late FushiDatabase db;
  late AppModel app;
  late ValueNotifier<bool> shown;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.writeMusicScanBatch(_scan('al', 'Night Album'));
    app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..musicHost.wireMusicPluginManagerForTesting(
        LocalMusicPluginManager(
          ensureWritable: (String _) {},
          rootDir: Directory(
            '${Directory.systemTemp.path}/fushi-music-refresh-no-plugins',
          ),
          httpClientFactory: HttpClient.new,
          log: (_, _, _) {},
        ),
      );
    shown = ValueNotifier<bool>(true);
    MediaLockSession.instance.resetForTest();
  });

  tearDown(() async {
    shown.dispose();
    // 进程级单例由头一个 AppModel 装上、绑着它的库：不撤下，下一条用例会去读已关的库。
    InterconnectMusicCatalog.instance = null;
    await db.close();
  });

  Future<void> pump(WidgetTester tester, Widget home) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(tester.view.reset);
    await ensureMemoryPrefs(app, tester: tester);
    LocaleSettings.setLocale(AppLocale.en);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
        child: TranslationProvider(
          child: withShortcutScope(
            MaterialApp(
              builder: (BuildContext context, Widget? child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              // 首页保活 tab 的藏法：Offstage + TickerMode。
              home: ValueListenableBuilder<bool>(
                valueListenable: shown,
                builder: (_, bool visible, Widget? child) => Offstage(
                  offstage: !visible,
                  child: TickerMode(enabled: visible, child: child!),
                ),
                child: Scaffold(body: home),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// [body] 期间某类页面重建了几次。
  Future<int> buildsOf<T extends Widget>(
    WidgetTester tester,
    Future<void> Function() body,
  ) async {
    int builds = 0;
    debugOnRebuildDirtyWidget = (Element e, bool _) {
      if (e.widget is T) builds++;
    };
    try {
      await body();
      await tester.pumpAndSettle();
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    return builds;
  }

  testWidgets('曲库页：扫描 / 刮削 / 改标签 / 移除 / 裸 SQL 写入后都自动刷新', (
    WidgetTester tester,
  ) async {
    await pump(tester, const MusicLibraryPage());
    expect(findCoverBlockTitle('Night Album'), findsOneWidget);

    await db.writeMusicScanBatch(_scan('b', 'Scanned Album'));
    await tester.pumpAndSettle();
    expect(findCoverBlockTitle('Scanned Album'), findsOneWidget);

    // 刮削回来的专辑名。
    await (db.update(db.musicAlbums)..where((t) => t.albumUid.equals('b')))
        .write(const MusicAlbumsCompanion(title: Value<String>('Scraped')));
    await tester.pumpAndSettle();
    expect(findCoverBlockTitle('Scraped'), findsOneWidget);

    // 同步 / 备份合并这类绕过 DAO 的写入。
    await db.customUpdate(
      'UPDATE music_albums SET title = ? WHERE album_uid = ?',
      variables: <Variable<Object>>[
        const Variable<String>('Synced'),
        const Variable<String>('b'),
      ],
      updates: {db.musicAlbums},
    );
    await tester.pumpAndSettle();
    expect(findCoverBlockTitle('Synced'), findsOneWidget);

    await tester.tap(find.text(t.music_section_songs));
    await tester.pumpAndSettle();
    await (db.update(db.musicTracks)..where((t) => t.trackUid.equals('b-1')))
        .write(const MusicTracksCompanion(title: Value<String>('Retagged')));
    await tester.pumpAndSettle();
    expect(find.text('Retagged'), findsOneWidget);

    await db.hideMusicTracks(<String>['b-1', 'b-2'], at: 9);
    await tester.pumpAndSettle();
    expect(find.text('Retagged'), findsNothing);
    await tester.tap(find.text(t.music_section_albums));
    await tester.pumpAndSettle();
    expect(findCoverBlockTitle('Synced'), findsNothing);
    expect(findCoverBlockTitle('Night Album'), findsOneWidget);
  });

  testWidgets('曲库页：测响度不重建；放一首只换「继续收听」，听了多久不重建', (WidgetTester tester) async {
    await pump(tester, const MusicLibraryPage());
    expect(
      await buildsOf<MusicLibraryPage>(tester, () async {
        for (final String n in <String>['1', '2']) {
          await db.writeMusicTrackLoudness(
            'al-$n',
            gain: -7,
            peak: 0.9,
            scannedAt: 1,
          );
          await tester.pump();
        }
      }),
      0,
    );
    final Finder hero = find.byKey(
      const ValueKey<String>('music-continue-hero'),
    );
    expect(hero, findsNothing);
    late final int event;
    expect(
      await buildsOf<MusicLibraryPage>(tester, () async {
        event = await db.startMusicPlayEvent(trackUid: 'al-1', startedAt: 100);
      }),
      1,
    );
    expect(hero, findsOneWidget);
    expect(
      await buildsOf<MusicLibraryPage>(
        tester,
        () => db.finishMusicPlayEvent(event, listenedMs: 60, completed: true),
      ),
      0,
    );
  });

  testWidgets('曲库页藏着时不重建，露出来补齐', (WidgetTester tester) async {
    await pump(tester, const MusicLibraryPage());
    shown.value = false;
    await tester.pumpAndSettle();
    expect(
      await buildsOf<MusicLibraryPage>(tester, () async {
        await db.writeMusicScanBatch(_scan('b', 'Hidden Album'));
        await tester.pump();
        await db.hideMusicTracks(<String>['al-1', 'al-2'], at: 9);
      }),
      0,
    );
    shown.value = true;
    await tester.pumpAndSettle();
    expect(findCoverBlockTitle('Hidden Album'), findsOneWidget);
    expect(findCoverBlockTitle('Night Album'), findsNothing);
  });

  testWidgets('二级搜索页盖着曲库页时，结果照样跟着库走', (WidgetTester tester) async {
    await pump(tester, const MusicLibraryPage());
    await tester.tap(find.byIcon(FushiIcons.search).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).last, 'Album');
    await tester.pumpAndSettle();
    expect(findCoverBlockTitle('Night Album'), findsWidgets);

    await db.writeMusicScanBatch(_scan('b', 'Scanned Album'));
    await db.hideMusicTracks(<String>['al-1', 'al-2'], at: 9);
    await tester.pumpAndSettle();
    expect(findCoverBlockTitle('Scanned Album'), findsWidgets);
    expect(findCoverBlockTitle('Night Album'), findsNothing);
  });

  testWidgets('藏着时专辑被上锁：露出来的第一帧就没有它', (WidgetTester tester) async {
    await pump(tester, const MusicLibraryPage());
    shown.value = false;
    await tester.pumpAndSettle();
    await db.setMediaLocked(TagHostKind.musicAlbum, 'al', true);
    await tester.pumpAndSettle();
    shown.value = true;
    await tester.pump();
    expect(findCoverBlockTitle('Night Album'), findsNothing);
    // 解锁会话放出来、重新上锁立刻清掉。
    MediaLockSession.instance.unlock();
    await tester.pumpAndSettle();
    expect(findCoverBlockTitle('Night Album'), findsOneWidget);
    MediaLockSession.instance.relock();
    await tester.pump();
    expect(findCoverBlockTitle('Night Album'), findsNothing);
  });

  testWidgets('专辑页：自己变了才重建；曲目全移除就退回', (WidgetTester tester) async {
    await db.writeMusicScanBatch(_scan('b', 'Other'));
    final MusicLibrarySnapshot snap = await MusicLibrarySnapshot.load(db);
    await pump(
      tester,
      Builder(
        builder: (BuildContext context) => TextButton(
          onPressed: () => Navigator.of(context).push<void>(
            MaterialPageRoute<void>(
              builder: (_) => MusicAlbumPage(
                album: snap.albumByUid['al']!,
                tracks: snap.tracksOfAlbum('al'),
              ),
            ),
          ),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Song al 1'), findsOneWidget);
    expect(
      await buildsOf<MusicAlbumPage>(tester, () async {
        await (db.update(db.musicTracks)
              ..where((t) => t.trackUid.equals('b-1')))
            .write(const MusicTracksCompanion(title: Value<String>('x')));
        await db.startMusicPlayEvent(trackUid: 'al-1', startedAt: 1);
        await db.writeMusicTrackLoudness(
          'al-1',
          gain: -7,
          peak: 0.9,
          scannedAt: 1,
        );
      }),
      0,
    );
    await (db.update(db.musicTracks)..where((t) => t.trackUid.equals('al-1')))
        .write(const MusicTracksCompanion(title: Value<String>('Retagged')));
    await tester.pumpAndSettle();
    expect(find.text('Retagged'), findsOneWidget);
    await db.hideMusicTracks(<String>['al-1', 'al-2'], at: 9);
    await tester.pumpAndSettle();
    expect(find.byType(MusicAlbumPage), findsNothing);
  });

  testWidgets('歌单页：条目 / 曲目 / 歌单名变了都刷新，藏着时补在露出之后', (WidgetTester tester) async {
    final MusicPlaylistRow list = await db.createMusicPlaylist('Mix', at: 1);
    await db.addMusicPlaylistEntries(list.playlistUid, <String>['al-1'], at: 1);
    await pump(tester, MusicLocalPlaylistPage(playlist: list));
    expect(find.text('Song al 1'), findsWidgets);

    await db.addMusicPlaylistEntries(list.playlistUid, <String>['al-2'], at: 2);
    await tester.pumpAndSettle();
    expect(find.text('Song al 2'), findsWidgets);
    expect(
      await buildsOf<MusicLocalPlaylistPage>(tester, () async {
        await db.startMusicPlayEvent(trackUid: 'al-1', startedAt: 1);
        await db.writeMusicTrackLoudness(
          'al-1',
          gain: -7,
          peak: 0.9,
          scannedAt: 1,
        );
      }),
      0,
    );

    shown.value = false;
    await tester.pumpAndSettle();
    await db.renameMusicPlaylist(list.playlistUid, 'Renamed', at: 3);
    await (db.update(db.musicTracks)..where((t) => t.trackUid.equals('al-2')))
        .write(const MusicTracksCompanion(title: Value<String>('Retagged')));
    await tester.pumpAndSettle();
    shown.value = true;
    await tester.pumpAndSettle();
    expect(find.text('Retagged'), findsWidgets);
    expect(find.text('Renamed'), findsWidgets);
  });
}
