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
import 'package:fushi/src/pages/implementations/music/music_collection_view.dart';
import 'package:fushi/src/pages/implementations/music/music_plugin_pages.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:fushi_music/music_plugin_host.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_music_host.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/shortcut_scope.dart';

/// 决定台 2Z0ogo7v-Q（asmr.one 插件作者的反馈）：插件原生浏览——可点标签、带条件且按
/// hasMore 续载的列表（下一批失败保留已有结果、可重试）、条件栏增删条件 / 开关、推荐段
/// 「查看全部」带条件、专辑详情的结构化信息 / 曲目分组 / 关联作品。
///
/// 真页面（[MusicPluginBrowseListPage] / [MusicPluginCollectionPage] /
/// [MusicPluginRecommendView]），插件源换成固定数据并记下收到的条件。
const String _pluginId = 'asmr';

const MusicPluginTag _whisper = MusicPluginTag(
  facet: 'tag',
  id: '12',
  name: 'Whisper',
);

MusicPluginManifest _manifest() =>
    MusicPluginManifest.fromJson(<String, Object?>{
      'id': _pluginId,
      'name': 'ASMR',
      'version': '1.0.0',
      'api': 1,
      'capabilities': <String>['search', 'home', 'album', 'browse'],
    });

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

/// 插件源的固定数据与调用记录（每个 [MusicPluginSource] 实例共用一份）。
class _Log {
  final List<(MusicPluginBrowseQuery, int)> lists =
      <(MusicPluginBrowseQuery, int)>[];

  /// 第 1 页（0 起）先失败这么多次再成功。
  int failPage1 = 1;

  /// 这些页回空页（插件过滤 / 宿主丢掉坏条目后的合法结果），hasMore 照常。
  Set<int> emptyPages = <int>{};

  /// 最后一页的页号（之前的页 hasMore = true）。
  int lastPage = 1;
}

class _Source extends MusicPluginSource {
  _Source(super.manager, super.pluginId, this.log);

  final _Log log;

  @override
  Future<List<MusicPluginHomeSection>> home({bool refresh = false}) async =>
      <MusicPluginHomeSection>[
        MusicPluginHomeSection(
          id: 'sub',
          title: 'Chinese with subtitles',
          kind: MusicPluginHomeKind.albums,
          items: const <Object>[MusicPluginAlbum(id: 'h1', title: 'H1')],
          more: const MusicPluginBrowseQuery(
            toggles: <String>{'subtitle'},
            choices: <String, String>{'lang': 'zh'},
          ),
        ),
      ];

  @override
  Future<MusicPluginBrowseSchema> browseSchema() async =>
      const MusicPluginBrowseSchema(
        facets: <MusicPluginBrowseOption>[
          MusicPluginBrowseOption(id: 'tag', label: 'Tags'),
        ],
        sorts: <MusicPluginBrowseOption>[
          MusicPluginBrowseOption(id: 'sales', label: 'Sales'),
        ],
        toggles: <MusicPluginBrowseOption>[
          MusicPluginBrowseOption(id: 'subtitle', label: 'Subtitled'),
        ],
      );

  @override
  Future<MusicPluginBrowseResult> browseList(
    MusicPluginBrowseQuery query, {
    int page = 0,
    int pageSize = 30,
  }) async {
    log.lists.add((query, page));
    if (page == 1 && log.failPage1 > 0) {
      log.failPage1--;
      throw MusicPluginException('boom', pluginId: pluginId);
    }
    return MusicPluginBrowseResult(
      kind: MusicPluginHomeKind.albums,
      items: <Object>[
        if (!log.emptyPages.contains(page))
          for (int i = 0; i < 3; i++)
            MusicPluginAlbum(
              id: 'p$page-$i',
              title: 'Work $page-$i',
              tags: const <MusicPluginTag>[_whisper],
              // 第 0 个作品带字幕与时长（宽卡片封面右下角的标记）。
              hasSubtitles: i == 0 ? true : null,
              durationMs: i == 0 ? 4504000 : null,
            ),
      ],
      hasMore: page < log.lastPage,
    );
  }

