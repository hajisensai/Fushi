import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/music_library_data.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/music/music_resume.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart'
    show kMediaPosterDetailChromeRowHeight;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/music/music_album_page.dart';
import 'package:fushi/src/pages/implementations/media_library_shell.dart'
    show LibrarySectionGroup;
import 'package:fushi/src/pages/implementations/music/music_library_page.dart';
import 'package:fushi/src/pages/implementations/music/music_now_playing_bar.dart';
import 'package:fushi/src/pages/implementations/music/music_track_list.dart';
import 'package:fushi/src/pages/implementations/music/music_subtitle_actions.dart';
import 'package:fushi/src/pages/implementations/music/music_unified_search.dart'
    show kMusicSearchDebounce;
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/second_screen/companion/companion_context.dart';
import 'package:fushi/src/second_screen/companion/companion_protocol.dart';
import 'package:fushi/src/second_screen/companion/modules/library_companion_schema.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart'
    show FushiIconButton;
import 'package:fushi/src/utils/components/section_swipe_navigator.dart';
import 'package:fushi/src/utils/components/section_tab_order.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/music_plugin_host.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_search.dart'
    show FushiSearchBar;
import 'package:fushi/src/pages/implementations/music/music_cover.dart'
    show MusicCover;

import '../helpers/cover_block_title_finder.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/shortcut_scope.dart';
import '../helpers/pump_undo_notice.dart';

MusicTracksCompanion _track(
  String uid,
  String album, {
  int? disc,
  int? no,
  int sampleRate = 96000,
  int bitDepth = 24,
}) => MusicTracksCompanion.insert(
  trackUid: uid,
  path: rootRegistry.toStored('/m/$uid.flac'),
  title: 'Song $uid',
  albumUid: Value<String?>(album),
  artistCredit: const Value<String?>('Singer'),
  codec: const Value<String?>('flac'),
  isLossless: const Value<bool>(true),
  sampleRate: Value<int?>(sampleRate),
  bitDepth: Value<int?>(bitDepth),
  discNo: Value<int?>(disc),
  trackNo: Value<int?>(no),
  durationMs: const Value<int?>(185000),
  fileMtimeAt: 1,
  fileSize: 1,
  addedAt: 1,
);

Future<FushiDatabase> _seed() async {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  await db.writeMusicScanBatch(
    MusicScanBatchWrite(
      tracks: <MusicTracksCompanion>[
        _track('t1', 'al', disc: 1, no: 1),
        _track('t2', 'al', disc: 2, no: 1),
      ],
      albums: <MusicAlbumsCompanion>[
        MusicAlbumsCompanion.insert(
          albumUid: 'al',
          title: 'Night Album',
          albumArtistCredit: const Value<String?>('Singer'),
          addedAt: 1,
          updatedAt: 1,
        ),
      ],
      artists: <MusicArtistsCompanion>[
        MusicArtistsCompanion.insert(
          artistUid: 'ar',
          name: 'Singer',
          addedAt: 1,
        ),
      ],
      credits: <MusicTrackCreditsCompanion>[
        MusicTrackCreditsCompanion.insert(
          trackUid: 't1',
          artistUid: 'ar',
          role: 'artist',
          creditName: 'Singer',
        ),
      ],
    ),
  );
  return db;
}

