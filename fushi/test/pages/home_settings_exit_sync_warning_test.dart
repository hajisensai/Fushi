import 'package:analyzer/dart/ast/ast.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deck_list_page.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/section_visibility.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/shortcut_scope.dart';
import '../srs/srs_test_support.dart'
    show
        SrsTestAppModel,
        openSrsTestStorage,
        srsSettle,
        srsTestDonationOverrides,
        srsTestRatingGuideSeenOverrides;

/// 首页顶层同步退出守卫（[HomeSyncExitScope]）与同路由内层返回拦截的统一协调测试。
///
/// 根因：首页根路由上同时挂着顶层同步退出守卫（`HomeSyncExitScope`）和各 tab 的
/// 内层返回拦截（设置 tab 返回来源 tab、SRS 牌组详情回列表、查词页清查询 / 关弹窗、
/// 书架/视频/音乐多选、首页小组件编辑、媒体服务器嵌套栈等）。Flutter 同 route 多
/// PopScope 的回调会被**全部同步遍历**（didPop=false），此前顶层只按 `isSettingsTab`
/// 做单点特判，导致同步进行中从牌组详情 / 查词页等其它内层返回时误弹退出告警。
///
/// 修复：由 [HomeSyncExitScope] 向子树下发 [RouteBackInterceptScope] 统一登记表；
/// [SectionPopScope] 与嵌套 Navigator 宿主（`MediaServerBrowsePage`）自动登记活跃状态
/// 并在消费返回时调用 `markHandled()`，顶层只按 [shouldWarnOnExit] 的单一判据退让。
class _FakeFsrsEngine implements FsrsEngine {
  const _FakeFsrsEngine();

  @override
  String get fsrsRev => 'fake';

  @override
  bool isKnownFsrsRev(String rev) => rev == fsrsRev;

  @override
  List<double> defaultParams(SrsAlgorithm a) =>
      List<double>.filled(a.paramCount, 1);

  @override
  String? validateParams(SrsAlgorithm a, List<double> p) => null;

  @override
  double retrievability({
    required SrsAlgorithm algorithm,
    required List<double> params,
    required SrsMemory memory,
    required double elapsedDays,
  }) => 0.9;

  @override
  List<double> computeParameters({
    required SrsAlgorithm algorithm,
    required SrsFsrsTrainingSet items,
    SrsOptimizerControl? control,
  }) => defaultParams(algorithm);

  @override
  SrsEvaluation evaluateTimeSeries({
    required SrsAlgorithm algorithm,
    required SrsFsrsTrainingSet items,
  }) => const SrsEvaluation(logLoss: 0.3, rmseBins: 0.1);

  @override
  SrsEvaluation evaluate({
    required SrsAlgorithm algorithm,
    required List<double> params,
    required SrsFsrsTrainingSet items,
  }) => const SrsEvaluation(logLoss: 0.3, rmseBins: 0.1);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('shouldWarnOnExit 纯函数', () {
    test('未同步：无论内层是否处理都不告警', () {
      expect(shouldWarnOnExit(syncing: false, innerHandled: false), isFalse);
      expect(shouldWarnOnExit(syncing: false, innerHandled: true), isFalse);
    });

    test('同步中 + 无内层拦截（首页根层）：告警', () {
      expect(shouldWarnOnExit(syncing: true, innerHandled: false), isTrue);
    });

    test('同步中 + 内层已拦截 / 消费：不告警', () {
      expect(shouldWarnOnExit(syncing: true, innerHandled: true), isFalse);
    });
  });

  group('RouteBackInterceptRegistry 单元行为', () {
    test('report / remove 跟踪活跃拦截者集合', () {
      final RouteBackInterceptRegistry registry = RouteBackInterceptRegistry();
      final Object ownerA = Object();
      final Object ownerB = Object();
      expect(registry.hasActiveInterceptor, isFalse);

      registry.report(ownerA, intercepting: true);
      expect(registry.hasActiveInterceptor, isTrue);

      registry.report(ownerB, intercepting: true);
      registry.report(ownerA, intercepting: false);
      expect(registry.hasActiveInterceptor, isTrue);

      registry.remove(ownerB);
      expect(registry.hasActiveInterceptor, isFalse);
    });

    test('markHandled 在当前同步派发轮内保持为真，微任务末尾复位', () async {
      final RouteBackInterceptRegistry registry = RouteBackInterceptRegistry();
      expect(registry.hasActiveInterceptor, isFalse);

      registry.markHandled();
      expect(registry.hasActiveInterceptor, isTrue);

      await Future<void>.microtask(() {});
      expect(registry.hasActiveInterceptor, isFalse);
    });
  });