  @override
  Future<({MusicPluginAlbum album, List<MusicPluginTrack> tracks})> album(
    String id,
  ) async => (
    album: MusicPluginAlbum(
      id: id,
      title: 'Album $id',
      code: 'RJ01000001',
      language: 'Chinese',
      durationMs: 3600000 + 25 * 60000,
      hasSubtitles: true,
      sourceUrl: 'https://asmr.example.com/work/$id',
      tags: <MusicPluginTag>[
        _whisper,
        for (int i = 0; i < 14; i++)
          MusicPluginTag(facet: 'tag', id: 'x$i', name: 'Tag $i'),
      ],
      related: const <MusicPluginRelatedAlbum>[
        MusicPluginRelatedAlbum(
          label: 'Original',
          album: MusicPluginAlbum(id: 'orig', title: 'Original work'),
        ),
      ],
    ),
    tracks: const <MusicPluginTrack>[
      MusicPluginTrack(id: 't1', title: 'Main 1', group: 'Main'),
      MusicPluginTrack(id: 't2', title: 'Ambient 1', group: 'Ambient'),
      MusicPluginTrack(id: 't3', title: 'Main 2', group: 'Main'),
    ],
  );
}

class _Manager extends LocalMusicPluginManager {
  _Manager(Directory root)
    : super(
        ensureWritable: (String _) {},
        rootDir: root,
        httpClientFactory: HttpClient.new,
        log: (String _, String __, String ___) {},
      );

  final _Log log = _Log();

