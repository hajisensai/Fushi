import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/media_server/media_server_browser.dart';
import 'package:fushi/src/media/video/media_server/media_server_user_data_changes.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_detail_view.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_grid_view.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_home_view.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_session.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_widgets.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/cover_badge.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';

import 'fake_media_server_browser.dart';
import '../../helpers/shell_layout.dart';
import '../../helpers/shortcut_scope.dart';

/// 服务器首页：库行渲染 + 每库一行「该库最新」（海报，不是库内物理文件夹）；
/// 装饰行（继续观看 / 最新）失败不影响页面；`listLibraries` 失败显示错误与重试。
void main() {
  late FakeMediaServerBrowser browser;

  const MediaServerLibrary movies = MediaServerLibrary(
    id: 'lib-movies',
    name: '动画电影',
    kind: MediaServerLibraryKind.movies,
  );
  const MediaServerLibrary shows = MediaServerLibrary(
    id: 'lib-shows',
    name: '动漫剧集',
    kind: MediaServerLibraryKind.tvShows,
  );

  setUp(() {
    LocaleSettings.setLocale(AppLocale.zhCn);
    browser = FakeMediaServerBrowser();
  });

  Widget harness({bool apple = false}) {
    return TranslationProvider(
      child: withShortcutScope(
        MaterialApp(
          theme: gridShellTheme(
            base: ThemeData(
              extensions: <ThemeExtension<dynamic>>[
                FushiGlassTheme(FushiGlassMaterial.off, glassDesign: apple),
              ],
            ),
          ),
          home: Scaffold(
            body: MediaServerHomeView(
              session: MediaServerSession(
                browser: browser,
                play: (BuildContext _, MediaServerPlayRequest __) {},
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('库行 + 继续观看 + 每库一行最新（前 20 条）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    browser.libraries.addAll(<MediaServerLibrary>[movies, shows]);
    browser.latestByLibrary['lib-movies'] = fakeMovies(30);
    browser.latestByLibrary['lib-shows'] = const <MediaServerItem>[
      MediaServerItem(
        id: 's1',
        name: 'Series s1',
        type: MediaServerItemType.series,
        unplayedChildCount: 3,
      ),
    ];
    browser.resume.addAll(
      fakeEpisodes(seriesId: 's1', seasonId: 'sea1', seasonNumber: 1, count: 2),
    );
    // NextUp 与 Resume 重复的一条要去重。
    browser.nextUp.addAll(
      fakeEpisodes(seriesId: 's1', seasonId: 'sea1', seasonNumber: 1, count: 3),
    );

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    // 左栏按类型分组列库，没有单独的「媒体库」大图网格。
    expect(find.text(t.video_discovery_category_movie), findsOneWidget);
    expect(find.text(t.video_discovery_category_tv), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey<String>('media-server-rail-library-lib-movies'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('media-server-home-continue')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('media-server-home-row-lib-movies')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('media-server-home-row-lib-shows')),
      findsOneWidget,
    );
    // 每库一行按库问最新，不再列库的直接子级；只要前 20 条。
    expect(
      browser.latestRequests,
      unorderedEquals(<String?>['lib-movies', 'lib-shows']),
    );
    expect(
      browser.requests.where((FakePageRequest r) => r.kind == 'children'),
      isEmpty,
    );
    expect(
      tester
          .widget<MediaServerRow>(
            find.byKey(
              const ValueKey<String>('media-server-home-row-lib-movies'),
            ),
          )
          .itemCount,
      kMediaServerRowLimit,
    );
    // 继续观看 = Resume ∪ NextUp 去重：2 + 3 - 2 = 3 张卡。
    expect(
      find.byWidgetPredicate(
        (Widget w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith(
              'fake:server-home-continue-card-',
            ),
        skipOffstage: false,
      ),
      findsNWidgets(3),
    );
    // 剧卡未看集数在封面下副行（不再是封面角标）。
    expect(
      find.text(
        '${t.video_filter_watch_status_unwatched} '
        '${t.video_playlist_episodes(count: 3)}',
      ),
      findsOneWidget,
    );
    expect(find.byType(CoverBadge), findsNothing);
  });

  testWidgets('库是按物理文件夹组织的：首页行显示最新作品海报，不显示文件夹卡', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // 用户截图里的「动漫」库：直接子级是「完结动漫 / 新番完结」两个文件夹，
    // 最新是折成系列的剧（带未看数）。
    browser.libraries.add(shows);
    browser.children['lib-shows'] = const <MediaServerItem>[
      MediaServerItem(
        id: 'folder-done',
        name: '完结动漫',
        type: MediaServerItemType.folder,
        childCount: 58,
      ),
      MediaServerItem(
        id: 'folder-new',
        name: '新番完结',
        type: MediaServerItemType.folder,
        childCount: 6,
      ),
    ];
    browser.latestByLibrary['lib-shows'] = const <MediaServerItem>[
      MediaServerItem(
        id: 'series-reife',
        name: '重生计划',
        type: MediaServerItemType.series,
        productionYear: 2016,
        unplayedChildCount: 17,
      ),
      MediaServerItem(
        id: 'series-onepiece',
        name: '航海王',
        type: MediaServerItemType.series,
        productionYear: 1999,
      ),
    ];

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    final Finder row = find.byKey(
      const ValueKey<String>('media-server-home-row-lib-shows'),
    );
    expect(row, findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.text('重生计划')),
      findsOneWidget,
    );
    // 未看集数不再是封面角标，进封面下的副行（2026-10-25 材质定版）。
    expect(
      find.descendant(
        of: row,
        matching: find.text(t.media_server_item_unplayed_episodes(n: 17)),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.byType(CoverBadge)),
      findsNothing,
    );
    expect(find.text('完结动漫'), findsNothing, reason: '不再列库内物理文件夹');
    expect(find.text('新番完结'), findsNothing);
  });

  testWidgets('Latest 拿不到（兼容层）：该库行退回直接子级', (WidgetTester tester) async {
    browser.libraries.add(movies);
    browser.children['lib-movies'] = fakeMovies(2);

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    expect(browser.latestRequests, <String?>['lib-movies']);
    final Iterable<FakePageRequest> rows = browser.requests.where(
      (FakePageRequest r) => r.kind == 'children' && r.parentId == 'lib-movies',
    );
    expect(rows.single.limit, kMediaServerRowLimit);
    expect(
      find.byKey(const ValueKey<String>('media-server-home-row-lib-movies')),
      findsOneWidget,
    );
  });

  testWidgets('装饰行全部失败：页面照常，只是没有那几行', (WidgetTester tester) async {
    browser.libraries.add(movies);
    browser.children['lib-movies'] = fakeMovies(2);
    browser.failResume = true;
    browser.failNextUp = true;
    browser.failLatest = true;

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    expect(
      find.byKey(
        const ValueKey<String>('media-server-rail-library-lib-movies'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('media-server-home-row-lib-movies')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('media-server-home-continue')),
      findsNothing,
    );
    expect(
      find.byType(FushiPlaceholderMessage),
      findsNothing,
      reason: '装饰行失败不是整页错误',
    );
  });

  testWidgets('listLibraries 失败：错误 + 重试；重试后渲染', (WidgetTester tester) async {
    browser.libraries.add(movies);
    browser.children['lib-movies'] = fakeMovies(1);
    browser.failLibraries = true;

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    expect(find.text(t.jellyfin_libraries_load_failed), findsOneWidget);
    expect(browser.listLibrariesCalls, 1);

    browser.failLibraries = false;
    await tester.tap(
      find.byKey(const ValueKey<String>('media-server-home-retry')),
    );
    await tester.pumpAndSettle();

    expect(browser.listLibrariesCalls, 2);
    expect(
      find.byKey(
        const ValueKey<String>('media-server-rail-library-lib-movies'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('点左栏的库：右侧就地换成片单，不跳页；点「首页」换回来', (WidgetTester tester) async {
    browser.libraries.add(movies);
    browser.children['lib-movies'] = fakeMovies(1);

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(
        const ValueKey<String>('media-server-rail-library-lib-movies'),
      ),
    );
    await tester.pumpAndSettle();

    final MediaServerGridView grid = tester.widget<MediaServerGridView>(
      find.byType(MediaServerGridView),
    );
    expect(grid.parentId, 'lib-movies');
    expect(grid.title, '动画电影');
    expect(grid.embedded, isTrue);
    expect(
      Navigator.of(tester.element(find.byType(MediaServerHomeView))).canPop(),
      isFalse,
      reason: '没有压新路由',
    );
    expect(
      find.byKey(const ValueKey<String>('media-server-grid-card-movie-0')),
      findsOneWidget,
    );

    // 刷新只重拉眼前的片单，不把用户踢回首页、不重取媒体库。
    final int before = browser.requests.length;
    await tester.tap(
      find.byKey(const ValueKey<String>('media-server-home-refresh')),
    );
    await tester.pumpAndSettle();
    expect(browser.requests.length, greaterThan(before));
    expect(browser.listLibrariesCalls, 1);
    expect(find.byType(MediaServerGridView), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('media-server-rail-home')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MediaServerGridView), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('media-server-home-row-lib-movies')),
      findsOneWidget,
    );
  });

  testWidgets('宽屏页头常驻搜索框：输入就地出结果，换词重搜，清空回到原来那一项', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    browser.libraries.add(movies);
    browser.children['lib-movies'] = fakeMovies(1);
    browser.searchResults.addAll(fakeMovies(2, prefix: 'hit'));
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(
        const ValueKey<String>('media-server-rail-library-lib-movies'),
      ),
    );
    await tester.pumpAndSettle();

    final Finder field = find.byKey(
      const ValueKey<String>('media-server-home-search-field'),
    );
    await tester.enterText(field, '猫');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await tester.enterText(field, '猫猫');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(
      <String?>[
        for (final FakePageRequest r in browser.requests)
          if (r.kind == 'search') r.query,
      ],
      <String>['猫', '猫猫'],
    );
    expect(
      find.byKey(const ValueKey<String>('media-server-grid-card-hit-0')),
      findsOneWidget,
    );

    await tester.enterText(field, '');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MediaServerGridView>(find.byType(MediaServerGridView))
          .parentId,
      'lib-movies',
    );
  });

  testWidgets('矮窗里搜索首页 0 条但还有更多：自动续扫到命中，不停在骨架', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 420);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    browser.libraries.add(movies);
    final List<MediaServerItem> hits = fakeMovies(1, prefix: 'hit');
    browser.searchPager = (int start, int limit) => MediaServerPage(
      items: start == 0 ? const <MediaServerItem>[] : hits,
      totalCount: 61,
      startIndex: start,
      nextStartIndex: start == 0 ? 60 : 61,
    );
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('media-server-home-search-field')),
      '猫',
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('media-server-grid-card-hit-0')),
      findsOneWidget,
    );
  });

  testWidgets('库内换排序重置分页，排序控件不重挂', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    browser.libraries.add(movies);
    browser.children['lib-movies'] = fakeMovies(3);
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(
        const ValueKey<String>('media-server-rail-library-lib-movies'),
      ),
    );
    await tester.pumpAndSettle();
    final Finder sort = find.byKey(
      const ValueKey<String>('media-server-grid-sort'),
    );
    final Element before = tester.element(sort);
    await tester.tap(
      find.descendant(
        of: sort,
        matching: find.text(t.media_server_sort_date_added),
      ),
    );
    await tester.pumpAndSettle();
    expect(browser.requests.last.sort, MediaServerSort.dateAdded);
    expect(browser.requests.last.startIndex, 0);
    expect(tester.element(sort), same(before));
  });

  testWidgets('点服务器名出菜单：切服务器 / 切线路 / 管理服务器', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final FakeMediaServerBrowser other = FakeMediaServerBrowser(
      serverId: 'fake:other',
      displayName: 'Other Server',
      serverUrl: 'http://other:8096',
    );
    final List<String> log = <String>[];
    await tester.pumpWidget(
      TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            theme: gridShellTheme(),
            home: MediaServerHomeView(
              session: MediaServerSession(
                browser: browser,
                play: (BuildContext _, MediaServerPlayRequest __) {},
              ),
              servers: <MediaServerBrowser>[browser, other],
              onSwitchServer: (MediaServerBrowser b) => log.add(b.serverId),
              routeUrls: const <String>[
                'http://fake:8096',
                'https://wan.example.com',
              ],
              onSwitchRoute: (BuildContext _, String url) => log.add(url),
              onManageServers: () => log.add('manage'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> pick(Finder item) async {
      await tester.tap(find.text('Fake Server').first);
      await tester.pumpAndSettle();
      await tester.tap(item);
      await tester.pumpAndSettle();
    }

    await pick(find.text('Other Server'));
    await pick(find.text('https://wan.example.com'));
    await pick(find.text(t.media_server_manage));
    expect(log, <String>['fake:other', 'https://wan.example.com', 'manage']);
  });

  testWidgets('BUG-3329：最新行的电影短按进详情；继续观看里的电影短按直接续播', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final List<MediaServerPlayRequest> played = <MediaServerPlayRequest>[];
    browser.libraries.add(movies);
    browser.latestByLibrary['lib-movies'] = fakeMovies(2);
    browser.resume.add(
      const MediaServerItem(
        id: 'resume-movie',
        name: 'Resume Movie',
        type: MediaServerItemType.movie,
        positionMs: 60000,
        durationMs: 600000,
      ),
    );
    await tester.pumpWidget(
      TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            theme: gridShellTheme(),
            home: Scaffold(
              body: MediaServerHomeView(
                session: MediaServerSession(
                  browser: browser,
                  play: (BuildContext _, MediaServerPlayRequest request) =>
                      played.add(request),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(
        ValueKey<String>('${browser.serverId}-home-continue-card-resume-movie'),
      ),
    );
    await tester.pumpAndSettle();
    expect(played, hasLength(1), reason: '继续观看这一行就是为了接着看');
    expect(played.single.info.id, 'resume-movie');
    expect(find.byType(MediaServerDetailView), findsNothing);

    await tester.tap(
      find.byKey(
        ValueKey<String>(
          '${browser.serverId}-home-row-lib-movies-card-movie-0',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(played, hasLength(1), reason: '海报墙里的电影先进详情，不直接播');
    expect(find.byType(MediaServerDetailView), findsOneWidget);
  });

  testWidgets('a-XEzglLaq：继续观看卡点按续播，长按 / 右键出菜单「继续播放 / 打开详情」', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final List<MediaServerPlayRequest> played = <MediaServerPlayRequest>[];
    browser.libraries.add(shows);
    browser.resume.addAll(
      fakeEpisodes(seriesId: 's1', seasonId: 'sea1', seasonNumber: 1, count: 2),
    );
    await tester.pumpWidget(
      TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            theme: gridShellTheme(),
            home: Scaffold(
              body: MediaServerHomeView(
                session: MediaServerSession(
                  browser: browser,
                  play: (BuildContext _, MediaServerPlayRequest request) =>
                      played.add(request),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final Finder card = find.byKey(
      ValueKey<String>('${browser.serverId}-home-continue-card-sea1-ep2'),
    );
    final Finder resumeItem = find.byKey(
      const ValueKey<String>('media-server-continue-menu-resume'),
    );
    final Finder detailsItem = find.byKey(
      const ValueKey<String>('media-server-continue-menu-details'),
    );

    // 长按：只出菜单，不播、不跳。
    await tester.longPress(card);
    await tester.pumpAndSettle();
    expect(played, isEmpty);
    expect(find.byType(MediaServerDetailView), findsNothing);
    expect(find.text(t.media_server_continue_menu_resume), findsOneWidget);
    expect(find.text(t.media_server_continue_menu_details), findsOneWidget);

    // 「继续播放」= 点按同义：从这一集续播，同伴是这一行。
    await tester.tap(resumeItem);
    await tester.pumpAndSettle();
    expect(played, hasLength(1));
    expect(played.single.info.id, 'sea1-ep2');
    expect(resumeItem, findsNothing, reason: '选完菜单收起');

    // 右键同一菜单；「打开详情」进所属剧的详情（选中这一集的季），不播。
    await tester.tap(card, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(detailsItem);
    await tester.pumpAndSettle();
    expect(played, hasLength(1), reason: '打开详情不播');
    final MediaServerDetailView detail = tester.widget<MediaServerDetailView>(
      find.byType(MediaServerDetailView),
    );
    expect(detail.item.id, 's1');
    expect(detail.item.type, MediaServerItemType.series);
    expect(detail.initialSeasonId, 'sea1');
  });

  for (final bool apple in <bool>[false, true]) {
    final String design = apple ? 'Apple' : 'MD3';
    testWidgets('BUG-3993（$design）：独立路由（不在库页外壳里）时页头让开状态栏，正文在页头下方', (
      WidgetTester tester,
    ) async {
      const double statusBar = 47;
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(top: statusBar);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);
      browser.libraries.add(movies);

      await tester.pumpWidget(harness(apple: apple));
      await tester.pumpAndSettle();

      // 两条分支真的走到了各自的设计系统，避免 apple 变体悄悄退回 MD3 分支。
      expect(
        isGlassDesign(tester.element(find.byType(MediaServerHomeView))),
        apple,
      );
      final Rect search = tester.getRect(
        find.byKey(const ValueKey<String>('media-server-home-refresh')),
      );
      expect(search.top, greaterThanOrEqualTo(statusBar));
      // 正文让位跟着页头实测高度走：左栏 / 分段的「首页」不被页头盖住。
      final Rect libraries = tester.getRect(find.text(t.nav_home).first);
      expect(libraries.top, greaterThanOrEqualTo(search.bottom));
    });
  }

  testWidgets('服务器用户数据变更：继续观看与库行原地重拉，不清空、不重取媒体库', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    browser.libraries.add(movies);
    browser.latestByLibrary['lib-movies'] = fakeMovies(5);
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('media-server-home-continue')),
      findsNothing,
      reason: '还没有在看的',
    );
    final int resumeCalls = browser.listResumeCalls;
    final int latestCalls = browser.latestRequests.length;

    MediaServerUserDataChanges.notify('other:server');
    await tester.pumpAndSettle();
    expect(browser.listResumeCalls, resumeCalls, reason: '别的服务器的变更不重拉');

    // 服务器上开始看了一集（播放页退回 / 标记后的通知）。
    browser.resume.addAll(
      fakeEpisodes(seriesId: 's1', seasonId: 'sea1', seasonNumber: 1, count: 1),
    );
    MediaServerUserDataChanges.notify(browser.serverId);
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('media-server-home-row-lib-movies')),
      findsOneWidget,
      reason: '原地重拉不清空库行',
    );
    await tester.pumpAndSettle();
    expect(browser.listResumeCalls, resumeCalls + 1);
    expect(browser.latestRequests.length, latestCalls + 1);
    expect(
      find.byKey(const ValueKey<String>('media-server-home-continue')),
      findsOneWidget,
      reason: '继续观看跟上服务器',
    );
  });
}
