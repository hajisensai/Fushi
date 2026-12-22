// RWKV 没准备好时复习页 / 牌组列表 / 首页的状态（PR #2711 审查）：
//
// 1. 复习页不能永远停在「等 RWKV」：
//    a. 竞态——「就绪」事件在 `_loadNext` 等排队结果时就来了（那时 `_finished` 还是 false，事件被丢掉），
//       之后再也没有就绪事件。pending 落定时要当场看一次服务，已就绪就重排。
//    b. 服务就绪但打分失败——服务转「出错」（RWKV 排程内核，engine 的 srs_rwkv_service_test 覆盖），复习页
//       给出错误与「重试」，重试就绪后自动出卡，而不是一页静默的空白。
// 2. 牌组列表 / 首页：RWKV 牌组的到期数在等 RWKV 时显示「准备中」而不是 0；RWKV 就绪后列表自己重读。
//
// 走真实路径：内存库 + 确定性假排程内核 + 真 store 的 RWKV-Instant 排队；只把 RWKV 服务换成可控的替身
// （服务本身的行为在 packages/fushi_engine/test/srs/srs_rwkv_service_test.dart）。

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/pages/implementations/home_nav_peek.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_rwkv_models.dart';
import 'package:fushi_engine/srs/srs_rwkv_service.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';
import 'srs_test_support.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/real_until.dart';

/// 可控的 RWKV 服务替身：阶段由测试拨，事件**同步**发出（复现「事件在排队途中到达」的时序）。
class _FakeRwkvService extends SrsRwkvService {
  _FakeRwkvService({required super.store, required Directory dir})
    : super(
        models: SrsRwkvModels(dir: dir),
        snapshotDir: dir,
      );

  final StreamController<SrsRwkvStatus> _events =
      StreamController<SrsRwkvStatus>.broadcast(sync: true);
  SrsRwkvStatus _now = const SrsRwkvStatus(SrsRwkvPhase.preparing);

  /// 没就绪时被排队调用（store 触发准备）就当场就绪——就绪事件落在复习页还在等这次排队结果的时候。
  bool readyWhenAsked = false;

  /// 就绪时下一次打分失败：与真服务一样转「出错」并返回 null。
  bool failNextScoring = false;
  int scoringCalls = 0;

  void emit(SrsRwkvStatus status) {
    _now = status;
    _events.add(status);
  }

  @override
  SrsRwkvStatus get status => _now;

  @override
  Stream<SrsRwkvStatus> get statusChanges => _events.stream;

  @override
  bool get ready => _now.phase == SrsRwkvPhase.ready;

  @override
  Future<void> start({bool force = false}) async {
    emit(const SrsRwkvStatus(SrsRwkvPhase.ready));
  }

  @override
  Future<List<double>?> instantRetrievability(
    List<SrsRwkvCandidate> cards, {
    required int atMs,
  }) => _score(cards);

  @override
  Future<List<double>?> currentRetrievability(
    List<SrsRwkvCandidate> cards, {
    required int nowMs,
  }) => _score(cards);

  Future<List<double>?> _score(List<SrsRwkvCandidate> cards) async {
    scoringCalls++;
    if (!ready) {
      if (readyWhenAsked) emit(const SrsRwkvStatus(SrsRwkvPhase.ready));
      return null;
    }
    if (failNextScoring) {
      failNextScoring = false;
      emit(
        SrsRwkvStatus(SrsRwkvPhase.failed, error: StateError('worker exited')),
      );
      return null;
    }
    return List<double>.filled(cards.length, 0.1);
  }

  @override
  Future<void> close() async {
    await _events.close();
    await super.close();
  }
}

Future<void> _settle(WidgetTester tester, {int rounds = 16}) async {
  await srsSettle(tester, minRounds: rounds);
}