Future<void> _pump(WidgetTester tester, AppModel app, Widget home) async {
  await ensureMemoryPrefs(app, tester: tester);
  LocaleSettings.setLocale(AppLocale.en);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appProvider.overrideWith((Ref ref) => app)],
      child: TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            theme: ThemeData(useMaterial3: true),
            builder: (BuildContext context, Widget? child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: Scaffold(body: home),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// 没装任何插件的插件管理器：根目录不存在，列表恒空，不碰磁盘。
LocalMusicPluginManager _noPlugins() => LocalMusicPluginManager(
  ensureWritable: (String _) {},
  rootDir: Directory(
    '${Directory.systemTemp.path}/fushi-music-library-test-no-plugins',
  ),
  httpClientFactory: HttpClient.new,
  log: (_, _, _) {},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('装了推荐插件也不把默认分区抢成推荐；推荐来源没了才回曲库', () {
    expect(
      musicLibrarySectionAfterSourcesChanged(
        current: MusicLibrarySection.albums,
        lastLibrary: MusicLibrarySection.albums,
        hasRecommend: true,
      ),
      MusicLibrarySection.albums,
    );
    expect(
      musicLibrarySectionAfterSourcesChanged(
        current: MusicLibrarySection.recommend,
        lastLibrary: MusicLibrarySection.songs,
        hasRecommend: true,
      ),
      MusicLibrarySection.recommend,
    );
    expect(
      musicLibrarySectionAfterSourcesChanged(
        current: MusicLibrarySection.recommend,
        lastLibrary: MusicLibrarySection.songs,
        hasRecommend: false,
      ),
      MusicLibrarySection.songs,
    );
  });

  test('「在线」组：推荐按需、来源恒在、插件看本机能否跑插件；三者都归在线组', () {
    expect(
      musicOnlineSections(hasRecommend: false, pluginsAvailable: false),
      <MusicLibrarySection>[MusicLibrarySection.sources],
    );
    expect(
      musicOnlineSections(hasRecommend: true, pluginsAvailable: true),
      <MusicLibrarySection>[
        MusicLibrarySection.recommend,
        MusicLibrarySection.sources,
        MusicLibrarySection.plugins,
      ],
    );
    for (final MusicLibrarySection s in <MusicLibrarySection>[
      MusicLibrarySection.recommend,
      MusicLibrarySection.sources,
      MusicLibrarySection.plugins,
    ]) {
      expect(musicLibrarySectionGroupOf(s), LibrarySectionGroup.online);
    }
    expect(
      musicLibrarySectionGroupOf(MusicLibrarySection.albums),
      LibrarySectionGroup.library,
    );
  });

  testWidgets('曲库改序立即同步横滑，只有新首项向外滑才交给外壳', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(tester.view.reset);
    final FushiDatabase db = await _seed();
    addTearDown(db.close);
    // 「在线 › 来源」读音源顺序与开关的偏好：与真机一样，音乐页出现时偏好已就绪。
    final PreferencesRepository prefs = PreferencesRepository(db);
    await tester.runAsync(prefs.loadFromDb);
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wirePreferencesForTesting(prefs)
      ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
    final PrefsSectionTabOrderStore store = PrefsSectionTabOrderStore(prefs);
    final List<bool> overflow = <bool>[];
    await _pump(
      tester,
      app,
      SectionTabOrderScope(
        store: store,
        child: SectionSwipeOverflowScope(
          onOverflow: ({required bool forward}) => overflow.add(forward),
          child: const MusicLibraryPage(),
        ),
      ),
    );
    final Finder navigator = find.byType(
      SectionSwipeNavigator<MusicLibrarySection>,
    );
    SectionSwipeNavigator<MusicLibrarySection> nav() =>
        tester.widget(navigator);
    final MusicLibrarySection first = nav().selected;
    final MusicLibrarySection second = nav().sections.firstWhere(
      (MusicLibrarySection s) =>
          s != first &&
          musicLibrarySectionGroupOf(s) == LibrarySectionGroup.library,
    );
    await tester.runAsync(
      () => store.write('music-library', <String>['$second', '$first']),
    );
    await tester.pumpAndSettle();
    expect(nav().sections.take(2), <MusicLibrarySection>[second, first]);
    await tester.drag(navigator, const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(nav().selected, second);
    expect(overflow, isEmpty);
    await tester.drag(navigator, const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(overflow, <bool>[false]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('五个分区；专辑网格 → 歌曲 → 作品空态', (WidgetTester tester) async {
    // 顶栏与其它库页同一套浮动 chrome：动作组至少占半行，窄窗时页签在胶囊里
    // 横滑。给一个桌面宽度，五个页签都在可视区内直接点。
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(tester.view.reset);
    final FushiDatabase db = await _seed();
    addTearDown(db.close);
    // 「在线 › 来源」读音源顺序与开关的偏好：与真机一样，音乐页出现时偏好已就绪。
    final PreferencesRepository prefs = PreferencesRepository(db);
    await tester.runAsync(prefs.loadFromDb);
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wirePreferencesForTesting(prefs)
      ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
    await _pump(tester, app, const MusicLibraryPage());

    // 曲库组的五个分区都在二级页签里（在线组的推荐 / 来源 / 插件不在这一行）。
    for (final MusicLibrarySection s in MusicLibrarySection.values.where(
      (MusicLibrarySection s) =>
          musicLibrarySectionGroupOf(s) == LibrarySectionGroup.library,
    )) {
      expect(find.text(musicLibrarySectionLabel(s)), findsWidgets);
    }
    expect(findCoverBlockTitle('Night Album'), findsOneWidget);
    expect(find.textContaining('FLAC 24/96'), findsOneWidget);

    await tester.tap(find.text(t.music_section_home));
    await tester.pumpAndSettle();
    expect(find.text(t.music_server_recently_added), findsOneWidget);
    expect(findCoverBlockTitle('Night Album'), findsOneWidget);
    await tester.tap(find.text(t.music_section_songs));
    await tester.pumpAndSettle();
    expect(find.text('Song t1'), findsOneWidget);
    expect(find.text('Song t2'), findsOneWidget);
    expect(find.text('3:05'), findsNWidgets(2));

    await tester.tap(find.text(t.music_section_works));
    await tester.pumpAndSettle();
    expect(find.text(t.music_works_empty), findsOneWidget);

    await tester.tap(find.text(t.music_section_artists));
    await tester.pumpAndSettle();
    expect(find.text('Singer'), findsOneWidget);

    // 一级恒为「曲库 / 在线」两组（与书 / 漫画 / 视频库壳同一分法）：没有推荐时在线组
    // 仍有「来源」（拍板台 4GBgF6TrNr：来源 / 插件并进在线，不再藏在「⋯」里）。
    expect(find.text(t.music_library_tab), findsWidgets);
    expect(
      find.byKey(const ValueKey<String>('music-library-online-tab')),
      findsOneWidget,
    );
    // 加文件夹 / 管理文件夹 / 加光盘不占顶栏动作位：入库动作都在工具栏右端导入钮
    // 切出的「导入」视图里（IM12，2026-11 导入稿 v2）。
    for (final String key in <String>[
      'music_add_folder',
      'music_manage_sources',
      'music_add_disc',
    ]) {
      expect(find.byKey(ValueKey<String>(key)), findsNothing);
    }
    final Finder importFinder = find.byKey(
      const ValueKey<String>('music-library-view-import'),
    );
    FushiIconButton importButton = tester.widget(importFinder);
    expect(importButton.tooltip, t.library_view_import);
    expect(importButton.selected, isFalse);
    await importButton.onTap!();
    await tester.pumpAndSettle();
    importButton = tester.widget(importFinder);
    expect(importButton.selected, isTrue, reason: '导入钮切视图，选中态跟着视图');
    expect(
      find.byKey(const ValueKey<String>('music-import-view')),
      findsOneWidget,
    );
    // 原菜单里的动作全部成了方式块（音频 CD 只在桌面三端，宿主测试机是桌面），
    // 外加新入口「网络共享」；常驻来源区（互联块 + 添加来源）搬进本页。
    for (final String id in <String>[
      'music-add-folder',
      'music-folder-playlist',
      'music-add-audio-files',
      'music-add-disc',
      'music-read-cd',
      'music-network',
    ]) {
      expect(
        find.byKey(ValueKey<String>('import-method-$id')),
        findsOneWidget,
        reason: id,
      );
    }
    expect(find.text(t.media_source_section_title), findsOneWidget);
    // 再点一次回到曲库分区。
    await importButton.onTap!();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('music-import-view')),
      findsNothing,
    );
    expect(find.text('Singer'), findsOneWidget);

    // 本地曲库维护（重扫 / 已移除的曲目）是页面「⋯」的项：页头统一收纳判据下宽窗
    // 放得下就平铺成独立图标钮（同一个 key、文案进 tooltip），一项都没收时「⋯」
    // 不出现；「来源」不在其中（拍板台 4GBgF6TrNr）。
    expect(find.byKey(const ValueKey<String>('music_sources')), findsNothing);
    final FushiIconButton rescan = tester.widget(
      find.byKey(const ValueKey<String>('music_rescan')),
    );
    expect(rescan.tooltip, t.music_library_rescan);
    final FushiIconButton hidden = tester.widget(
      find.byKey(const ValueKey<String>('music_hidden_tracks')),
    );
    expect(hidden.tooltip, t.music_hidden_tracks_title);
    expect(
      find.byKey(const ValueKey<String>('music-library-more')),
      findsNothing,
    );

    // 点「在线」组：没有推荐时落在「来源」（音源排序与开关 + 歌词来源），就地嵌在
    // 音乐页里，不另推页面。
    await tester.tap(
      find.byKey(const ValueKey<String>('music-library-online-tab')),
    );
    // 来源表读插件目录 / 偏好是真 IO：在真时钟里落地，再把帧推平。
    for (int i = 0; i < 3; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    }
    expect(
      find.byKey(const ValueKey<String>('music-online-sources-view')),
      findsOneWidget,
    );
    expect(find.text(t.music_sources_add), findsOneWidget);
    expect(find.text('Singer'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('「继续收听」只在曲库 / 推荐：切到「在线 › 来源」不在管理页上方钉播放卡', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(tester.view.reset);
    final FushiDatabase db = await _seed();
    addTearDown(db.close);
    await tester.runAsync(
      () => db.startMusicPlayEvent(trackUid: 't1', startedAt: 1),
    );
    final PreferencesRepository prefs = PreferencesRepository(db);
    await tester.runAsync(prefs.loadFromDb);
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wirePreferencesForTesting(prefs)
      ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
    await _pump(tester, app, const MusicLibraryPage());
    expect(
      find.byKey(const ValueKey<String>('music-continue-hero')),
      findsOneWidget,
      reason: '听过的曲目在曲库页上方给「继续收听」',
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('music-library-online-tab')),
    );
    for (int i = 0; i < 3; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    }
    expect(
      find.byKey(const ValueKey<String>('music-online-sources-view')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('music-continue-hero')),
      findsNothing,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('专辑卡右键「从音乐库移除」：整张专辑写墓碑、从专辑墙消失，撤销放回（拍板台 mmXVwo0Ibv）', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(tester.view.reset);
    final FushiDatabase db = await _seed();
    addTearDown(db.close);
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
    await _pump(tester, app, const MusicLibraryPage());
    expect(findCoverBlockTitle('Night Album'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('music-album-meta-al')),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    final Finder remove = find.text(t.music_action_remove_from_library);
    expect(remove, findsOneWidget, reason: '普通专辑也有右键菜单');
    expect(find.text(t.music_play_all), findsOneWidget);
    expect(find.text(t.music_shuffle_play), findsOneWidget);
    expect(find.text(t.music_action_add_to_playlist), findsOneWidget);
    await tester.tap(remove);
    await pumpUndoNotice(tester);
    expect(await db.listMusicTracks(albumUid: 'al'), isEmpty);
    expect((await db.getMusicTrack('t1'))!.hiddenAt, isNotNull);
    expect((await db.getMusicTrack('t2'))!.hiddenAt, isNotNull);
    expect(findCoverBlockTitle('Night Album'), findsNothing);
    expect(
      find.text(t.music_album_removed_from_library(title: 'Night Album')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey<String>('music-undo-action')));
    await tester.pumpAndSettle();
    expect((await db.listMusicTracks(albumUid: 'al')).length, 2);
    expect(findCoverBlockTitle('Night Album'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('二级搜索页：输入筛本地、无匹配给空态、清空回提示', (WidgetTester tester) async {
    final FushiDatabase db = await _seed();
    addTearDown(db.close);
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
    await _pump(tester, app, const MusicLibraryPage());
    await tester.tap(find.byKey(const ValueKey<String>('music_open_search')));
    await tester.pumpAndSettle();
    final Finder field = find.byKey(
      const ValueKey<String>('music-search-page-field'),
    );
    expect(field, findsOneWidget);
    // 查询为空：只给提示，不出结果。
    expect(
      find.byKey(const ValueKey<String>('music-search-page-overview')),
      findsNothing,
    );

    await tester.enterText(field, 'song t1');
    await tester.pumpAndSettle();
    expect(find.text('Song t1'), findsWidgets);
    expect(find.text('Song t2'), findsNothing);

    await tester.enterText(field, 'zzzz');
    // 先 pump 一帧让综合结果拿到新查询（防抖计时从这里起算），再推过防抖窗口：
    // 防抖结束前综合结果只转圈；动画关闭时 pumpAndSettle 不会替我们等计时器。
    await tester.pump();
    await tester.pump(kMusicSearchDebounce);
    await tester.pumpAndSettle();
    expect(find.text(t.music_library_search_empty), findsOneWidget);

    await tester.enterText(field, '');
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('music-search-page-overview')),
      findsNothing,
    );
    expect(find.text(t.music_library_search_empty), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  for (final Size size in const <Size>[Size(400, 860), Size(1424, 951)]) {
    testWidgets('宽窄屏同一套（${size.width.toInt()} 宽）：无常驻搜索框，右上角搜索按钮推入二级搜索页，'
        '返回后首页原样', (WidgetTester tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final FushiDatabase db = await _seed();
      addTearDown(db.close);
      final AppModel app = AppModel(testPlatformServices())
        ..wireDatabaseForTesting(db)
        ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
      await _pump(tester, app, const MusicLibraryPage());

      expect(find.byType(FushiSearchBar), findsNothing);
      final Finder open = find.byKey(
        const ValueKey<String>('music_open_search'),
      );
      final Finder more = find.byKey(
        const ValueKey<String>('music-library-more'),
      );
      // 窄窗有主位（导入钮）时其余动作收进「⋯」（2026-12-15 用户），搜索例外：
      // 曲库各分区没有搜索框，它是唯一入口，恒外露（拍板台 oeYQf0K5EU）。
      final bool narrow = size.width < 600;
      expect(open, findsOneWidget);
      expect(more, narrow ? findsOneWidget : findsNothing);
      await tester.tap(open);
      await tester.pumpAndSettle();
      final Finder field = find.byKey(
        const ValueKey<String>('music-search-page-field'),
      );
      expect(field, findsOneWidget);
      // 自动聚焦：键盘 / 手柄直接能输入。
      final EditableText editable = tester.widget<EditableText>(
        find.descendant(of: field, matching: find.byType(EditableText)),
      );
      expect(editable.focusNode.hasFocus, isTrue);

      await tester.enterText(field, 'song t1');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('music-search-page-overview')),
        findsOneWidget,
      );
      expect(find.text('Song t1'), findsWidgets);
      expect(find.text('Song t2'), findsNothing);

      await tester.tap(find.byTooltip('Back').last);
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(open, findsOneWidget);
      expect(findCoverBlockTitle('Night Album'), findsOneWidget);
      expect(find.byType(FushiSearchBar), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }

  testWidgets('手机窄屏、长标题语言：搜索 / 导入 / ⋯ 三颗都完整露出，不压标题', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    LocaleSettings.setLocale(AppLocale.de);
    addTearDown(() => LocaleSettings.setLocale(AppLocale.en));
    final FushiDatabase db = await _seed();
    addTearDown(db.close);
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
    await _pump(tester, app, const MusicLibraryPage());

    final Rect strip = tester.getRect(
      find.byKey(const ValueKey<String>('floating-chrome-actions')),
    );
    for (final String key in <String>[
      'music_open_search',
      'fushi-masthead-primary',
      'music-library-more',
    ]) {
      final Rect button = tester.getRect(find.byKey(ValueKey<String>(key)));
      expect(button.width, greaterThanOrEqualTo(44), reason: key);
      expect(
        button.left,
        greaterThanOrEqualTo(strip.left - 0.5),
        reason: '$key 被裁在动作槽外：$button $strip',
      );
      expect(
        button.right,
        lessThanOrEqualTo(strip.right + 0.5),
        reason: '$key 被裁在动作槽外：$button $strip',
      );
    }
    expect(strip.right, lessThanOrEqualTo(360));
    expect(
      tester
          .getRect(
            find.byKey(const ValueKey<String>('music-library-online-tab')),
          )
          .overlaps(strip),
      isFalse,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('「在线」区列表顶上有搜索框，点开是同一个二级搜索页', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final FushiDatabase db = await _seed();
    addTearDown(db.close);
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
    await _pump(tester, app, const MusicLibraryPage());
    final Finder entry = find.byKey(
      const ValueKey<String>('music-online-search-entry'),
    );
    expect(entry, findsNothing, reason: '曲库各分区不放常驻搜索框');

    await tester.tap(
      find.byKey(const ValueKey<String>('music-library-online-tab')),
    );
    await tester.pumpAndSettle();
    expect(entry, findsOneWidget);
    expect(tester.getSize(entry).height, greaterThanOrEqualTo(48));
    await tester.tap(entry);
    await tester.pumpAndSettle();
    final Finder field = find.byKey(
      const ValueKey<String>('music-search-page-field'),
    );
    expect(field, findsOneWidget);
    await tester.enterText(field, 'song t1');
    await tester.pumpAndSettle();
    expect(find.text('Song t1'), findsWidgets, reason: '曲库与在线来源一起搜');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('空曲库显示「去导入」入口', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
    await _pump(tester, app, const MusicLibraryPage());
    expect(find.text(t.music_library_empty), findsOneWidget);
    // IM20：空曲库与书 / 视频 / 游戏同一个「去导入」。
    expect(
      find.byKey(const ValueKey<String>('music_empty_go_import')),
      findsOneWidget,
    );
    expect(find.text(t.library_empty_go_import), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('曲目列表：有没听完的断点的长曲目显示剩余时间 + 进度条；歌曲（< 8 分钟）不显示', (
    WidgetTester tester,
  ) async {
    final FushiDatabase db = await _seed();
    addTearDown(db.close);
    await db.writeMusicScanBatch(
      MusicScanBatchWrite(
        tracks: <MusicTracksCompanion>[
          MusicTracksCompanion.insert(
            trackUid: 'drama',
            path: rootRegistry.toStored('/m/drama.flac'),
            title: 'Drama 1',
            durationMs: const Value<int?>(40 * 60000),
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
    await db.upsertMusicResumePoint('drama', positionMs: 600000, updatedAt: 1);
    await db.upsertMusicResumePoint('t1', positionMs: 60000, updatedAt: 1);
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wirePreferencesForTesting(prefs)
      ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
    final MusicLibrarySnapshot snap = await MusicLibrarySnapshot.load(db);
    await _pump(
      tester,
      app,
      MusicTrackListPage(
        title: 'Songs',
        tracks: snap.tracks,
        albums: <String, MusicAlbumRow>{
          for (final MusicAlbumRow a in snap.albums) a.albumUid: a,
        },
      ),
    );
    expect(find.text(t.music_track_remaining(time: '30:00')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('music-track-resume-drama')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('music-track-resume-t1')),
      findsNothing,
      reason: '默认只给长曲目续播：3 分钟的歌不显示断点',
    );
    expect(find.text('3:05'), findsNWidgets(2));

    // 设置里切到「全部曲目」：已挂着的列表跟着切档，3 分钟的歌也显示断点。
    unawaited(app.musicHost.setMusicResumeMode(MusicResumeMode.all));
    await tester.pumpAndSettle();
    expect(find.text(t.music_track_remaining(time: '2:05')), findsOneWidget);
    // 切到「关」：点开会从头放，列表不再显示剩余时间。
    unawaited(app.musicHost.setMusicResumeMode(MusicResumeMode.off));
    await tester.pumpAndSettle();
    expect(find.text(t.music_track_remaining(time: '30:00')), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('music-track-resume-drama')),
      findsNothing,
    );
    unawaited(app.musicHost.setMusicResumeMode(MusicResumeMode.longTracks));
    await tester.pumpAndSettle();
    expect(find.text(t.music_track_remaining(time: '30:00')), findsOneWidget);

    // 清掉断点：列表跟着断点表的改动重读。
    unawaited(app.musicHost.musicSession.clearResumePoint('drama'));
    await tester.pumpAndSettle();
    expect(find.text(t.music_track_remaining(time: '30:00')), findsNothing);
    expect(find.text('40:00'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('专辑页：碟片分组 + 格式徽章 + Hi-Res', (WidgetTester tester) async {
    // 逐碟曲目是色块（W 原型双格比例），默认 800×600 视口里第二碟标题在懒加载
    // 列表视口外、不会被建出来；给一个能放下两碟的桌面视口。
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 1600);
    addTearDown(tester.view.reset);
    final FushiDatabase db = await _seed();
    addTearDown(db.close);
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
    final MusicLibrarySnapshot snap = await MusicLibrarySnapshot.load(db);
    final MusicAlbumRow album = snap.albums.single;
    await _pump(
      tester,
      app,
      MusicAlbumPage(album: album, tracks: snap.tracksOfAlbum(album.albumUid)),
    );
    expect(find.text(t.music_disc_label(n: 1)), findsOneWidget);
    expect(find.text(t.music_disc_label(n: 2)), findsOneWidget);
    expect(find.text('FLAC 24/96'), findsOneWidget);
    expect(find.text(t.music_hi_res_badge), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('专辑页逐碟曲目：有会被续播的断点的轨显示剩余时间 + 进度条，跟着断点改动与设置切档', (
    WidgetTester tester,
  ) async {
    // 专辑页 hero（海报块）比旧头部高：800×600 下第二碟落在首屏以下（懒构建）。
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1600);
    addTearDown(tester.view.reset);
    final FushiDatabase db = await _seed();
    addTearDown(db.close);
    await db.upsertMusicResumePoint('t2', positionMs: 60000, updatedAt: 1);
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    await MusicPreferences(prefs).setMusicResumeMode(MusicResumeMode.all);
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wirePreferencesForTesting(prefs)
      ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
    final MusicLibrarySnapshot snap = await MusicLibrarySnapshot.load(db);
    final MusicAlbumRow album = snap.albums.single;
    await _pump(
      tester,
      app,
      MusicAlbumPage(album: album, tracks: snap.tracksOfAlbum(album.albumUid)),
    );
    expect(find.text(t.music_track_remaining(time: '2:05')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('music-track-resume-t2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('music-track-resume-t1')),
      findsNothing,
    );

    unawaited(app.musicHost.setMusicResumeMode(MusicResumeMode.off));
    await tester.pumpAndSettle();
    expect(find.text(t.music_track_remaining(time: '2:05')), findsNothing);
    unawaited(app.musicHost.setMusicResumeMode(MusicResumeMode.all));
    await tester.pumpAndSettle();
    expect(find.text(t.music_track_remaining(time: '2:05')), findsOneWidget);

    unawaited(app.musicHost.musicSession.clearResumePoint('t2'));
    await tester.pumpAndSettle();
    expect(find.text(t.music_track_remaining(time: '2:05')), findsNothing);
    expect(find.text('3:05'), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  // Feedback QAondMh4M5：专辑整张批量生成日语字幕；入口按本机转录能力 + 有本机文件门控。
  // 每个用例只挂一次页面（ProviderScope 卸载会 dispose AppModel）。
  for (final (String name, bool supported, bool localFiles, bool shown)
      in <(String, bool, bool, bool)>[
        ('本机能转录 + 本机文件：出', true, true, true),
        ('本机不能转录：不出', false, true, false),
        ('全是远端 / 插件曲目：不出', true, false, false),
      ]) {
    testWidgets('专辑页「为整张专辑生成字幕」：$name', (WidgetTester tester) async {
      final bool Function() gate = musicSubtitleAsrSupported;
      addTearDown(() => musicSubtitleAsrSupported = gate);
      musicSubtitleAsrSupported = () => supported;
      final FushiDatabase db = await _seed();
      addTearDown(db.close);
      final AppModel app = AppModel(testPlatformServices())
        ..wireDatabaseForTesting(db)
        ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
      final MusicLibrarySnapshot snap = await MusicLibrarySnapshot.load(db);
      final MusicAlbumRow album = snap.albums.single;
      final List<MusicTrackRow> tracks = <MusicTrackRow>[
        for (final MusicTrackRow r in snap.tracksOfAlbum(album.albumUid))
          r.copyWith(
            path: rootRegistry.toStored(
              localFiles
                  ? '${Directory.systemTemp.path}${Platform.pathSeparator}'
                        '${r.trackUid}.flac'
                  : 'https://example.invalid/${r.trackUid}.flac',
            ),
          ),
      ];
      await _pump(tester, app, MusicAlbumPage(album: album, tracks: tracks));
      expect(
        find.byKey(const ValueKey<String>('music_album_generate_subtitles')),
        shown ? findsOneWidget : findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }

  testWidgets('专辑页 MD3：封面不被悬浮顶栏盖住（反馈 yglXWr9DTq）', (WidgetTester tester) async {
    final FushiDatabase db = await _seed();
    addTearDown(db.close);
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
    final MusicLibrarySnapshot snap = await MusicLibrarySnapshot.load(db);
    final MusicAlbumRow album = snap.albums.single;
    await _pump(
      tester,
      app,
      MusicAlbumPage(album: album, tracks: snap.tracksOfAlbum(album.albumUid)),
    );
    // 页头只剩返回键那一行（版式 2026-12-30）：封面必须排在它之下，不被盖住。
    final Rect cover = tester.getRect(find.byType(MusicCover).first);
    expect(
      cover.top,
      greaterThanOrEqualTo(kMediaPosterDetailChromeRowHeight),
      reason: '首项封面必须排在页头底边之下',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('专辑页：收听记录跟着播放流出现，同艺人的其他专辑可点开', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1600, 1400);
    addTearDown(tester.view.reset);
    final FushiDatabase db = await _seed();
    addTearDown(db.close);
    await db.writeMusicScanBatch(
      MusicScanBatchWrite(
        tracks: <MusicTracksCompanion>[_track('o1', 'other', disc: 1, no: 1)],
        albums: <MusicAlbumsCompanion>[
          MusicAlbumsCompanion.insert(
            albumUid: 'other',
            title: 'Day Album',
            albumArtistCredit: const Value<String?>('Singer'),
            releaseDate: const Value<String?>('2024-05-01'),
            addedAt: 1,
            updatedAt: 1,
          ),
          MusicAlbumsCompanion.insert(
            albumUid: 'stranger',
            title: 'Someone Else',
            albumArtistCredit: const Value<String?>('Band'),
            addedAt: 1,
            updatedAt: 1,
          ),
        ],
        artists: const <MusicArtistsCompanion>[],
        credits: const <MusicTrackCreditsCompanion>[],
      ),
    );
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
    final MusicLibrarySnapshot snap = await MusicLibrarySnapshot.load(db);
    await _pump(
      tester,
      app,
      MusicAlbumPage(
        album: snap.albums.firstWhere((MusicAlbumRow a) => a.albumUid == 'al'),
        tracks: snap.tracksOfAlbum('al'),
      ),
    );
    expect(
      find.text(t.music_detail_listening_heading),
      findsNothing,
      reason: '一次都没放过就没有这张卡',
    );
    expect(find.text(t.music_detail_more_albums(artist: 'Singer')), findsOne);
    expect(find.text('Someone Else'), findsNothing);

    await db
        .into(db.musicPlayEvents)
        .insert(
          MusicPlayEventsCompanion.insert(
            trackUid: 't1',
            startedAt: DateTime.now().millisecondsSinceEpoch,
            listenedMs: const Value<int>(90000),
            completed: const Value<bool>(true),
          ),
        );
    await tester.pumpAndSettle();
    expect(find.text(t.music_detail_listening_heading), findsOneWidget);
    expect(find.text(t.music_detail_stat_last_played), findsOneWidget);

    await tester.tap(find.text('Day Album').first);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('music-album-track-o1')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  test('迷你条互斥判据', () {
    expect(
      musicBarVisible(
        musicActive: true,
        audiobookActive: true,
        owner: MediaSessionOwner.audiobook,
      ),
      isFalse,
    );
    expect(
      musicBarVisible(
        musicActive: true,
        audiobookActive: true,
        owner: MediaSessionOwner.music,
      ),
      isTrue,
    );
    expect(
      musicBarVisible(
        musicActive: true,
        audiobookActive: false,
        owner: MediaSessionOwner.none,
      ),
      isTrue,
    );
    expect(
      musicBarVisible(
        musicActive: false,
        audiobookActive: false,
        owner: MediaSessionOwner.music,
      ),
      isFalse,
    );
  });

  testWidgets('companion Main mode: claims the music library and publishes '
      'the focused album', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(tester.view.reset);
    final FushiDatabase db = await _seed();
    addTearDown(db.close);
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..musicHost.wireMusicPluginManagerForTesting(_noPlugins());
    await _pump(tester, app, const MusicLibraryPage());
    expect(companionContexts.current.library, CompanionLibraryKind.music);
    expect(companionContexts.currentOwner, isNotNull);

    companionContexts.setActive(true);
    addTearDown(() => companionContexts.setActive(false));
    await tester.pump();
    CompanionLibraryMainSnapshot snap = CompanionLibraryMainSnapshot.fromJson(
      companionContexts.currentSnapshot!,
    );
    expect(snap.highlighted, isNull);
    expect(snap.searchable, isFalse);
    expect(snap.sorts, isEmpty);

    Focus.of(tester.element(findCoverBlockTitle('Night Album'))).requestFocus();
    await tester.pump();
    snap = CompanionLibraryMainSnapshot.fromJson(
      companionContexts.currentSnapshot!,
    );
    expect(snap.highlighted?.ref, CompanionLibraryRef.musicAlbum('al'));
    expect(snap.highlighted?.title, 'Night Album');
    expect(snap.highlighted?.subtitle, 'Singer');
    expect(snap.highlighted?.count, 2);

    companionContexts.setActive(false);
    await tester.pumpWidget(const SizedBox());
    expect(companionContexts.currentOwner, isNull);
  });
}