  group('HomeSyncExitScope（生产组件）统一返回拦截退让', () {
    late ValueNotifier<bool> syncing;
    late int innerBackCount;

    setUp(() {
      LocaleSettings.setLocale(AppLocale.en);
      syncing = ValueNotifier<bool>(false);
      innerBackCount = 0;
    });
    tearDown(() => syncing.dispose());

    final Finder warning = find.text(t.sync_exit_warning_title);

    testWidgets('BUG-3305：同步没在跑 + 内层拦下返回 → 不弹同步告警', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeSyncExitScope(
              syncing: syncing,
              child: SectionPopScope(
                intercepting: true,
                onIntercept: () => innerBackCount++,
                child: const Center(child: Text('home-body')),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final bool handled = await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(handled, isTrue, reason: '内层拦下返回，route 不 pop');
      expect(innerBackCount, 1);
      expect(warning, findsNothing);
    });

    testWidgets(
      '设置 tab（HomeSettingsTabContent）+ 同步中按返回 → 切回来源 tab 且不弹告警、不锁模块横滑',
      (WidgetTester tester) async {
        syncing.value = true;
        final ModuleRootTracker rootTracker = ModuleRootTracker();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HomeSyncExitScope(
                syncing: syncing,
                child: ModuleRootScope(
                  tracker: rootTracker,
                  child: HomeSettingsTabContent(
                    onReturnToPreviousTab: () => innerBackCount++,
                    child: const Center(child: Text('settings-body')),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          rootTracker.atRoot,
          isTrue,
          reason: 'BUG-3351：设置 tab 仍允许底栏横滑切出模块',
        );

        final bool handled = await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();

        expect(handled, isTrue);
        expect(innerBackCount, 1);
        expect(warning, findsNothing);
      },
    );

    testWidgets('同步中从内层 SectionPopScope 返回不弹告警，回到根层再返回才弹告警', (
      WidgetTester tester,
    ) async {
      syncing.value = true;
      bool nested = true;
      late StateSetter setHostState;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeSyncExitScope(
              syncing: syncing,
              child: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  setHostState = setState;
                  return SectionPopScope(
                    intercepting: nested,
                    onIntercept: () {
                      innerBackCount++;
                      setHostState(() => nested = false);
                    },
                    child: Center(child: Text(nested ? 'detail' : 'root')),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 第一次返回：从内层详情退回根层，不得弹同步告警。
      final bool firstHandled = await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(firstHandled, isTrue);
      expect(innerBackCount, 1);
      expect(find.text('root'), findsOneWidget);
      expect(warning, findsNothing);

      // 第二次返回：已在根层，应弹出同步退出告警。
      final bool secondHandled = await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(secondHandled, isTrue);
      expect(warning, findsOneWidget);
    });

    testWidgets('隐藏保活 tab 内的活跃 SectionPopScope 不得压制可见根层的同步告警', (
      WidgetTester tester,
    ) async {
      syncing.value = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeSyncExitScope(
              syncing: syncing,
              child: Stack(
                children: <Widget>[
                  Offstage(
                    offstage: true,
                    child: SectionVisibilityScope(
                      visible: false,
                      child: SectionPopScope(
                        intercepting: true,
                        onIntercept: () => innerBackCount++,
                        child: const Text('hidden-detail'),
                      ),
                    ),
                  ),
                  const SectionVisibilityScope(
                    visible: true,
                    child: Center(child: Text('visible-root')),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final bool handled = await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(handled, isTrue);
      expect(innerBackCount, 0, reason: '隐藏 tab 不得在背后消费返回');
      expect(warning, findsOneWidget, reason: '当前可见 tab 在根层，同步中按返回必须弹告警');
    });

    testWidgets(
      '嵌套 NavigatorPopHandler + RouteBackInterceptReporter（媒体服务器模式）同步中返回不弹告警',
      (WidgetTester tester) async {
        syncing.value = true;
        final GlobalKey<NavigatorState> nestedKey = GlobalKey<NavigatorState>();
        bool nestedCanPop = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HomeSyncExitScope(
                syncing: syncing,
                child: StatefulBuilder(
                  builder: (BuildContext context, StateSetter setState) =>
                      RouteBackInterceptReporter(
                        intercepting: nestedCanPop,
                        child: NotificationListener<NavigationNotification>(
                          onNotification: (NavigationNotification n) {
                            if (n.canHandlePop != nestedCanPop) {
                              setState(() => nestedCanPop = n.canHandlePop);
                            }
                            return false;
                          },
                          child: NavigatorPopHandler(
                            enabled: true,
                            onPopWithResult: (void _) {
                              RouteBackInterceptScope.maybeOf(
                                context,
                              )?.markHandled();
                              nestedKey.currentState?.maybePop();
                            },
                            child: HeroControllerScope.none(
                              child: Navigator(
                                key: nestedKey,
                                onGenerateRoute: (RouteSettings _) =>
                                    MaterialPageRoute<void>(
                                      builder: (_) => const Text('server-list'),
                                    ),
                              ),
                            ),
                          ),
                        ),
                      ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        nestedKey.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => const Text('server-home')),
        );
        await tester.pumpAndSettle();
        expect(find.text('server-home'), findsOneWidget);

        // 第一次返回：退回服务器列表，不弹同步告警。
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('server-list'), findsOneWidget);
        expect(warning, findsNothing);

        // 第二次返回：已在嵌套根层，应弹同步告警。
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(warning, findsOneWidget);
      },
    );

    testWidgets('回调注册顺序无关：内层先于顶层触发且同步撤回登记时，本轮仍不弹告警、下一轮恢复告警', (
      WidgetTester tester,
    ) async {
      syncing.value = true;
      final RouteBackInterceptRegistry externalRegistry =
          RouteBackInterceptRegistry();
      final Object owner = Object();
      externalRegistry.report(owner, intercepting: true);

      // 内层 PopScope 挂在顶层 PopScope 外面，确保它在 ModalRoute._popEntries 中排在前面。
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PopScope<Object?>(
              canPop: false,
              onPopInvokedWithResult: (bool didPop, Object? _) {
                if (didPop) return;
                if (externalRegistry.hasActiveInterceptor) {
                  innerBackCount++;
                  externalRegistry.remove(owner);
                  externalRegistry.markHandled();
                }
              },
              child: PopScope<Object?>(
                canPop: false,
                onPopInvokedWithResult: (bool didPop, Object? _) async {
                  if (didPop) return;
                  if (!shouldWarnOnExit(
                    syncing: syncing.value,
                    innerHandled: externalRegistry.hasActiveInterceptor,
                  )) {
                    return;
                  }
                  await showDialog<void>(
                    context: tester.element(find.byType(Scaffold)),
                    builder: (_) => Text(t.sync_exit_warning_title),
                  );
                },
                child: const Text('order-probe'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 第一轮：内层先跑并同步 remove(owner)，但 markHandled() 守住本轮同步派发。
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(innerBackCount, 1);
      expect(warning, findsNothing);

      // 第二轮：微任务已复位且 owner 已撤回，顶层正常弹告警。
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(warning, findsOneWidget);
    });

    testWidgets('同步在回调前已结束 → 不弹告警（读实时值，不是 build 快照）', (
      WidgetTester tester,
    ) async {
      syncing.value = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeSyncExitScope(
              syncing: syncing,
              child: const Center(child: Text('home-body')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // 不 pump：PopScope 仍是 canPop:false 的那一版，但同步已经结束。
      syncing.value = false;

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(warning, findsNothing);
    });

    for (final bool apple in <bool>[false, true]) {
      final String ds = apple ? 'Apple' : 'MD3';
      testWidgets('[$ds] 真实 SrsDeckListPage：同步中从牌组详情返回列表不弹告警，回到复习根层再返回才弹', (
        WidgetTester tester,
      ) async {
        tester.view.physicalSize = const Size(412, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final SrsStorage srs = (await tester.runAsync(openSrsTestStorage))!;
        final SrsDbStore store = (await tester.runAsync(
          () => SrsDbStore.open(
            core: srs.core,
            profileUid: '01928c3e-0000-7000-8000-0000000000bb',
            deviceId: 'test-device',
            engine: const _FakeFsrsEngine(),
          ),
        ))!;
        final AppModel appModel = SrsTestAppModel();
        await ensureMemoryPrefs(appModel, tester: tester);

        syncing.value = true;
        await tester.pumpWidget(
          ProviderScope(
            overrides: <Override>[
              appProvider.overrideWith((Ref ref) => appModel),
              ...srsTestDonationOverrides,
              srsStoreProvider.overrideWith((Ref ref) async => store),
              srsRwkvServiceProvider.overrideWith((Ref ref) async => null),
              srsCardFaceBuilderProvider.overrideWithValue(
                (BuildContext context, SrsCardFace face) =>
                    SrsPlainCardFace(face: face),
              ),
              srsReviewChromeFloatingProvider.overrideWithValue(false),
              ...srsTestRatingGuideSeenOverrides,
            ],
            child: TranslationProvider(
              child: withShortcutScope(
                MaterialApp(
                  theme: buildFushiThemeData(
                    scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
                    textTheme: Typography.material2021().black,
                    glass: FushiGlassMaterial.off,
                    glassDesign: apple,
                  ),
                  builder: (BuildContext context, Widget? child) =>
                      FushiGlassScope(child: child!),
                  home: HomeSyncExitScope(
                    syncing: syncing,
                    child: const SectionVisibilityScope(
                      visible: true,
                      child: SrsDeckListPage(),
                    ),
                  ),
                ),
                registry: appModel.shortcutRegistry,
              ),
            ),
          ),
        );
        await srsSettle(tester, minRounds: 12);

        final Finder deckRow = find.byKey(
          ValueKey<String>('srs-deck-${store.defaultDeckId}'),
        );
        final Finder deckDetail = find.byKey(
          ValueKey<String>('srs-home-detail-${store.defaultDeckId}'),
        );
        expect(deckRow, findsOneWidget);
        expect(deckDetail, findsNothing);

        // 窄屏点牌组进入详情层（同一路由上的内层 SectionPopScope 激活）。
        await tester.tap(deckRow);
        await srsSettle(tester, minRounds: 12);
        expect(deckDetail, findsOneWidget);

        // 同步进行中从牌组详情按返回 → 回到牌组列表，不弹同步退出告警。
        final bool firstHandled = await tester.binding.handlePopRoute();
        await srsSettle(tester, minRounds: 12);
        expect(firstHandled, isTrue);
        expect(deckDetail, findsNothing);
        expect(deckRow, findsOneWidget);
        expect(warning, findsNothing, reason: '牌组详情已消费本次返回，顶层不得同时弹同步告警');

        // 已在复习根层，同步仍在进行中再按返回 → 应弹同步退出告警。
        final bool secondHandled = await tester.binding.handlePopRoute();
        await srsSettle(tester, minRounds: 12);
        expect(secondHandled, isTrue);
        expect(warning, findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      });
    }
  });

  group('源码守卫：首页同路由返回拦截统一登记，禁止新增逐页特判或裸 PopScope', () {
    test('HomePage 顶层退出拦截走 HomeSyncExitScope 且不再按页面特判', () {
      final DartSource homeAst = DartSource.file(
        'lib/src/pages/implementations/home_page.dart',
      );
      final FunctionBody homeBuild = homeAst.body(
        'build',
        owner: '_HomePageState',
      );
      final List<Expression> syncScopes = callsNamed(
        homeBuild,
        'HomeSyncExitScope',
      );
      expect(
        syncScopes,
        hasLength(1),
        reason: '_HomePageState.build 须挂 HomeSyncExitScope',
      );
      expect(
        namedArgumentOf(syncScopes.single, 'isSettingsTab'),
        isNull,
        reason: '顶层同步告警不得再按页面传特判回调（应由内层统一向 RouteBackInterceptScope 登记）',
      );

      final FunctionBody exitBuild = homeAst.body(
        'build',
        owner: '_HomeSyncExitScopeState',
      );
      expect(
        callsNamed(exitBuild, 'RouteBackInterceptScope'),
        hasLength(1),
        reason: 'HomeSyncExitScope 必须向子树提供 RouteBackInterceptScope',
      );

      final FunctionBody settingsBuild = homeAst.body(
        'build',
        owner: 'HomeSettingsTabContent',
      );
      final List<Expression> settingsPop = callsNamed(
        settingsBuild,
        'SectionPopScope',
      );
      expect(
        settingsPop,
        hasLength(1),
        reason: '设置 tab 返回拦截须经 SectionPopScope 统一登记',
      );
      expect(
        namedArgumentOf(settingsPop.single, 'locksModuleRoot')?.toSource(),
        'false',
        reason: 'BUG-3351：设置 tab 仍允许横滑切出模块',
      );

      // home_page.dart 内唯一的裸 PopScope 只能属于 HomeSyncExitScope 自身。
      final List<Expression> allRawPopScopes = <Expression>[
        for (final CompilationUnit unit in homeAst.units)
          ...callsNamed(unit, 'PopScope'),
      ];
      expect(
        allRawPopScopes,
        hasLength(1),
        reason: 'home_page.dart 中除 HomeSyncExitScope 外不得再出现裸 PopScope',
      );
      expect(
        'valueListenable: syncInProgress,'
            .allMatches(homeAst.code(homeAst.units.single))
            .length,
        0,
        reason: '顶层同步告警只能在 HomeSyncExitScope 内读在飞标志',
      );
    });

    test(
      '首页所有同路由内层页不写裸 PopScope，统一走 SectionPopScope / RouteBackInterceptReporter',
      () {
        const List<String> sectionPopScopeFiles = <String>[
          'lib/src/pages/implementations/home_dictionary_page.dart',
          'lib/src/pages/implementations/home_dashboard_page.dart',
          'lib/src/pages/implementations/music/music_track_list.dart',
          'lib/src/pages/implementations/srs/srs_deck_list_page.dart',
          'lib/src/pages/implementations/srs/apple/apple_srs_home.part.dart',
          'lib/src/pages/implementations/home_video_page.dart',
          'lib/src/pages/implementations/reader_fushi_history_page.dart',
          'lib/src/pages/implementations/games_library_page.dart',
          'lib/src/pages/implementations/media_library_shell.dart',
          'lib/src/lookup/lookup_popup_pop_scope.dart',
        ];
        for (final String path in sectionPopScopeFiles) {
          final DartSource ast = DartSource.file(path);
          final List<Expression> rawPops = <Expression>[
            for (final CompilationUnit unit in ast.units)
              ...callsNamed(unit, 'PopScope'),
          ];
          final List<Expression> sectionPops = <Expression>[
            for (final CompilationUnit unit in ast.units)
              ...callsNamed(unit, 'SectionPopScope'),
          ];
          expect(
            rawPops,
            isEmpty,
            reason: '$path 活在首页同路由内，不得使用裸 PopScope（须走 SectionPopScope 统一登记）',
          );
          expect(
            sectionPops,
            isNotEmpty,
            reason: '$path 应通过 SectionPopScope 承接页内系统返回拦截',
          );
        }

        final DartSource mediaServerAst = DartSource.file(
          'lib/src/pages/implementations/media_server/media_server_browse_page.dart',
        );
        final FunctionBody mediaBuild = mediaServerAst.body(
          'build',
          owner: '_MediaServerBrowsePageState',
        );
        expect(
          callsNamed(mediaBuild, 'RouteBackInterceptReporter'),
          hasLength(1),
          reason:
              'MediaServerBrowsePage 嵌套 NavigatorPopHandler 必须套 RouteBackInterceptReporter',
        );
        expect(
          callsNamed(mediaBuild, 'markHandled'),
          hasLength(1),
          reason: 'MediaServerBrowsePage 消费系统返回时必须调用 markHandled()',
        );
      },
    );
  });
}
