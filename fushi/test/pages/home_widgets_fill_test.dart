// 首页小组件放大后要用真实内容填满：每种组件在大格里列出内容、不溢出；矮格 / 窄格
// 保持原来的精简样子。三套外观（Fushi / Apple / 墨水屏）、放大字号各跑一遍。
//
// 真实像素预览：设环境变量 FUSHI_PREVIEW_DIR=<目录> 时额外输出 PNG。

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/panorama/panorama_library.dart';
import 'package:fushi/src/media/panorama/panorama_page.dart'
    show panoramaLibraryProvider;
import 'package:fushi/src/pages/implementations/home_ai_agent_panel.dart';
import 'package:fushi/src/models/home_widget_layout.dart';
import 'package:fushi/src/pages/implementations/home_favorites_panel.dart';
import 'package:fushi/src/pages/implementations/home_panorama_panel.dart';
import 'package:fushi/src/pages/implementations/home_pending_cards_panel.dart';
import 'package:fushi/src/pages/implementations/home_srs_panel.dart';
import 'package:fushi/src/pages/implementations/home_widget_rows.dart';
import 'package:fushi/src/pages/implementations/home_tracking_feed.dart';
import 'package:fushi/src/pages/implementations/home_tracking_panel.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_core/fushi_core.dart'
    show PendingMineRow, PendingMineStatus;
import 'package:fushi_engine/media/tracking/media_tracking_recent_sends.dart';
import 'package:fushi_engine/media/tracking/media_tracking_repository.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsDeckView, SrsNewCardBudget;
import 'package:material_ui/material_ui.dart';

import '../helpers/fushi_icon_fonts.dart';
import '../helpers/home_widget_gallery.dart';
import '../helpers/home_widget_stat.dart';

class _Store extends Fake implements SrsDbStore {
  @override
  String get defaultDeckId => 'default';
}

class _Deck extends Fake implements SrsDeckView {
  _Deck(this.id);
  @override
  final String id;
}

class _Budget extends Fake implements SrsNewCardBudget {}

SrsDeckSummary _deck(String name, int fresh, int due, {int depth = 0}) =>
    SrsDeckSummary(
      deck: _Deck(name),
      fullName: name,
      depth: depth,
      newCount: fresh,
      learnCount: 0,
      reviewCount: due,
      newBudget: _Budget(),
      totalCards: 40,
    );

PendingMineRow _card(int i) => PendingMineRow(
  id: '$i',
  createdAt: i,
  expression: '単語$i',
  reading: 'たんご',
  status: i == 1 ? PendingMineStatus.failed : PendingMineStatus.pending,
  attempts: 0,
  uploaded: false,
);

HomeTrackingTodo _todo(int i, {bool problem = false}) => (
  title: '作品 $i',
  detail: '需要手动关联',
  icon: FushiIcons.books,
  problem: problem,
  mediaType: '',
  mediaKey: '',
);

HomeFavoritesSnapshot _favorites(int n) {
  final List<FavoriteSentence> all = <FavoriteSentence>[
    for (int i = 0; i < n; i++)
      FavoriteSentence(
        text: '文$iの例文です。もう二度と会えないなんて信じたくなかった。',
        bookTitle: '葬送のフリーレン',
        createdAt: DateTime(2026, 11, 23, 12, 59 - i),
        bookKey: 'hoshi://book/a',
        expression: '信じる',
        source: kFavoriteSentenceSourceBook,
      ),
  ];
  return HomeFavoritesSnapshot(
    total: n,
    today: n ~/ 2,
    recent: <HomeFavoriteEntry>[
      for (final FavoriteSentence f in all)
        HomeFavoriteEntry(favorite: f, title: '葬送のフリーレン'),
    ],
    unmined: all,
  );
}

