// 首页「复习」入口条（HomeDashboardPanel.srsReview）：显示判据、计数口径、点击接线、
// 「今日已完成」状态，MD3 与 Apple 两套设计系统各跑一遍。
//
// 真实首页（HomeDashboardPage）+ 内存库上的真 SrsDbStore；DB 读写一律放
// tester.runAsync（fake zone 里 await 真异步会挂死）。
//
// 真实像素预览：设环境变量 FUSHI_PREVIEW_DIR=<目录> 时额外输出手机竖屏 / 宽屏两张
// PNG（不设时跳过，CI 不写文件）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/rendering.dart'
    show MatrixUtils, RenderParagraph, RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/leaderboard/leaderboard_service.dart';
import 'package:fushi/src/models/home_dashboard_panel.dart';
import 'package:fushi/src/models/home_widget_layout.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/pages/implementations/home_dashboard_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart'
    show homeShellTabNotifier, HomeTab;
import 'package:fushi/src/pages/implementations/home_srs_panel.dart';
import 'package:fushi/src/pages/implementations/home_widget_frame.dart'
    show HomeAppleWidgetCard;
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deck_list_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';
import 'package:fushi/src/srs/srs_due_eta.dart';
import 'package:fushi/src/srs/srs_home_stats.dart';
import 'package:fushi/src/stats/study_goal_record.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show FushiShellTheme, ShellContentLayout;
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart'
    show appleColorsOf;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_op_ledger.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../srs/srs_test_support.dart' show SrsTestEngine, openSrsTestStorage;
import '../helpers/fake_anki_repository.dart';
import '../helpers/fushi_icon_fonts.dart';
import '../helpers/pump_real_until.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/book_stream_overrides.dart';