/// 复习页的排队 / 读卡 / 渲染是真异步（原生库 + 内存库），完成要多少墙钟取决于机器负载：固定轮数的
/// [_settle]（约 80 ms 墙钟）在并发跑满的测试机上可能连第一次排队都没等完，页面还在初始加载（既无「等 RWKV」
/// 也无卡面），断言就落在半路。这里先走一遍 [_settle]，再按轮推进直到页面到达 [reached] 描述的状态，最多等
/// [timeout] 墙钟；到不了就原样交给后面的断言报红（不放宽断言，只是不在加载半路下结论）。
Future<void> _settleUntil(
  WidgetTester tester,
  bool Function() reached, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final Stopwatch clock = Stopwatch()..start();
  await _settle(tester);
  while (!reached() && clock.elapsed < timeout) {
    await _settle(tester, rounds: 1);
  }
}

bool _pendingShown() => find
    .byKey(const ValueKey<String>('srs-review-rwkv-pending'))
    .evaluate()
    .isNotEmpty;

bool _retryShown() => find
    .byKey(const ValueKey<String>('srs-review-rwkv-retry'))
    .evaluate()
    .isNotEmpty;

/// 默认牌组（算法缺省 RWKV）里 [n] 张已毕业的复习卡，时钟拨到第二天（避开同日重复守卫）。
Future<(FushiDatabase, SrsDbStore)> _storeWithReviewCards(int n) async {
  final SrsTestClock clock = SrsTestClock();
  final (FushiDatabase db, SrsDbStore store) = await openSrsTestStore(
    clock: clock,
  );
  expect(
    (await store.schedulingConfigFor(store.defaultDeckId)).algorithm,
    SrsAlgorithm.rwkv,
  );
  for (int i = 0; i < n; i++) {
    final String note = await store.createNote(
      noteTypeId: store.lapisNoteTypeId,
      createdAt: 1700000000000 + i,
      fieldsById: <String, String>{
        srsLapisFieldId(kSrsTestProfile, 'Expression'): '単語$i',
        srsLapisFieldId(kSrsTestProfile, 'MainDefinition'): '意味$i',
      },
    );
    await store.answer((await store.cardsOfNote(note)).single.id, 4);
    clock.advance(const Duration(seconds: 1));
  }
  clock.advance(const Duration(days: 1));
  return (db, store);
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  Future<(ProviderContainer, List<String>)> pumpReview(
    WidgetTester tester,
    SrsDbStore store,
    _FakeRwkvService rwkv,
  ) async {
    final List<String> faces = <String>[];
    final AppModel hostApp = AppModel(testPlatformServices());
    await ensureMemoryPrefs(hostApp, tester: tester);
    final ProviderContainer container = ProviderContainer(
      overrides: <Override>[
        appProvider.overrideWith((Ref ref) => hostApp),
        srsStoreProvider.overrideWith((Ref ref) async => store),
        srsRwkvServiceProvider.overrideWith((Ref ref) async => rwkv),
        srsMediaStoreProvider.overrideWith(
          (Ref ref) async => null as SrsMediaStore?,
        ),
        srsCardFaceBuilderProvider.overrideWithValue((
          BuildContext context,
          SrsCardFace face,
        ) {
          // 卡面占位（还没有卡）的 id 是空串：只记真正上屏的卡。
          if (face.cardId.isNotEmpty) faces.add(face.cardId);
          return SrsPlainCardFace(face: face);
        }),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: MaterialApp(
            theme: buildFushiThemeData(
              scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
              textTheme: Typography.material2021().black,
              glass: FushiGlassMaterial.off,
              glassDesign: false,
            ),
            builder: (BuildContext context, Widget? child) =>
                FushiGlassScope(child: child!),
            home: SrsReviewPage(
              deckId: store.defaultDeckId,
              deckName: 'Default',
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    return (container, faces);
  }

  testWidgets('就绪事件落在排队途中（被丢掉）：pending 落定时看到服务已就绪，当场重排出卡，不停在「等 RWKV」', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (FushiDatabase db, SrsDbStore store) = (await tester.runAsync(
      () => _storeWithReviewCards(2),
    ))!;
    addTearDown(() => tester.runAsync(db.close));
    final _FakeRwkvService rwkv = _FakeRwkvService(
      store: store,
      dir: Directory.systemTemp.createTempSync('srs_rwkv_page'),
    )..readyWhenAsked = true;
    store.rwkv = rwkv;
    addTearDown(() => tester.runAsync(rwkv.close));

    final (_, List<String> faces) = await pumpReview(tester, store, rwkv);
    await _settleUntil(tester, () => faces.isNotEmpty && !_pendingShown());

    expect(rwkv.ready, isTrue);
    expect(
      find.byKey(const ValueKey<String>('srs-review-rwkv-pending')),
      findsNothing,
      reason: '就绪事件已经来过，页面不能再等一个不会来的事件',
    );
    expect(faces, isNotEmpty, reason: 'RWKV 牌组的复习卡按 RWKV 的回忆率出了');
    expect(rwkv.scoringCalls, greaterThanOrEqualTo(2));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('就绪但打分失败：显示错误与「重试」（不是静默空页）；重试就绪后自动出卡', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (FushiDatabase db, SrsDbStore store) = (await tester.runAsync(
      () => _storeWithReviewCards(2),
    ))!;
    addTearDown(() => tester.runAsync(db.close));
    final _FakeRwkvService rwkv =
        _FakeRwkvService(
            store: store,
            dir: Directory.systemTemp.createTempSync('srs_rwkv_page'),
          )
          ..emit(const SrsRwkvStatus(SrsRwkvPhase.ready))
          ..failNextScoring = true;
    store.rwkv = rwkv;
    addTearDown(() => tester.runAsync(rwkv.close));

    final (_, List<String> faces) = await pumpReview(tester, store, rwkv);
    await _settleUntil(tester, _retryShown);

    expect(rwkv.status.phase, SrsRwkvPhase.failed);
    expect(
      find.byKey(const ValueKey<String>('srs-review-rwkv-pending')),
      findsOneWidget,
    );
    expect(find.textContaining('worker exited'), findsOneWidget);
    final Finder retry = find.byKey(
      const ValueKey<String>('srs-review-rwkv-retry'),
    );
    expect(retry, findsOneWidget);
    expect(faces, isEmpty);

    await tester.tap(retry);
    await _settleUntil(tester, () => faces.isNotEmpty && !_pendingShown());
    expect(
      find.byKey(const ValueKey<String>('srs-review-rwkv-pending')),
      findsNothing,
    );
    expect(faces, isNotEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('牌组列表 / 首页：等 RWKV 时到期一格显示「准备中」而不是 0；RWKV 就绪后列表自己重读成真实计数', (
    WidgetTester tester,
  ) async {
    final (FushiDatabase db, SrsDbStore store) = (await tester.runAsync(
      () => _storeWithReviewCards(2),
    ))!;
    addTearDown(() => tester.runAsync(db.close));
    final _FakeRwkvService rwkv = _FakeRwkvService(
      store: store,
      dir: Directory.systemTemp.createTempSync('srs_rwkv_list'),
    );
    store.rwkv = rwkv;
    addTearDown(() => tester.runAsync(rwkv.close));
    final AppModel hostApp = AppModel(testPlatformServices());
    await ensureMemoryPrefs(hostApp, tester: tester);
    final ProviderContainer container = ProviderContainer(
      overrides: <Override>[
        appProvider.overrideWith((Ref ref) => hostApp),
        srsStoreProvider.overrideWith((Ref ref) async => store),
        srsRwkvServiceProvider.overrideWith((Ref ref) async => rwkv),
      ],
    );
    addTearDown(container.dispose);
    // 只在 runAsync 里读：provider 的构建要真异步（库 / 内核），在假时钟的 zone 里起步会永远等不到。
    final SrsDeckListData pending = (await tester.runAsync<SrsDeckListData?>(
      () => container.read(srsDeckListProvider.future),
    ))!;
    final SrsDeckSummary root = pending.decks.singleWhere(
      (SrsDeckSummary d) => d.deck.id == store.defaultDeckId,
    );
    expect(root.reviewCount, 0);
    expect(root.rwkvPending, isTrue);
    expect(root.rwkvScheduled, isTrue);
    expect(pending.rwkvPending, isTrue);
    expect(pending.hasWorkToday, isFalse);
    expect(
      pending.firstRootWithWork?.deck.id,
      store.defaultDeckId,
      reason: '「开始复习」进复习页看准备进度，不当成今天已复习完',
    );
    expect(
      srsNavPeekCountsLabel(
        newCount: 0,
        learnCount: 0,
        reviewCount: 0,
        reviewPending: true,
      ),
      contains(t.srs_settings_rwkv_preparing_start),
    );

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
            textTheme: Typography.material2021().black,
            glass: FushiGlassMaterial.off,
            glassDesign: false,
          ),
          home: Scaffold(
            body: SrsCountTriple(
              newCount: root.newCount,
              learnCount: root.learnCount,
              reviewCount: root.reviewCount,
              reviewPending: root.rwkvPending,
            ),
          ),
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey<String>('srs-count-review-pending')),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(
        RegExp(
          '${RegExp.escape(t.srs_count_review)} '
          '\\(${RegExp.escape(t.srs_settings_rwkv_preparing_start)}\\)',
        ),
      ),
      findsOneWidget,
    );

    // RWKV 就绪不是 store 的写入（不推进 srsRevisionProvider）：列表自己等它、重读。
    await tester.runAsync(() => rwkv.start());
    final SrsDeckListData ready = (await tester.runAsync<SrsDeckListData?>(
      () => container.read(srsDeckListProvider.future),
    ))!;
    final SrsDeckSummary after = ready.decks.singleWhere(
      (SrsDeckSummary d) => d.deck.id == store.defaultDeckId,
    );
    expect(after.rwkvPending, isFalse);
    expect(after.reviewCount, 2);
    expect(ready.rwkvPending, isFalse);

    // 就绪后 RWKV 牌组的到期 = 今天结束前回忆率会降到目标线以下的卡，照常显示数字（不再显示「—」或历史日均），
    // 前面加「≈」标明是估计（应用内反馈 rfno6mZvve）。
    expect(after.rwkvScheduled, isTrue);
    expect(
      srsNavPeekCountsLabel(
        newCount: 0,
        learnCount: 0,
        reviewCount: after.reviewCount,
      ),
      '${t.srs_count_review} 2',
    );
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
            textTheme: Typography.material2021().black,
            glass: FushiGlassMaterial.off,
            glassDesign: false,
          ),
          home: Scaffold(
            body: SrsCountTriple(
              newCount: after.newCount,
              learnCount: after.learnCount,
              reviewCount: after.reviewCount,
              reviewPending: after.rwkvPending,
              reviewEstimated: after.rwkvScheduled,
            ),
          ),
        ),
      ),
    );
    expect(find.text('≈2'), findsOneWidget);
    expect(find.text('—'), findsNothing);
  });

  testWidgets(
    '启动竞态（BUG-5482）：库已交出、RWKV 服务还没挂上时列表显示「准备中」，不按 FSRS 到期日数；挂上就绪后自己重读',
    (WidgetTester tester) async {
      final (FushiDatabase db, SrsDbStore store) = (await tester.runAsync(
        () => _storeWithReviewCards(2),
      ))!;
      addTearDown(() => tester.runAsync(db.close));
      // 两张卡按存下的 FSRS-7 到期日都已到期：退回到期日排队的话列表会数出 2（重启后的 959 就是这么来的）。
      await tester.runAsync(() async {
        for (final SrsCardCacheRow c in await store.allCardRows()) {
          await store.setDueDay(c.id, 0);
        }
      });
      final SrsDeckSummary fsrsFallback = (await tester.runAsync(
        () => store.deckSummaries(),
      ))!.singleWhere((SrsDeckSummary d) => d.deck.id == store.defaultDeckId);
      expect(
        fsrsFallback.reviewCount,
        2,
        reason: '对照：没有 RWKV 运行时的宿主（离线工具）照旧按到期日排',
      );

      // app 的接线：库交出之前声明有 RWKV 运行时（srsStoreProvider），服务稍后才挂上。
      store.hostsRwkv = true;
      final _FakeRwkvService rwkv = _FakeRwkvService(
        store: store,
        dir: Directory.systemTemp.createTempSync('srs_rwkv_startup'),
      );
      addTearDown(() => tester.runAsync(rwkv.close));
      final Completer<void> attach = Completer<void>();
      final AppModel hostApp = AppModel(testPlatformServices());
      await ensureMemoryPrefs(hostApp, tester: tester);
      final ProviderContainer container = ProviderContainer(
        overrides: <Override>[
          appProvider.overrideWith((Ref ref) => hostApp),
          srsStoreProvider.overrideWith((Ref ref) async => store),
          srsRwkvServiceProvider.overrideWith((Ref ref) async {
            await attach.future;
            store.rwkv = rwkv;
            unawaited(rwkv.start());
            return rwkv;
          }),
        ],
      );
      addTearDown(container.dispose);
      // 只在 runAsync 里读：provider 的构建要真异步（库 / 内核），在假时钟的 zone 里起步会永远等不到。
      final SrsDeckListData early = (await tester.runAsync<SrsDeckListData?>(
        () => container.read(srsDeckListProvider.future),
      ))!;
      final SrsDeckSummary before = early.decks.singleWhere(
        (SrsDeckSummary d) => d.deck.id == store.defaultDeckId,
      );
      expect(store.rwkv, isNull, reason: '服务还没挂上');
      expect(before.reviewCount, 0, reason: '不按 FSRS-7 到期日数');
      expect(before.rwkvPending, isTrue);

      attach.complete();
      final SrsDeckSummary after = (await tester.runAsync<SrsDeckSummary>(
        () async {
          // RWKV 就绪不是 store 的写入（不推进修订号）：列表要自己等它、重读成 RWKV 的计数。
          late SrsDeckSummary root;
          await untilRealAsync(
            () async {
              final SrsDeckListData d = (await container.read(
                srsDeckListProvider.future,
              ))!;
              root = d.decks.singleWhere(
                (SrsDeckSummary x) => x.deck.id == store.defaultDeckId,
              );
              return !root.rwkvPending;
            },
            what: 'RWKV 挂上并就绪后列表离开「准备中」',
            interval: const Duration(milliseconds: 10),
          );
          return root;
        },
      ))!;
      expect(after.reviewCount, 2);
      expect(after.rwkvScheduled, isTrue);
    },
  );

  test('准备中：到期一格的文字跟「(准备中)」，到期 0 不写成「到期 0」', () {
    expect(
      srsNavPeekCountsLabel(
        newCount: 0,
        learnCount: 0,
        reviewCount: 4,
        reviewPending: true,
      ),
      '${t.srs_count_review} 4 (${t.srs_settings_rwkv_preparing_start})',
    );
    expect(
      srsNavPeekCountsLabel(
        newCount: 0,
        learnCount: 0,
        reviewCount: 0,
        reviewPending: true,
      ),
      '${t.srs_count_review} (${t.srs_settings_rwkv_preparing_start})',
    );
    expect(
      srsNavPeekCountsLabel(newCount: 0, learnCount: 0, reviewCount: 7),
      '${t.srs_count_review} 7',
    );
    expect(
      srsNavPeekCountsLabel(newCount: 0, learnCount: 0, reviewCount: 0),
      isNull,
    );
  });
}