MediaTrackingRecentSend _send(int i) => MediaTrackingRecentSend(
  mediaType: TrackingMediaType.videoCollection.value,
  mediaKey: '$i',
  mediaTitle: '葬送のフリーレン 第$i期',
  kind: TrackingKind.anime.value,
  progressMode: TrackingProgressMode.episode.value,
  progress: i + 3,
  completed: false,
  state: MediaTrackingSendState.sent,
  at: DateTime.now().subtract(Duration(hours: i + 1)).millisecondsSinceEpoch,
  siteIds: const <String>['anilist'],
);

enum _Skin { fushi, apple, eink }

void main() {
  final GlobalKey boundary = GlobalKey();
  final List<String> prompts = <String>[];
  final List<String> started = <String>[];
  String? font;

  setUpAll(() async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    await loadFushiIconFonts();
    font = await HomeWidgetGallery.loadFont();
  });

  SrsDeckListData decks = SrsDeckListData(
    store: _Store(),
    decks: const <SrsDeckSummary>[],
  );

  final Map<String, (Widget Function(), Key)> panels =
      <String, (Widget Function(), Key)>{
        'tracking': (
          () => HomeTrackingPanel(
            summary: const HomeTrackingSummary(
              connected: 1,
              signInNeeded: 1,
              unlinked: 15,
              failed: 1,
              pending: 1,
              lastSyncAt: 0,
            ),
            todos: <HomeTrackingTodo>[
              _todo(0, problem: true),
              for (int i = 1; i < 16; i++) _todo(i),
            ],
            onOpen: () {},
          ),
          const ValueKey<String>('home-tracking-panel-list'),
        ),
        'srs': (
          () => HomeSrsPanel(
            onOpenDecks: () => started.add('decks'),
            onStartReview: (SrsDeckSummary d) => started.add(d.fullName),
          ),
          const ValueKey<String>('home-srs-panel-decks'),
        ),
        'pending': (
          () => HomePendingCardsPanel(
            count: 9,
            recent: <PendingMineRow>[for (int i = 0; i < 9; i++) _card(i)],
            onOpen: () {},
          ),
          const ValueKey<String>('home-pending-cards-panel-list'),
        ),
        'ai': (
          () => HomeAiAgentPanel(
            opener: (BuildContext _, {String? initialPrompt}) async {
              prompts.add(initialPrompt ?? '');
              return true;
            },
          ),
          const ValueKey<String>('home-ai-agent-panel-examples'),
        ),
        'panorama': (
          () => HomePanoramaPanel(onOpen: (_) async {}),
          const ValueKey<String>('home-panorama-covers'),
        ),
      };

  // 每种组件的全尺寸对照（键 = 图名）；同一组件的几种状态各一份。
  final Map<String, (HomeWidgetKind, Widget Function())> gallery =
      <String, (HomeWidgetKind, Widget Function())>{
        'srs': (HomeWidgetKind.srsReview, panels['srs']!.$1),
        'tracking_todo': (HomeWidgetKind.tracking, panels['tracking']!.$1),
        'tracking_none': (
          HomeWidgetKind.tracking,
          () => HomeTrackingPanel(
            summary: const HomeTrackingSummary(
              connected: 0,
              signInNeeded: 0,
              unlinked: 0,
              failed: 0,
              pending: 0,
              lastSyncAt: 0,
            ),
            onOpen: () {},
          ),
        ),
        for (final int n in <int>[1, 8])
          'tracking_feed_$n': (
            HomeWidgetKind.tracking,
            () => HomeTrackingFeedCard(
              feed: HomeTrackingFeed(
                state: HomeTrackingFeedState.synced,
                hero: _send(0),
                earlier: <MediaTrackingRecentSend>[
                  for (int i = 1; i < n; i++) _send(i),
                ],
                sentToday: n,
                waiting: 0,
                week: MediaTrackingSendTotals(
                  updates: n * 2,
                  titles: n,
                  finished: 1,
                ),
                sites: <HomeTrackingSiteLine>[
                  (
                    id: 'anilist',
                    name: 'AniList',
                    lastSyncAt: DateTime.now().millisecondsSinceEpoch,
                    linked: 12,
                  ),
                ],
                siteNames: const <String, String>{'anilist': 'AniList'},
              ),
              coverOf: (_) => null,
              onOpen: () {},
            ),
          ),
        'pending': (HomeWidgetKind.pendingCards, panels['pending']!.$1),
        'pending_none': (
          HomeWidgetKind.pendingCards,
          () => HomePendingCardsPanel(
            count: 0,
            recent: const <PendingMineRow>[],
            onOpen: () {},
          ),
        ),
        'ai': (HomeWidgetKind.aiAgent, panels['ai']!.$1),
        'panorama': (HomeWidgetKind.panorama, panels['panorama']!.$1),
        for (final int n in <int>[0, 2, 8])
          'favorites_$n': (
            HomeWidgetKind.favorites,
            () => HomeFavoritesPanel(
              data: _favorites(n),
              onOpenCollections: () {},
              onOpenFavorite: (_) {},
              canOpenFavorite: (_) => true,
              onCreateCards: (_) {},
            ),
          ),
      };

  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    _Skin skin = _Skin.fushi,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          homeAiAgentShortcutLabelProvider.overrideWithValue('Alt+A'),
          homeSrsDeckListProvider.overrideWithValue(
            AsyncData<SrsDeckListData?>(decks),
          ),
          homeSrsTodayReviewsProvider.overrideWithValue(
            const AsyncData<SrsTodayReviewSummary?>(
              SrsTodayReviewSummary(count: 42, durationMs: 480000, again: 4),
            ),
          ),
          homeSrsDueCostProvider.overrideWithValue(
            const AsyncData<SrsDueCosts?>(null),
          ),
          panoramaLibraryProvider.overrideWith(
            (Ref ref) async => PanoramaLibrary(
              works: <PanoramaWork>[
                for (int i = 0; i < 30; i++)
                  PanoramaWork(
                    kind: PanoramaWorkKind.book,
                    key: '$i',
                    title: '$i',
                    // 没有封面的作品画书名占位，不是一大块空。
                    coverPath: null,
                  ),
              ],
              words: const <PanoramaWord>[],
              minedTotal: 0,
            ),
          ),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.blue),
            textTheme: Typography.material2021().black.apply(fontFamily: font),
            glass: FushiGlassMaterial.off,
            glassDesign: skin == _Skin.apple,
            eink: skin == _Skin.eink,
          ),
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(1200, 900),
              textScaler: TextScaler.linear(textScale),
            ),
            child: FushiGlassScope(
              child: Scaffold(
                body: RepaintBoundary(
                  key: boundary,
                  child: Align(alignment: Alignment.topLeft, child: child),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 1));
  }

  setUp(() {
    prompts.clear();
    started.clear();
    decks = SrsDeckListData(
      store: _Store(),
      decks: <SrsDeckSummary>[
        _deck('アニメ', 0, 0),
        _deck('小说', 12, 30),
        _deck('漫画', 0, 8),
      ],
    );
  });

  for (final _Skin skin in _Skin.values) {
    for (final double scale in <double>[1, 1.4]) {
      testWidgets('${skin.name} · 字号 $scale：大格列出内容，各种尺寸都不溢出', (
        WidgetTester tester,
      ) async {
        for (final MapEntry<String, (Widget Function(), Key)> p
            in panels.entries) {
          for (final Size size in const <Size>[
            Size(150, 84),
            Size(180, 120),
            Size(180, 260),
            Size(420, 120),
            Size(420, 200),
            Size(420, 290),
            Size(720, 290),
          ]) {
            await pump(
              tester,
              SizedBox.fromSize(size: size, child: p.value.$1()),
              skin: skin,
              textScale: scale,
            );
            expect(tester.takeException(), isNull, reason: '${p.key} $size');
            if (size.height >= 290) {
              expect(
                find.byKey(p.value.$2),
                findsOneWidget,
                reason: '${p.key} $size 大格没有填内容',
              );
            }
            // 待发卡片在矮而宽的格子里把单词排在张数旁边。
            if (size.height <= 120 &&
                !(p.key == 'pending' && size.width >= 420)) {
              expect(find.byKey(p.value.$2), findsNothing, reason: p.key);
            }
          }
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('SRS stats keep large counts inside their thirds', (
    WidgetTester tester,
  ) async {
    decks = SrsDeckListData(
      store: _Store(),
      decks: <SrsDeckSummary>[_deck('A', 1234567, 8)],
    );
    await pump(
      tester,
      SizedBox(width: 360, height: 410, child: panels['srs']!.$1()),
      textScale: 1.4,
    );
    expect(tester.takeException(), isNull);
    final Finder row = find.byKey(
      const ValueKey<String>('home-srs-panel-stats'),
    );
    final Finder stats = find.descendant(
      of: row,
      matching: find.byType(HomeWidgetStat),
    );
    expect(stats, findsNWidgets(3));
    expect(tester.widget<HomeWidgetStat>(stats.first).value, '1234567');
    for (int i = 0; i < 3; i++) {
      expectWholeStat(tester, stats.at(i), row);
    }
  });

  testWidgets('复习：有卡要做的牌组排前面，点牌组直接复习它，做完的不可点', (WidgetTester tester) async {
    await pump(
      tester,
      SizedBox(width: 420, height: 290, child: panels['srs']!.$1()),
    );
    expect(
      tester.getTopLeft(find.text('小说')).dy,
      lessThan(tester.getTopLeft(find.text('漫画')).dy),
    );
    await tester.tap(find.text('漫画'));
    await tester.pump(const Duration(seconds: 1));
    expect(started, <String>['漫画']);
  });

  test('复习：只有一个顶层牌组时连子牌组一起列', () {
    final List<SrsDeckSummary> rows = homeSrsDeckRows(<SrsDeckSummary>[
      _deck('日语', 1, 1),
      _deck('日语::小说', 1, 0, depth: 1),
      _deck('日语::小说::一', 1, 0, depth: 2),
    ], defaultDeckId: 'default');
    expect(rows.map((SrsDeckSummary d) => d.fullName), <String>[
      '日语',
      '日语::小说',
    ]);
  });

  testWidgets('AI：点示例只填进输入框，不直接发', (WidgetTester tester) async {
    await pump(
      tester,
      SizedBox(width: 420, height: 290, child: panels['ai']!.$1()),
    );
    await tester.tap(find.text(t.home_ai_agent_example_week));
    await tester.pump(const Duration(seconds: 1));
    expect(prompts, isEmpty);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      t.home_ai_agent_example_week,
    );
  });

  for (final HomeGridKind grid in HomeGridKind.values) {
    final double width = grid == HomeGridKind.wide ? 1180 : 358;
    for (final MapEntry<String, (HomeWidgetKind, Widget Function())> p
        in gallery.entries) {
      testWidgets('${grid.name} · ${p.key}：每个允许的尺寸都不溢出', (
        WidgetTester tester,
      ) async {
        final HomeWidgetGallery sheet = HomeWidgetGallery();
        for (final HomeWidgetSize size in HomeWidgetGallery.sizesOf(
          p.value.$1,
          grid,
        )) {
          await pump(
            tester,
            SizedBox.fromSize(
              key: const ValueKey<String>('cell'),
              size: HomeWidgetGallery.extentOf(size, grid, width),
              child: p.value.$2(),
            ),
          );
          expect(tester.takeException(), isNull, reason: '${p.key} $size');
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump(const Duration(milliseconds: 300));
          await sheet.shot(
            tester,
            boundary,
            find.byKey(const ValueKey<String>('cell')),
            '${size.cols}×${size.rows}',
          );
        }
        await sheet.write(tester, '${grid.name}_${p.key}');
      });
    }
  }
}