  @override
  MusicPluginSource source(String id) => _Source(this, id, log);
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
  late _AppModel app;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    dir = Directory.systemTemp.createTempSync('fushi_plugin_browse_');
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
    MusicViewStyleStore.instance.resetForTesting();
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<void> pump(WidgetTester tester, Widget home) async {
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
              home: Scaffold(body: home),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder work(String id) =>
      find.byKey(ValueKey<String>('music-plugin-album-$id'));

  testWidgets('锁定的浏览页不发请求；重新上锁后移除结果，解锁后重新加载', (WidgetTester tester) async {
    final MusicPluginManifest manifest = _manifest();
    final MediaLockSession session = MediaLockSession.instance;
    addTearDown(session.resetForTest);
    await app.manager.setLocked(manifest.id, true);
    await pump(tester, MusicPluginBrowseListPage(manifest: manifest));
    expect(app.manager.log.lists, isEmpty);
    session.unlock();
    await tester.pumpAndSettle();
    expect(work('p0-0'), findsOneWidget);
    final int count = app.manager.log.lists.length;
    session.relock();
    await tester.pumpAndSettle();
    expect(work('p0-0'), findsNothing);
    expect(app.manager.log.lists, hasLength(count));
    session.unlock();
    await tester.pumpAndSettle();
    expect(work('p0-0'), findsOneWidget);
    expect(app.manager.log.lists.length, greaterThan(count));
  });

  testWidgets('列表按 hasMore 续载；下一批失败保留已有结果，点重试接着加载', (
    WidgetTester tester,
  ) async {
    await pump(
      tester,
      MusicPluginBrowseListPage(
        manifest: _manifest(),
        initialQuery: const MusicPluginBrowseQuery(
          filters: <MusicPluginTag>[_whisper],
        ),
      ),
    );
    // 首屏不满一屏：首批到了就自动取下一批，第 1 页第一次失败。
    expect(work('p0-0'), findsOneWidget);
    expect(work('p0-2'), findsOneWidget);
    final Finder retry = find.byKey(
      const ValueKey<String>('music-plugin-browse-retry'),
    );
    expect(retry, findsOneWidget);
    expect(
      app.manager.log.lists.map(((MusicPluginBrowseQuery, int) e) => e.$2),
      <int>[0, 1],
    );
    expect(app.manager.log.lists.first.$1.filters, <MusicPluginTag>[_whisper]);

    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(work('p0-0'), findsOneWidget, reason: '已有结果保留');
    expect(work('p1-0'), findsOneWidget);
    // 第 1 页 hasMore = false：不再请求。
    expect(
      app.manager.log.lists.map(((MusicPluginBrowseQuery, int) e) => e.$2),
      <int>[0, 1, 1],
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  List<int> pagesAsked() => app.manager.log.lists
      .map(((MusicPluginBrowseQuery, int) e) => e.$2)
      .toList();

  final Finder loadMore = find.byKey(
    const ValueKey<String>('music-plugin-browse-load-more'),
  );

  testWidgets('HBK-AUDIT-026：首页是空页但插件说还有下一页，给「加载更多」并取得到后续结果', (
    WidgetTester tester,
  ) async {
    app.manager.log
      ..failPage1 = 0
      ..emptyPages = <int>{0};
    await pump(
      tester,
      MusicPluginBrowseListPage(
        manifest: _manifest(),
        initialQuery: const MusicPluginBrowseQuery(
          filters: <MusicPluginTag>[_whisper],
        ),
      ),
    );
    expect(pagesAsked(), <int>[0], reason: '空页后不自动续（无进展保护）');
    expect(loadMore, findsOneWidget, reason: '空页不等于到头');
    await tester.tap(loadMore);
    await tester.pumpAndSettle();
    expect(work('p1-0'), findsOneWidget);
    expect(loadMore, findsNothing);
    expect(pagesAsked(), <int>[0, 1]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('HBK-AUDIT-026：中间夹一页空页，列表底部给「加载更多」，接着取下一页', (
    WidgetTester tester,
  ) async {
    app.manager.log
      ..failPage1 = 0
      ..emptyPages = <int>{1}
      ..lastPage = 2;
    await pump(
      tester,
      MusicPluginBrowseListPage(
        manifest: _manifest(),
        initialQuery: const MusicPluginBrowseQuery(
          filters: <MusicPluginTag>[_whisper],
        ),
      ),
    );
    expect(work('p0-0'), findsOneWidget);
    expect(pagesAsked(), <int>[0, 1]);
    expect(loadMore, findsOneWidget);
    await tester.tap(loadMore);
    await tester.pumpAndSettle();
    expect(work('p2-0'), findsOneWidget);
    expect(work('p0-0'), findsOneWidget, reason: '已有结果保留');
    expect(pagesAsked(), <int>[0, 1, 2]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('条件栏：移除条件、打开开关都按新条件从第 0 页重取', (WidgetTester tester) async {
    app.manager.log.failPage1 = 0;
    await pump(
      tester,
      MusicPluginBrowseListPage(
        manifest: _manifest(),
        initialQuery: const MusicPluginBrowseQuery(
          filters: <MusicPluginTag>[_whisper],
        ),
      ),
    );
    // 条件 chip 带分类名（「分类: 值」走 i18n，英文界面用半角冒号）。
    expect(find.text('Tags: Whisper'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('music-plugin-browse-toggle-subtitle')),
    );
    await tester.pumpAndSettle();
    final (MusicPluginBrowseQuery, int) toggled = app.manager.log.lists
        .firstWhere(
          ((MusicPluginBrowseQuery, int) e) =>
              e.$1.toggles.contains('subtitle'),
        );
    expect(toggled.$2, 0);
    expect(toggled.$1.filters, <MusicPluginTag>[_whisper]);

    await tester.tap(
      find.byTooltip(t.music_plugin_browse_remove_filter(name: 'Whisper')),
    );
    await tester.pumpAndSettle();
    final (MusicPluginBrowseQuery, int) last = app.manager.log.lists.lastWhere(
      ((MusicPluginBrowseQuery, int) e) => e.$2 == 0,
    );
    expect(last.$1.filters, isEmpty);
    expect(last.$1.toggles, <String>{'subtitle'}, reason: '其余条件保留');
    expect(find.text('Tags: Whisper'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('作品行的可点标签进只带该条件的列表；返回后原列表还在', (WidgetTester tester) async {
    app.manager.log.failPage1 = 0;
    await pump(
      tester,
      MusicPluginBrowseListPage(
        manifest: _manifest(),
        initialQuery: const MusicPluginBrowseQuery(sort: 'sales'),
      ),
    );
    final Finder tag = find
        .descendant(
          of: work('p0-0'),
          matching: find.byKey(
            const ValueKey<String>('music-plugin-tag-tag-12'),
          ),
        )
        .first;
    await tester.tap(tag);
    await tester.pumpAndSettle();
    // 原列表页留在路由栈里（被新页盖住、在 offstage）。
    expect(
      find.byType(MusicPluginBrowseListPage, skipOffstage: false),
      findsNWidgets(2),
    );
    final (MusicPluginBrowseQuery, int) opened = app.manager.log.lists.last;
    expect(opened.$1.filters, <MusicPluginTag>[_whisper]);
    expect(opened.$1.sort, isNull);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(MusicPluginBrowseListPage), findsOneWidget);
    expect(work('p1-0'), findsOneWidget, reason: '返回后已加载的结果原样都在');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('专辑详情：结构化信息、可展开的全部标签、曲目分组、关联作品、原站链接', (
    WidgetTester tester,
  ) async {
    await pump(
      tester,
      MusicPluginCollectionPage.album(
        manifest: _manifest(),
        album: const MusicPluginAlbum(id: 'RJ1', title: 'Album RJ1'),
      ),
    );
    expect(find.textContaining('RJ01000001'), findsWidgets);
    expect(find.textContaining('Chinese'), findsWidgets);
    expect(
      find.textContaining(t.music_plugin_album_subtitles_yes),
      findsWidgets,
    );
    expect(
      find.byKey(const ValueKey<String>('music_plugin_album_open_source')),
      findsOneWidget,
    );

    // 15 个标签先露 12 个，展开后全部可见。
    expect(
      find.byKey(const ValueKey<String>('music-plugin-tag-tag-x13')),
      findsNothing,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('music-plugin-tags-toggle')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('music-plugin-tag-tag-x13')),
      findsOneWidget,
    );

    final Finder scrollable = find.byType(Scrollable).first;
    Future<void> reveal(Finder f) async {
      await tester.scrollUntilVisible(f, 200, scrollable: scrollable);
      await tester.pumpAndSettle();
    }

    await reveal(
      find.byKey(const ValueKey<String>('music-plugin-track-group-Main')),
    );
    expect(
      find.byKey(const ValueKey<String>('music-plugin-track-group-Ambient')),
      findsOneWidget,
    );
    await reveal(
      find.byKey(const ValueKey<String>('music-plugin-related-orig')),
    );
    expect(find.textContaining('Original'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('推荐页：浏览入口在；段带条件时「查看全部」进保留条件的列表', (WidgetTester tester) async {
    app.manager.log.failPage1 = 0;
    await pump(
      tester,
      MusicPluginRecommendView(
        sources: <MusicPluginManifest>[_manifest()],
        showPersonal: false,
      ),
    );
    expect(
      find.byKey(const ValueKey<String>('music-plugin-browse-all-$_pluginId')),
      findsOneWidget,
    );
    expect(
      find.byKey(
        const ValueKey<String>('music-plugin-browse-facet-$_pluginId-tag'),
      ),
      findsOneWidget,
    );
    final Finder viewAll = find.byKey(
      const ValueKey<String>('music-plugin-home-view-all-$_pluginId-sub'),
    );
    await tester.scrollUntilVisible(
      viewAll,
      200,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey<String>('music-plugin-recommend')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(viewAll);
    await tester.pumpAndSettle();
    await tester.tap(viewAll);
    await tester.pumpAndSettle();
    expect(find.byType(MusicPluginBrowseListPage), findsOneWidget);
    final MusicPluginBrowseQuery q = app.manager.log.lists.first.$1;
    expect(q.toggles, <String>{'subtitle'});
    expect(q.choices, <String, String>{'lang': 'zh'});
    expect(find.text('Chinese with subtitles'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('宽卡片标记：字幕与时长各自缺省就省略，都没有不画；时长按时钟写法', () {
    expect(musicPluginWideClock(4504000), '1:15:04');
    expect(musicPluginWideClock(904000), '15:04');
    const MusicPluginAlbum both = MusicPluginAlbum(
      id: 'a',
      title: 'A',
      hasSubtitles: true,
      durationMs: 4504000,
    );
    expect(
      musicPluginWideBadge(both),
      '${t.music_plugin_wide_card_subtitles} · 1:15:04',
    );
    expect(
      musicPluginWideBadge(
        const MusicPluginAlbum(id: 'a', title: 'A', durationMs: 904000),
      ),
      '15:04',
    );
    expect(
      musicPluginWideBadge(
        const MusicPluginAlbum(id: 'a', title: 'A', hasSubtitles: true),
      ),
      t.music_plugin_wide_card_subtitles,
    );
    expect(
      musicPluginWideBadge(const MusicPluginAlbum(id: 'a', title: 'A')),
      isNull,
    );
  });

  testWidgets('宽卡片：选了宽卡片视图后作品排成 4:3 卡，带标记与前三个可点标签，点标签进筛选列表', (
    WidgetTester tester,
  ) async {
    app.manager.log.failPage1 = 0;
    await MusicViewStyleStore.instance.set(
      MusicViewKind.pluginWorks,
      MusicViewStyle.wide,
    );
    await pump(
      tester,
      MusicPluginBrowseListPage(
        manifest: _manifest(),
        initialQuery: const MusicPluginBrowseQuery(sort: 'sales'),
      ),
    );
    final Finder card = find.byKey(
      const ValueKey<String>('music-plugin-wide-card-p0-0'),
    );
    expect(card, findsOneWidget);
    expect(work('p0-0'), findsNothing, reason: '宽卡片视图下不再排单列行');
    expect(
      find.descendant(
        of: card,
        matching: find.byKey(
          const ValueKey<String>('music-plugin-wide-badge-p0-0'),
        ),
      ),
      findsOneWidget,
    );
    // 没有字幕 / 时长的作品不画标记。
    expect(
      find.byKey(const ValueKey<String>('music-plugin-wide-badge-p0-1')),
      findsNothing,
    );
    await tester.tap(
      find
          .descendant(
            of: card,
            matching: find.byKey(
              const ValueKey<String>('music-plugin-tag-tag-12'),
            ),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(app.manager.log.lists.last.$1.filters, <MusicPluginTag>[_whisper]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('宽卡片开关与色块/行正交：切色块/行写共用的 albums 键，宽卡片开→关清键、这页继续跟专辑样式走', (
    WidgetTester tester,
  ) async {
    app.manager.log.failPage1 = 0;
    final MusicViewStyleStore store = MusicViewStyleStore.instance;
    await pump(
      tester,
      MusicPluginBrowseListPage(
        manifest: _manifest(),
        initialQuery: const MusicPluginBrowseQuery(sort: 'sales'),
      ),
    );
    final Finder styleToggle = find.byKey(
      musicViewStyleToggleKey(MusicViewKind.albums),
    );
    final Finder wideToggle = find.byKey(
      const ValueKey<String>('music-plugin-wide-cards-toggle'),
    );
    final Finder wideCard = find.byKey(
      const ValueKey<String>('music-plugin-wide-card-p0-0'),
    );
    expect(wideCard, findsNothing);
    // 缺省单列行；切换键写 albums 键，不碰 plugin_works。
    await tester.tap(styleToggle);
    await tester.pumpAndSettle();
    expect(store.stored(MusicViewKind.albums), MusicViewStyle.blocks);
    expect(store.stored(MusicViewKind.pluginWorks), isNull);
    // 开宽卡片：plugin_works = wide，出宽卡，色块/行切换键隐藏。
    await tester.tap(wideToggle);
    await tester.pumpAndSettle();
    expect(store.stored(MusicViewKind.pluginWorks), MusicViewStyle.wide);
    expect(wideCard, findsOneWidget);
    expect(styleToggle, findsNothing);
    // 关：清键，不留脱钩的存值；回到专辑样式（blocks）。
    await tester.tap(wideToggle);
    await tester.pumpAndSettle();
    expect(store.stored(MusicViewKind.pluginWorks), isNull);
    expect(wideCard, findsNothing);
    expect(styleToggle, findsOneWidget);
    // 之后改专辑样式，这页仍跟着变（图标 / 文案对应「点了换成」的那一种）。
    await store.set(MusicViewKind.albums, MusicViewStyle.list);
    await tester.pumpAndSettle();
    expect(store.stored(MusicViewKind.pluginWorks), isNull);
    expect(
      store.effective(MusicViewKind.albums, MusicViewStyle.blocks),
      MusicViewStyle.list,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('宽卡片网格几何：窄窗口减列，行高随字号放大', (WidgetTester tester) async {
    Future<SliverGridDelegateWithFixedCrossAxisCount> build(
      double width,
      double scale,
    ) async {
      late SliverGridDelegateWithFixedCrossAxisCount d;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Builder(
              builder: (BuildContext context) {
                d =
                    musicPluginWideGridDelegate(context, width)
                        as SliverGridDelegateWithFixedCrossAxisCount;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      return d;
    }

    final int c360 = (await build(360, 1)).crossAxisCount;
    final int c800 = (await build(800, 1)).crossAxisCount;
    final int c1600 = (await build(1600, 1)).crossAxisCount;
    expect(c360, 1);
    expect(c800, greaterThanOrEqualTo(c360));
    expect(c1600, greaterThan(c800));
    final double h1 = (await build(800, 1)).mainAxisExtent!;
    final double h2 = (await build(800, 2)).mainAxisExtent!;
    expect(h2, greaterThan(h1));
  });
}