const String _kProfile = '01928c3e-0000-7000-8000-0000000000bb';

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  // ── 纯判据 ──────────────────────────────────────────────────────────────

  group('homeSrsAutoDefault（旧自动档判据，只用于迁移）', () {
    test('Anki 制卡、没有复习卡的存量用户：自动档不放', () {
      expect(homeSrsAutoDefault(miningToReview: false, totalCards: 0), isFalse);
      // 卡数还在加载：同样不放。
      expect(
        homeSrsAutoDefault(miningToReview: false, totalCards: null),
        isFalse,
      );
    });

    test('在用复习：挖词目标 = 复习，或已有复习卡', () {
      expect(homeSrsAutoDefault(miningToReview: true, totalCards: 0), isTrue);
      expect(
        homeSrsAutoDefault(miningToReview: true, totalCards: null),
        isTrue,
      );
      expect(homeSrsAutoDefault(miningToReview: false, totalCards: 3), isTrue);
    });
  });

  test('首页卸载后，首页用的复习数据不再随写库重算', () async {
    final Map<String, int> reads = <String, int>{};
    void count(String name) => reads[name] = (reads[name] ?? 0) + 1;
    final StateProvider<int> writes = StateProvider<int>((Ref ref) => 0);
    final ProviderContainer c = ProviderContainer(
      overrides: <Override>[
        srsDeckListProvider.overrideWith((Ref ref) async {
          ref.watch(writes);
          count('decks');
          return null;
        }),
        srsDueCostProvider.overrideWith((Ref ref) async {
          ref.watch(writes);
          count('cost');
          return null;
        }),
        srsTodayReviewSummaryProvider.overrideWith((Ref ref) async {
          ref.watch(writes);
          count('today');
          return null;
        }),
        srsHomeStatsProvider.overrideWith((Ref ref) async {
          ref.watch(writes);
          count('stats');
          return null;
        }),
      ],
    );
    addTearDown(c.dispose);
    final List<ProviderSubscription<Object?>> home =
        <ProviderSubscription<Object?>>[
          c.listen<Object?>(homeSrsDeckListProvider, (_, _) {}),
          c.listen<Object?>(homeSrsDueCostProvider, (_, _) {}),
          c.listen<Object?>(homeSrsTodayReviewsProvider, (_, _) {}),
          c.listen<Object?>(homeSrsStatsProvider, (_, _) {}),
        ];
    c.read(writes.notifier).state++;
    await c.pump();
    const Map<String, int> mounted = <String, int>{
      'decks': 2,
      'cost': 2,
      'today': 2,
      'stats': 2,
    };
    expect(reads, mounted, reason: '对照：首页在时每次写库都重算');
    for (final ProviderSubscription<Object?> s in home) {
      s.close();
    }
    await c.pump();
    c.read(writes.notifier).state++;
    await c.pump();
    expect(reads, mounted);
  });

  group('migrateHomeWidgetLayout · 复习组件', () {
    bool placed(
      HomeGridKind grid, {
      HomeDashboardPanelMode mode = HomeDashboardPanelMode.auto,
      bool auto = false,
    }) => migrateHomeWidgetLayout(
      grid: grid,
      modes: <HomeDashboardPanel, HomeDashboardPanelMode>{
        HomeDashboardPanel.srsReview: mode,
      },
      auto: HomeWidgetAutoFacts(srsReview: auto),
    ).any((HomeWidgetItem e) => e.kind == HomeWidgetKind.srsReview);

    for (final HomeGridKind grid in HomeGridKind.values) {
      test('${grid.wire} · 自动档跟判据走；钉的档位优先于自动判据', () {
        expect(placed(grid), isFalse);
        expect(placed(grid, auto: true), isTrue);
        expect(placed(grid, mode: HomeDashboardPanelMode.shown), isTrue);
        expect(
          placed(grid, mode: HomeDashboardPanelMode.hidden, auto: true),
          isFalse,
        );
      });
    }

    test('默认模板里复习是 1×1（窄、宽同档）；窄网格半栏个数为奇数时末位放宽成 2×1', () {
      HomeWidgetSize sizeIn(
        HomeGridKind grid, {
        required bool tracking,
        HomeWidgetKind kind = HomeWidgetKind.srsReview,
      }) => migrateHomeWidgetLayout(
        grid: grid,
        modes: const <HomeDashboardPanel, HomeDashboardPanelMode>{},
        auto: HomeWidgetAutoFacts(srsReview: true, tracking: tracking),
      ).singleWhere((HomeWidgetItem e) => e.kind == kind).size;
      for (final HomeGridKind grid in HomeGridKind.values) {
        for (final bool tracking in <bool>[true, false]) {
          expect(sizeIn(grid, tracking: tracking), const HomeWidgetSize(1, 1));
        }
      }
      // 窄：今日 / 复习 / 追踪三块半栏，最后一块落单就占满一行，不留半格空洞。
      expect(
        sizeIn(
          HomeGridKind.compact,
          tracking: true,
          kind: HomeWidgetKind.tracking,
        ),
        const HomeWidgetSize(2, 1),
      );
    });

    test('复习模块关着：组件不可用（布局里保留，不渲染）', () {
      bool available({required bool srs}) => homeWidgetAvailable(
        HomeWidgetKind.srsReview,
        reading: true,
        watching: true,
        playing: true,
        srs: srs,
        tracking: true,
        ai: true,
      );
      expect(available(srs: false), isFalse);
      expect(available(srs: true), isTrue);
    });
  });

  group('HomeDashboardPanel 旧偏好只读解码', () {
    test('未知 / 坏值回落 auto（不进 map）', () {
      expect(
        decodeHomeDashboardPanelModes(
          '{"srs_review":"hidden"}',
        )[HomeDashboardPanel.srsReview],
        HomeDashboardPanelMode.hidden,
      );
      expect(decodeHomeDashboardPanelModes('{"srs_review":"auto"}'), isEmpty);
      expect(decodeHomeDashboardPanelModes(''), isEmpty);
      expect(decodeHomeDashboardPanelModes('not json'), isEmpty);
      expect(decodeHomeDashboardPanelModes('{"srs_review":"x"}'), isEmpty);
    });
  });

  // ── 真实首页 ────────────────────────────────────────────────────────────

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync('fushi_srs_home_pp');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => pathProviderDir.path,
    );
  });
  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (pathProviderDir.existsSync()) {
      pathProviderDir.deleteSync(recursive: true);
    }
  });

  late FushiDatabase db;
  late PlatformServices platformServices;
  late AppModel appModel;
  late Directory storeDir;
  late SrsDbStore store;
  late PreferencesRepository prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    LocaleSettings.setLocale(AppLocale.zhCn);
    homeShellTabNotifier.value = HomeTab.home;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    // 空库首页会在最上面挂新手引导卡，窄列下把复习条挤出首屏；本文件只测复习条。
    await prefs.setOnboardingHomeCardDismissed(value: true);
    storeDir = Directory.systemTemp.createTempSync('fushi_srs_home');
    platformServices = testPlatformServices();
    appModel = AppModel(platformServices)
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
    final SrsStorage srs = await openSrsTestStorage();
    store = await SrsDbStore.open(
      core: srs.core,
      profileUid: _kProfile,
      deviceId: 'test-device',
      // 「今日」一行的用例要真的答卡（测试 FSRS 引擎，与其它 SRS 页测试同一份）。
      engine: const SrsTestEngine(),
    );
  });

  tearDown(() async {
    await db.close();
    if (storeDir.existsSync()) storeDir.deleteSync(recursive: true);
  });

  Future<void> addNote(String expression, {String? deckId}) => store
      .createNote(
        noteTypeId: store.lapisNoteTypeId,
        deckId: deckId,
        fieldsById: <String, String>{
          srsLapisFieldId(_kProfile, 'Expression'): expression,
          srsLapisFieldId(_kProfile, 'MainDefinition'): 'meaning',
        },
      )
      .then((_) {});

  /// 复习模块开 + 挖词目标（默认 Anki）。
  Future<void> useSrs({required SrsMiningTarget target}) async {
    await appModel.setModuleEnabled(ModuleId.srs, true);
    await appModel.prefsRepo.setSrsMiningTarget(target);
  }

  /// 往偏好 `home_widget_layout` 写一份布局（= 用户编辑过首页）。
  Future<void> storeLayout({
    List<HomeWidgetItem>? compact,
    List<HomeWidgetItem>? wide,
  }) => appModel.prefsRepo.setHomeWidgetLayout(
    HomeWidgetLayout(compact: compact, wide: wide),
  );

  /// 只有一块复习组件（[size]）的布局，窄、宽两份都写。
  Future<void> storeSrsOnly(HomeWidgetSize size) => storeLayout(
    compact: <HomeWidgetItem>[HomeWidgetItem(HomeWidgetKind.srsReview, size)],
    wide: <HomeWidgetItem>[HomeWidgetItem(HomeWidgetKind.srsReview, size)],
  );

  void useSize(WidgetTester tester, Size logical, {double dpr = 1}) {
    tester.view.physicalSize = logical * dpr;
    tester.view.devicePixelRatio = dpr;
    addTearDown(tester.view.reset);
  }

  ThemeData theme({required bool apple}) => buildFushiThemeData(
    scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
    textTheme: Typography.material2021().black,
    glass: FushiGlassMaterial.off,
    glassDesign: apple,
  );

  List<Override> overrides() => <Override>[
    platformServicesProvider.overrideWithValue(platformServices),
    ankiRepositoryProvider.overrideWithValue(FakeAnkiRepository()),
    appProvider.overrideWith((Ref ref) => appModel),
    srsStoreProvider.overrideWith((Ref ref) async => store),
    srsCardFaceBuilderProvider.overrideWithValue(
      (BuildContext context, SrsCardFace face) => SrsPlainCardFace(face: face),
    ),
    completedEpubBookKeysOneShotOverride(),
    fushiBooksProvider.overrideWith((ref, language) async => <MediaItem>[]),
    bookLastReadAtProvider.overrideWith((ref) async => <String, int>{}),
    epubBookUidByKeyProvider.overrideWith((ref) async => <String, String>{}),
    leaderboardServiceProvider.overrideWith(
      (Ref _) => LeaderboardService(
        database: () => db,
        supportRoot: () async => storeDir,
        profileId: () async => 1,
        httpClientFactory: () async => throw StateError('no network'),
      ),
    ),
  ];

  final GlobalKey boundaryKey = GlobalKey();

  /// [layout] 为 null = 主题默认（重设计外壳下是拼贴：首页复习块画成海报色块
  /// `_HomeSrsPoster`）；[ShellContentLayout.grid] 钉回封面网格（原一行条面板）。
  Widget app(Widget home, {required bool apple, ShellContentLayout? layout}) =>
      ProviderScope(
        overrides: overrides(),
        child: TranslationProvider(
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: layout == null
                ? theme(apple: apple)
                : theme(apple: apple).copyWith(
                    // 展开进显式 `<ThemeExtension<dynamic>>[...]` 时 CFE 报元素类型不匹配
                    // （analyzer 不报），改成 toList + add。
                    extensions: theme(apple: apple).extensions.values.toList()
                      ..add(FushiShellTheme(contentLayout: layout)),
                  ),
            builder: (BuildContext context, Widget? child) => RepaintBoundary(
              key: boundaryKey,
              child: FushiGlassScope(child: child!),
            ),
            home: home,
          ),
        ),
      );

  Widget dashboard() =>
      Scaffold(body: HomeDashboardPage(videoRepo: VideoBookRepository(db)));

  /// 让真实 drift 读与帧都推进（不用 pumpAndSettle：DB + FutureProvider 不会 settle）。
  Future<void> settle(WidgetTester tester, {int rounds = 12}) async {
    for (int i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  /// 等到 [done] 成立再断言：只看状态，不赌几轮够不够。成立之后仍转满 [minRounds]
  /// 轮，让尾活（后到的读库、动画）落定。
  Future<void> settleUntil(
    WidgetTester tester,
    bool Function() done, {
    required String what,
    int minRounds = 12,
  }) => pumpRealUntil(
    tester,
    done,
    what: what,
    realStep: const Duration(milliseconds: 5),
    pumpStep: const Duration(milliseconds: 60),
    minRounds: minRounds,
  );

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  }

  final Finder panel = find.byType(HomeSrsPanel);
  final Finder start = find.byKey(
    const ValueKey<String>('home-srs-panel-start'),
  );

  for (final bool apple in <bool>[false, true]) {
    final String ds = apple ? 'Apple' : 'MD3';

    testWidgets('$ds · Anki 制卡、没有复习卡的用户：首页没有复习条', (WidgetTester tester) async {
      useSize(tester, const Size(420, 900));
      await tester.runAsync(() => useSrs(target: SrsMiningTarget.anki));
      await tester.pumpWidget(app(dashboard(), apple: apple));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(panel, findsNothing);
      expect(find.text(t.home_srs_panel_start), findsNothing);
      await unmount(tester);
    });

    testWidgets('$ds · 复习模块关着（默认）：首页没有复习条', (WidgetTester tester) async {
      useSize(tester, const Size(420, 900));
      await tester.runAsync(() => addNote('食べる'));
      await tester.pumpWidget(app(dashboard(), apple: apple));
      await settle(tester);
      expect(panel, findsNothing);
      await unmount(tester);
    });

    testWidgets('$ds · 已有复习卡（目标仍是 Anki）：自动显示', (WidgetTester tester) async {
      useSize(tester, const Size(420, 900));
      await tester.runAsync(() async {
        await useSrs(target: SrsMiningTarget.anki);
        await addNote('食べる');
      });
      await tester.pumpWidget(app(dashboard(), apple: apple));
      await settleUntil(
        tester,
        () => panel.evaluate().isNotEmpty,
        what: '复习块出现',
      );
      expect(panel, findsOneWidget);
      // 用户 2026-12-24：复习卡铺主题色太刺眼，和其他组件同一卡面。
      final Finder card = find.descendant(
        of: panel,
        matching: find.byType(HomeAppleWidgetCard),
      );
      final AnimatedContainer surface = tester.widget<AnimatedContainer>(
        find
            .descendant(of: card, matching: find.byType(AnimatedContainer))
            .first,
      );
      expect(
        (surface.decoration! as ShapeDecoration).color,
        appleColorsOf(tester.element(card)).secondaryGroupedBackground,
      );
      await unmount(tester);
    });

    testWidgets('$ds · 旧面板设置钉成隐藏：迁移出的首个布局不放复习，在用复习也不显示', (
      WidgetTester tester,
    ) async {
      useSize(tester, const Size(420, 900));
      await tester.runAsync(() async {
        await useSrs(target: SrsMiningTarget.srs);
        await addNote('食べる');
        await prefs.setHomeDashboardPanels(
          '{"${HomeDashboardPanel.srsReview.id}":"${HomeDashboardPanelMode.hidden.wire}"}',
        );
      });
      await tester.pumpWidget(app(dashboard(), apple: apple));
      await settle(tester);
      expect(panel, findsNothing);
      await unmount(tester);
    });

    testWidgets('$ds · 复习放上首页后：复习模块关掉整块不渲染，重新打开就回来', (
      WidgetTester tester,
    ) async {
      useSize(tester, const Size(420, 900));
      await tester.runAsync(() async {
        await addNote('食べる');
        await storeSrsOnly(const HomeWidgetSize(1, 1));
      });
      await tester.pumpWidget(app(dashboard(), apple: apple));
      await settle(tester);
      expect(panel, findsNothing, reason: '复习模块默认关着');
      expect(
        find.byKey(const ValueKey<String>('home-widget/srs_review')),
        findsNothing,
      );

      await tester.runAsync(() => useSrs(target: SrsMiningTarget.anki));
      await settleUntil(
        tester,
        () => panel.evaluate().isNotEmpty,
        what: '模块打开后复习块回来',
      );
      expect(panel, findsOneWidget, reason: '布局里保留着，模块打开就回来');

      await tester.runAsync(
        () => appModel.setModuleEnabled(ModuleId.srs, false),
      );
      await settle(tester);
      expect(panel, findsNothing);
      expect(
        appModel.prefsRepo.homeWidgetLayout.compact!.single.kind,
        HomeWidgetKind.srsReview,
        reason: '不可用不改布局',
      );
      await unmount(tester);
    });

    for (final ShellContentLayout layout in ShellContentLayout.values) {
      testWidgets('$ds · ${layout.name} · 计数与牌组列表顶层行之和一致（含子牌组）', (
        WidgetTester tester,
      ) async {
        useSize(tester, const Size(420, 900));
        await tester.runAsync(() async {
          await useSrs(target: SrsMiningTarget.srs);
          await addNote('食べる');
          await addNote('飲む');
          final String parent = await store.createDeck('漫画');
          final String child = await store.createDeck('一巻', parentId: parent);
          await addNote('走る', deckId: child);
          // 三色计数挂在 2×1 档。
          await storeSrsOnly(const HomeWidgetSize(2, 1));
        });
        // 首页与牌组列表挂在同一个 ProviderScope 里换页：两个 scope 都覆盖成同一个
        // [appModel] 时，各自卸载都会 dispose 它一次（ChangeNotifierProvider 拥有它）。
        final ValueNotifier<Widget> page = ValueNotifier<Widget>(dashboard());
        addTearDown(page.dispose);
        await tester.pumpWidget(
          app(
            ValueListenableBuilder<Widget>(
              valueListenable: page,
              builder: (BuildContext context, Widget current, Widget? _) =>
                  current,
            ),
            apple: apple,
            layout: layout,
          ),
        );
        await settleUntil(
          tester,
          () => find
              .byKey(const ValueKey<String>('home-srs-panel-counts'))
              .evaluate()
              .isNotEmpty,
          what: '首页三色计数出现',
        );
        // 封面网格（卡片外观）与拼贴（海报色块）的 2×1 复习块都挂同一个三色计数
        // `home-srs-panel-counts`（SrsCountTriple）。
        final SrsCountTriple home = tester.widget<SrsCountTriple>(
          find.descendant(
            of: panel,
            matching: find.byKey(
              const ValueKey<String>('home-srs-panel-counts'),
            ),
          ),
        );

        // 牌组列表：顶层行上的三色计数（顶层已含子牌组）。
        final List<SrsDeckSummary> decks = (await tester.runAsync(
          store.deckSummaries,
        ))!;
        page.value = const SrsDeckListPage();
        await settleUntil(
          tester,
          () => decks
              .where((SrsDeckSummary d) => d.depth == 0)
              .every(
                (SrsDeckSummary d) => find
                    .byKey(ValueKey<String>('srs-deck-${d.deck.id}'))
                    .evaluate()
                    .isNotEmpty,
              ),
          what: '牌组列表的顶层行都出现',
        );
        int sumNew = 0, sumLearn = 0, sumReview = 0;
        for (final SrsDeckSummary d in decks.where(
          (SrsDeckSummary d) => d.depth == 0,
        )) {
          // Apple 牌组行是 SF Rounded 三色计数（方案 A），M3E 是牌组表的计数列。
          final Finder counts = find.descendant(
            of: find.byKey(ValueKey<String>('srs-deck-${d.deck.id}')),
            matching: find.byType(
              apple ? SrsAppleCountTriple : SrsDeckCountCells,
            ),
          );
          if (apple) {
            final SrsAppleCountTriple row = tester.widget<SrsAppleCountTriple>(
              counts,
            );
            sumNew += row.newCount;
            sumLearn += row.learnCount;
            sumReview += row.reviewCount;
          } else {
            final SrsDeckCountCells row = tester.widget<SrsDeckCountCells>(
              counts,
            );
            sumNew += row.newCount;
            sumLearn += row.learnCount;
            sumReview += row.review.due;
          }
        }
        expect(sumNew, 3, reason: '三张新卡（其中一张在子牌组）');
        expect(home.newCount, sumNew);
        expect(home.learnCount, sumLearn);
        expect(home.reviewCount, sumReview);
        await unmount(tester);
      });
    }

    testWidgets('$ds · 点「开始复习」直接进复习页；点条目进牌组列表 tab', (
      WidgetTester tester,
    ) async {
      // 「开始复习」只挂在不矮的格子里（宽网格；窄网格一行高的格子只放大字）。
      useSize(tester, const Size(1280, 900));
      await tester.runAsync(() async {
        await useSrs(target: SrsMiningTarget.srs);
        await addNote('食べる');
      });
      await tester.pumpWidget(app(dashboard(), apple: apple));
      await settleUntil(
        tester,
        () => start.evaluate().isNotEmpty,
        what: '「开始」按钮出现',
      );
      expect(start, findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('home-srs-panel-open')),
      );
      await tester.pump();
      expect(homeShellTabNotifier.value, HomeTab.srs);
      homeShellTabNotifier.value = HomeTab.home;

      await tester.tap(start);
      await settleUntil(
        tester,
        () => find.byType(SrsReviewPage).evaluate().isNotEmpty,
        what: '进到复习页',
      );
      final SrsReviewPage review = tester.widget<SrsReviewPage>(
        find.byType(SrsReviewPage),
      );
      expect(review.deckId, store.defaultDeckId);
      await unmount(tester);
    });

    testWidgets('$ds · 今天没有待复习的卡：显示「今日已完成」，没有开始按钮', (
      WidgetTester tester,
    ) async {
      useSize(tester, const Size(420, 900));
      await tester.runAsync(() => useSrs(target: SrsMiningTarget.srs));
      await tester.pumpWidget(app(dashboard(), apple: apple));
      await settleUntil(
        tester,
        () => find.text(t.home_srs_panel_done).evaluate().isNotEmpty,
        what: '复习块显示已完成',
      );
      expect(panel, findsOneWidget);
      expect(find.text(t.home_srs_panel_done), findsOneWidget);
      expect(start, findsNothing);
      await unmount(tester);
    });

    testWidgets('$ds · 「今日」一行：今天已复习张数 · 用时 · 正确率，与统计口径同一数据源', (
      WidgetTester tester,
    ) async {
      // 「今日」一行挂在宽网格的 2×1 档。
      useSize(tester, const Size(1280, 900));
      final List<String> cards = <String>[];
      await tester.runAsync(() async {
        await useSrs(target: SrsMiningTarget.srs);
        await storeSrsOnly(const HomeWidgetSize(2, 1));
        for (final String w in <String>['食べる', '飲む', '走る']) {
          final String note = await store.createNote(
            noteTypeId: store.lapisNoteTypeId,
            fieldsById: <String, String>{
              srsLapisFieldId(_kProfile, 'Expression'): w,
              srsLapisFieldId(_kProfile, 'MainDefinition'): 'meaning',
            },
          );
          cards.add((await store.cardsOfNote(note)).first.id);
        }
      });
      await tester.pumpWidget(app(dashboard(), apple: apple));
      await settleUntil(
        tester,
        () => find
            .byKey(const ValueKey<String>('home-srs-panel-today'))
            .evaluate()
            .isNotEmpty,
        what: '今天一行出现',
      );
      final Finder today = find.descendant(
        of: panel,
        matching: find.byKey(const ValueKey<String>('home-srs-panel-today')),
      );
      // 还没复习：0 张、没有正确率。
      expect(
        tester.widget<Text>(today).data,
        homeSrsTodayLine(SrsTodayReviewSummary.empty),
      );
      expect(tester.widget<Text>(today).data, isNot(contains('%')));

      await tester.runAsync(() async {
        await store.answer(cards[0], 3, durationMs: 70000);
        await store.answer(cards[1], 1, durationMs: 5000);
      });
      final ProviderContainer container = ProviderScope.containerOf(
        tester.element(panel),
      );
      container.read(srsStoreChangeFeedProvider.notifier).debugEmit();
      await settleUntil(
        tester,
        () => tester.widget<Text>(today).data!.contains('%'),
        what: '今天一行带上正确率',
      );
      final SrsTodayReviewSummary summary = (await tester.runAsync(
        store.todayReviewSummary,
      ))!;
      expect(summary.count, 2);
      expect(summary.again, 1);
      final String line = tester.widget<Text>(today).data!;
      expect(line, homeSrsTodayLine(summary));
      expect(line, contains('2'));
      expect(line, contains('50%'));
      expect(tester.takeException(), isNull);
      await unmount(tester);
    });

    testWidgets('$ds · 「做完还要多久」：计数 × 内核每卡用时，挂在大字下', (
      WidgetTester tester,
    ) async {
      useSize(tester, const Size(1280, 900));
      await tester.runAsync(() async {
        await useSrs(target: SrsMiningTarget.srs);
        await storeSrsOnly(const HomeWidgetSize(2, 1));
        for (final String w in <String>['食べる', '飲む', '走る']) {
          await store.createNote(
            noteTypeId: store.lapisNoteTypeId,
            fieldsById: <String, String>{
              srsLapisFieldId(_kProfile, 'Expression'): w,
              srsLapisFieldId(_kProfile, 'MainDefinition'): 'meaning',
            },
          );
        }
      });
      await tester.pumpWidget(app(dashboard(), apple: apple));
      await settleUntil(
        tester,
        () => find
            .byKey(const ValueKey<String>('home-srs-panel-eta'))
            .evaluate()
            .isNotEmpty,
        what: '预计用时出现',
      );
      final SrsDueCosts costs = (await tester.runAsync(store.dueCost))!;
      // 还没有作答：每卡按默认用时（新卡 20 秒 + 一轮学习步 20 秒），也没有哪个顶层牌组有自己的一份。
      expect(costs.all.samples, 0);
      expect(costs.roots, isEmpty);
      final List<SrsDeckSummary> decks = (await tester.runAsync(
        store.deckSummaries,
      ))!;
      // 按顶层牌组各乘各的每卡用时（[SrsDueCosts.etaFor]），与只用整体那份的 3 张新卡相同。
      final Duration total = costs.etaFor(decks);
      expect(
        total,
        costs.all.etaFor(newCount: 3, learnCount: 0, reviewCount: 0),
      );
      final String expected = t.srs_due_eta_to_finish(
        eta: formatSrsDueEta(total).long,
      );
      final Finder eta = find.descendant(
        of: panel,
        matching: find.byKey(const ValueKey<String>('home-srs-panel-eta')),
      );
      expect(eta, findsOneWidget);
      expect(
        tester.widget<Text>(eta).textSpan!.toPlainText(),
        contains(expected),
      );
      expect(tester.takeException(), isNull);
      await unmount(tester);
    });

    testWidgets('$ds · 有复习目标的首页被整页盖住时，写库不重算复习统计；露出后补上', (
      WidgetTester tester,
    ) async {
      useSize(tester, const Size(1280, 900));
      await tester.runAsync(() async {
        await useSrs(target: SrsMiningTarget.srs);
        await appModel.prefsRepo.setStudyGoals(<StudyGoal>[
          StudyGoal(
            id: 'reviews',
            metric: StudyGoalId.reviews,
            period: StudyGoalPeriod.daily,
            target: 50,
          ),
        ]);
      });
      int statsReads() =>
          SrsOpLedger.debugWindow()['dart:load_stats']?.count ?? 0;
      SrsOpLedger.reset();
      await tester.pumpWidget(app(dashboard(), apple: apple));
      await settleUntil(tester, () => statsReads() > 0, what: '首页读了复习统计');
      expect(statsReads(), greaterThan(0), reason: '对照：首页在屏上确实读这份统计');

      final BuildContext home = tester.element(find.byType(HomeDashboardPage));
      final ProviderContainer container = ProviderScope.containerOf(home);
      final NavigatorState navigator = Navigator.of(home);
      navigator
          .push<void>(MaterialPageRoute<void>(builder: (_) => const Scaffold()))
          .ignore();
      await settle(tester);
      SrsOpLedger.reset();
      container.read(srsStoreChangeFeedProvider.notifier).debugEmit();
      await settle(tester);
      expect(SrsOpLedger.debugWindow()['dart:load_stats'], isNull);

      navigator.pop();
      await settleUntil(tester, () => statsReads() > 0, what: '回到首页后补读复习统计');
      expect(statsReads(), 1);
      await unmount(tester);
    });

    // 网格格子定高：封面网格（卡片外观）与拼贴（海报色块）都是骨架与加载完、
    // 有卡与没卡同一高度。宽网格 2×1 档（计数 + 开始按钮都挂）。
    for (final ShellContentLayout layout in ShellContentLayout.values) {
      testWidgets('$ds · ${layout.name} · 计数加载中挂骨架，行高与加载完一致；制卡刷新信号后计数更新', (
        WidgetTester tester,
      ) async {
        useSize(tester, const Size(1280, 900));
        await tester.runAsync(() async {
          await useSrs(target: SrsMiningTarget.srs);
          await storeSrsOnly(const HomeWidgetSize(2, 1));
        });
        await tester.pumpWidget(app(dashboard(), apple: apple, layout: layout));
        // 首帧：数据还没回来，挂骨架。
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('home-srs-panel-skeleton')),
          findsOneWidget,
        );
        final double loadingHeight = tester.getSize(panel).height;
        await settleUntil(
          tester,
          () => find.text(t.home_srs_panel_done).evaluate().isNotEmpty,
          what: '复习块显示已完成',
        );
        expect(tester.getSize(panel).height, loadingHeight);
        expect(find.text(t.home_srs_panel_done), findsOneWidget);

        // 制卡写进复习 → 库发变更事件 → 刷新信号。
        await tester.runAsync(() => addNote('食べる'));
        final ProviderContainer container = ProviderScope.containerOf(
          tester.element(panel),
        );
        container.read(srsStoreChangeFeedProvider.notifier).debugEmit();
        await settleUntil(
          tester,
          () => start.evaluate().isNotEmpty,
          what: '制卡后「开始」按钮出现',
        );
        expect(start, findsOneWidget);
        expect(
          tester
              .widget<SrsCountTriple>(
                find.descendant(
                  of: panel,
                  matching: find.byKey(
                    const ValueKey<String>('home-srs-panel-counts'),
                  ),
                ),
              )
              .newCount,
          1,
        );
        expect(find.text(t.home_srs_panel_done), findsNothing);
        expect(tester.getSize(panel).height, loadingHeight);
        await unmount(tester);
      });
    }

    // 最矮的格子：宽网格行高夹到下限 104（刚过断点的横屏窗口 / 840 宽窗口）、窄网格
    // 一行高；1×1 与 2×1 各一遍。骨架与「大字 + 计数 + 开始」按可用尺寸收，不溢出；
    // 放不下按钮的 1×1 只放大字（spec：格子不矮时才挂「开始复习」）。
    for (final (Size, HomeWidgetSize) c in const <(Size, HomeWidgetSize)>[
      (Size(620, 420), HomeWidgetSize(1, 1)),
      (Size(620, 420), HomeWidgetSize(2, 1)),
      (Size(840, 1000), HomeWidgetSize(1, 1)),
      (Size(240, 900), HomeWidgetSize(1, 1)),
      (Size(240, 900), HomeWidgetSize(2, 1)),
    ]) {
      testWidgets('$ds · 最矮格 ${c.$1.width.toInt()}×${c.$1.height.toInt()} '
          '${c.$2}：骨架与「大字 + 开始」按可用尺寸收窄，不溢出', (WidgetTester tester) async {
        useSize(tester, c.$1);
        await tester.runAsync(() async {
          await useSrs(target: SrsMiningTarget.srs);
          await addNote('食べる');
          await storeSrsOnly(c.$2);
        });
        await tester.pumpWidget(app(dashboard(), apple: apple));
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('home-srs-panel-skeleton')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull, reason: '骨架溢出');
        await settleUntil(
          tester,
          () => find
              .byKey(const ValueKey<String>('home-srs-panel-remaining'))
              .evaluate()
              .isNotEmpty,
          what: '剩余数出现',
        );
        expect(
          find.byKey(const ValueKey<String>('home-srs-panel-remaining')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull, reason: '大字 / 计数 / 开始按钮溢出');
        if (start.evaluate().isNotEmpty) {
          final Rect cell = tester.getRect(panel);
          final Rect button = tester.getRect(start);
          expect(button.bottom, lessThanOrEqualTo(cell.bottom + 0.5));
          expect(button.right, lessThanOrEqualTo(cell.right + 0.5));
        }
        await unmount(tester);
      });
    }
  }

  // ── 「今日」「复习」两张卡文字完整（设计稿 11-20 #12：不许把卡片变大） ────────
  //
  // 用户实机：今日卡副行「21687 / 300…」、复习卡副行「… · 正确…」被截断。卡片尺寸
  // 由网格决定、这里钉死与改前相同；卡里每段文字既不省略号截断，也不被格子裁掉。
  group('今日 / 复习卡文字完整', () {
    const Map<String, Size> sizes = <String, Size>{
      'wide-min': Size(620, 420),
      'desktop': Size(1280, 720),
      // 「今日」够宽时柱条挂在结束侧（用户截图那一档）。
      'desktop-wide': Size(1920, 1080),
      'phone': Size(392, 820),
    };
    // 卡片尺寸钉在 [_kCardSizes]：不靠把卡变大来放下文字。
    for (final bool apple in <bool>[false, true]) {
      for (final ShellContentLayout? layout in <ShellContentLayout?>[
        null,
        ShellContentLayout.grid,
      ]) {
        for (final MapEntry<String, Size> size in sizes.entries) {
          final String tag =
              '${apple ? 'Apple' : 'MD3'} · ${layout?.name ?? 'collage'} · '
              '${size.key}';
          testWidgets('$tag：两张卡所有文字都没溢出，卡片尺寸不变', (WidgetTester tester) async {
            useSize(tester, size.value);
            final String? shotDir = Platform.environment['FUSHI_PREVIEW_DIR'];
            await tester.runAsync(() async {
              if (shotDir != null) {
                // 真实像素预览：图标字体 + 系统中文字体（否则是 Ahem 方块）。
                await loadFushiIconFonts();
                final Uint8List bytes = await File(
                  r'C:\Windows\Fonts\Deng.ttf',
                ).readAsBytes();
                for (final String family in <String>[
                  'Roboto',
                  '.SF UI Text',
                  '.SF Pro Text',
                ]) {
                  await (FontLoader(family)..addFont(
                        Future<ByteData>.value(ByteData.sublistView(bytes)),
                      ))
                      .load();
                }
              }
              await useSrs(target: SrsMiningTarget.srs);
              await appModel.prefsRepo.setReadingGoalDailyChars(30000);
              await db.setReadingStatistic(
                ReadingStatisticsCompanion.insert(
                  title: '陰の実力者になりたくて！',
                  dateKey: FushiTimeFormat.dayKey(DateTime.now()),
                  charactersRead: 21687,
                  readingTimeMs: (2 * 60 + 45) * 60000,
                  lastStatisticModified: DateTime.now().millisecondsSinceEpoch,
                ),
              );
              final List<String> cards = <String>[];
              for (final String w in <String>['食べる', '飲む', '走る', '読む']) {
                final String note = await store.createNote(
                  noteTypeId: store.lapisNoteTypeId,
                  fieldsById: <String, String>{
                    srsLapisFieldId(_kProfile, 'Expression'): w,
                    srsLapisFieldId(_kProfile, 'MainDefinition'): 'meaning',
                  },
                );
                cards.add((await store.cardsOfNote(note)).first.id);
              }
              await store.answer(cards[0], 3, durationMs: 46 * 60000);
              await store.answer(cards[1], 1, durationMs: 5000);
              // 钉住尺寸：自适应组件有空位会自己长大，那就查不到小卡了。
              await storeLayout(
                compact: const <HomeWidgetItem>[
                  HomeWidgetItem(
                    HomeWidgetKind.today,
                    HomeWidgetSize(2, 1),
                    fixed: true,
                  ),
                  HomeWidgetItem(
                    HomeWidgetKind.srsReview,
                    HomeWidgetSize(2, 1),
                    fixed: true,
                  ),
                ],
                wide: const <HomeWidgetItem>[
                  HomeWidgetItem(
                    HomeWidgetKind.today,
                    HomeWidgetSize(2, 1),
                    fixed: true,
                  ),
                  HomeWidgetItem(
                    HomeWidgetKind.srsReview,
                    HomeWidgetSize(1, 1),
                    fixed: true,
                  ),
                ],
              );
            });
            await tester.pumpWidget(
              app(dashboard(), apple: apple, layout: layout),
            );
            await settleUntil(
              tester,
              () =>
                  find
                      .byKey(const ValueKey<String>('home-study-card'))
                      .evaluate()
                      .isNotEmpty &&
                  find
                      .byKey(const ValueKey<String>('home-srs-panel-remaining'))
                      .evaluate()
                      .isNotEmpty,
              what: '今日卡与复习卡都读到数',
              minRounds: 20,
            );
            expect(tester.takeException(), isNull);

            final Finder today = find.byKey(
              const ValueKey<String>('home-study-card'),
            );
            final Finder review = find.byKey(
              const ValueKey<String>('home-srs-panel'),
            );
            expect(today, findsOneWidget);
            expect(review, findsOneWidget);
            for (final (String name, Finder card) in <(String, Finder)>[
              ('today', today),
              ('review', review),
            ]) {
              final Rect box = tester.getRect(card);
              // ignore: avoid_print
              print('CARD $tag $name ${box.size}');
              final Size? want = _kCardSizes['$tag $name'];
              if (want != null) {
                // 表里是 toStringAsFixed(1) 的值。
                expect(
                  (box.width - want.width).abs() < 0.06 &&
                      (box.height - want.height).abs() < 0.06,
                  isTrue,
                  reason: '$tag $name 卡片尺寸变了：${box.size} ≠ $want',
                );
              }
              final Iterable<Element> texts = find
                  .descendant(of: card, matching: find.byType(RichText))
                  .evaluate();
              expect(texts, isNotEmpty);
              for (final Element e in texts) {
                final RenderParagraph p = e.renderObject! as RenderParagraph;
                final String s = p.text.toPlainText();
                if (s.trim().isEmpty) continue;
                expect(
                  p.didExceedMaxLines,
                  isFalse,
                  reason: '$tag $name「$s」被截断',
                );
                final Rect r = MatrixUtils.transformRect(
                  p.getTransformTo(null),
                  Offset.zero & p.size,
                );
                // 文字本身的盒子也不能露出卡外（被格子裁掉看不见）。
                expect(
                  r.left >= box.left - 0.5 &&
                      r.right <= box.right + 0.5 &&
                      r.top >= box.top - 0.5 &&
                      r.bottom <= box.bottom + 0.5,
                  isTrue,
                  reason: '$tag $name「$s」$r 超出卡片 $box',
                );
                // 自然宽度放得下（softWrap:false 的单行被横向挤掉也算截断）。用段落自己量：行内图标
                // （WidgetSpan）的尺寸只有段落知道，另起 TextPainter 量不了。
                final bool fitsOneLine =
                    p.getMaxIntrinsicWidth(double.infinity) <=
                    p.size.width + 0.5;
                expect(
                  fitsOneLine || p.maxLines != 1 || p.softWrap,
                  isTrue,
                  reason: '$tag $name「$s」单行放不下',
                );
              }
            }
            if (shotDir != null) {
              await tester.runAsync(() async {
                final RenderRepaintBoundary boundary =
                    boundaryKey.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary;
                final ui.Image image = await boundary.toImage(pixelRatio: 2);
                final ByteData? png = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                final String name = tag.replaceAll(
                  RegExp(r'[^A-Za-z0-9-]+'),
                  '_',
                );
                final File out = File('$shotDir/home_today_review_$name.png');
                await out.parent.create(recursive: true);
                await out.writeAsBytes(png!.buffer.asUint8List());
              });
            }
            await unmount(tester);
          });
        }
      }
    }
  });

  // ── 真实像素预览（FUSHI_PREVIEW_DIR 设了才跑） ──────────────────────────

  final String? previewDir = Platform.environment['FUSHI_PREVIEW_DIR'];
  for (final (String name, Size size) shot in <(String, Size)>[
    ('phone_portrait', const Size(392, 820)),
    ('wide', const Size(1366, 820)),
  ]) {
    for (final bool apple in <bool>[false, true]) {
      testWidgets(
        '预览 ${shot.$1} · ${apple ? 'apple' : 'md3'}',
        skip: previewDir == null,
        (WidgetTester tester) async {
          await tester.runAsync(() async {
            await loadFushiIconFonts();
            for (final String family in <String>[
              'Roboto',
              '.SF UI Text',
              '.SF Pro Text',
            ]) {
              final Uint8List bytes = await File(
                r'C:\Windows\Fonts\Deng.ttf',
              ).readAsBytes();
              await (FontLoader(family)..addFont(
                    Future<ByteData>.value(ByteData.sublistView(bytes)),
                  ))
                  .load();
            }
            await useSrs(target: SrsMiningTarget.srs);
            for (final String w in <String>['食べる', '飲む', '走る', '読む']) {
              await addNote(w);
            }
          });
          useSize(tester, shot.$2, dpr: 2);
          await tester.pumpWidget(app(dashboard(), apple: apple));
          await settleUntil(
            tester,
            () => panel.evaluate().isNotEmpty,
            what: '复习块出现',
            minRounds: 20,
          );
          expect(panel, findsOneWidget);
          await tester.runAsync(() async {
            final RenderRepaintBoundary boundary =
                boundaryKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final ui.Image image = await boundary.toImage(pixelRatio: 2);
            final ByteData? png = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final File out = File(
              '$previewDir/home_srs_${shot.$1}_${apple ? 'apple' : 'md3'}.png',
            );
            await out.parent.create(recursive: true);
            await out.writeAsBytes(png!.buffer.asUint8List());
          });
          await unmount(tester);
        },
      );
    }
  }
}

/// 「今日 / 复习卡文字完整」组：卡片尺寸（键 = 用例标签 + 卡名）。两张卡都钉住格数，
/// 页面有空位时行高最多放大到 1.2 倍（[kHomeWidgetRowStretch]）。
final Map<String, Size> _kCardSizes = <String, Size>{
  for (final String design in <String>['MD3', 'Apple'])
    for (final String layout in <String>['collage', 'grid']) ...<String, Size>{
      '$design · $layout · wide-min today': const Size(184.0, 124.8),
      '$design · $layout · wide-min review': const Size(85.0, 124.8),
      '$design · $layout · desktop today': const Size(404.0, 157.9),
      '$design · $layout · desktop review': const Size(195.0, 157.9),
      '$design · $layout · desktop-wide today': const Size(617.3, 168.0),
      '$design · $layout · desktop-wide review': const Size(301.7, 168.0),
      '$design · $layout · phone today': const Size(352.0, 97.3),
      '$design · $layout · phone review': const Size(352.0, 97.3),
    },
};
