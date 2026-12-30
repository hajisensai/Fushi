// 待复习数的说明（应用内反馈 rfno6mZvve，拍板 b：只做说明，不改排程）：
// - RWKV 牌组的到期数标「估计」（数字前「≈」、提示、读屏），FSRS 牌组不标；
// - 被每日上限截断时写明符合多少张（内核同一次排队命令给的 [SrsDeckSummary.reviewEligible]，FSRS / RWKV 同一字段）；
// - 「复习完」页分清两种归零：上限用完 / 没答过的卡估计回忆率都高于目标；FSRS 照常做完时文案不变。
//
// 走真实路径：内存库 + 确定性假排程 + 真内核排队；只把 RWKV 服务换成固定分数的替身。

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/home_nav_peek.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deck_list_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi_engine/srs/srs_rwkv_models.dart';
import 'package:fushi_engine/srs/srs_rwkv_service.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/memory_prefs.dart';
import 'srs_test_support.dart';

/// 一直就绪、所有卡同一个回忆率的 RWKV 替身。
class _FixedRwkv extends SrsRwkvService {
  _FixedRwkv({required super.store, required Directory dir, required this.r})
    : super(
        models: SrsRwkvModels(dir: dir),
        snapshotDir: dir,
      );

  final double r;

  @override
  SrsRwkvStatus get status => const SrsRwkvStatus(SrsRwkvPhase.ready);

  @override
  Stream<SrsRwkvStatus> get statusChanges =>
      const Stream<SrsRwkvStatus>.empty();

  @override
  bool get ready => true;

  @override
  Future<void> start({bool force = false}) async {}

  @override
  Future<List<double>?> instantRetrievability(
    List<SrsRwkvCandidate> cards, {
    required int atMs,
  }) async => List<double>.filled(cards.length, r);

  @override
  Future<List<double>?> currentRetrievability(
    List<SrsRwkvCandidate> cards, {
    required int nowMs,
  }) async => List<double>.filled(cards.length, r);
}

/// 默认牌组里 3 张复习卡，全部过了存下的到期日、今天还没答过；每日复习上限 [limit]。[recall] 不为 null = RWKV
/// 牌组，三张卡的估计回忆率都是它；null = FSRS 牌组。
Future<(FushiDatabase, SrsDbStore)> _library({
  required int limit,
  double? recall,
}) async {
  final SrsTestClock clock = SrsTestClock();
  final (FushiDatabase db, SrsDbStore store) = await openSrsTestStore(
    clock: clock,
  );
  for (int i = 0; i < 3; i++) {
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
  clock.advance(const Duration(days: 400));
  await store.editFields(
    SrsEntityKind.deck,
    store.defaultDeckId,
    <String, Object?>{
      SrsFieldKeys.deckLimits: <String, Object?>{'new': 20, 'review': limit},
      SrsFieldKeys.deckRwkvQueue: <String, Object?>{
        'minReviews': 0,
        'repeatReviews': 0,
        'repeatSeconds': 0,
        'ignoreLimit': false,
      },
    },
  );
  if (recall != null) {
    store.rwkv = _FixedRwkv(
      store: store,
      dir: Directory.systemTemp.createTempSync('srs_estimate_note'),
      r: recall,
    );
  }
  return (db, store);
}

Future<SrsDeckSummary> _root(SrsDbStore store) async =>
    (await store.deckSummaries()).singleWhere(
      (SrsDeckSummary d) => d.deck.id == store.defaultDeckId,
    );

ThemeData _theme({required bool apple}) => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
  textTheme: Typography.material2021().black,
  glass: FushiGlassMaterial.off,
  glassDesign: apple,
);

Future<SrsDbStore> _open(
  WidgetTester tester, {
  required int limit,
  double? recall,
}) async {
  final (FushiDatabase db, SrsDbStore store) = (await tester.runAsync(
    () => _library(limit: limit, recall: recall),
  ))!;
  addTearDown(() => tester.runAsync(db.close));
  return store;
}

Future<void> _pump(
  WidgetTester tester,
  SrsDbStore store,
  Widget home, {
  required bool apple,
  required bool Function() until,
}) async {
  tester.view.physicalSize = const Size(1000, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final AppModel hostApp = SrsTestAppModel();
  await ensureMemoryPrefs(hostApp, tester: tester);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        appProvider.overrideWith((Ref ref) => hostApp),
        ...srsTestDonationOverrides,
        srsStoreProvider.overrideWith((Ref ref) async => store),
        // 不装真服务：它会把 store.rwkv 换掉。
        srsRwkvServiceProvider.overrideWith(
          (Ref ref) async => switch (store.rwkv) {
            final SrsRwkvService service => service,
            _ => null,
          },
        ),
        srsMediaStoreProvider.overrideWith(
          (Ref ref) async => null as SrsMediaStore?,
        ),
        srsCardFaceBuilderProvider.overrideWithValue(
          (BuildContext context, SrsCardFace face) =>
              SrsPlainCardFace(face: face),
        ),
      ],
      child: TranslationProvider(
        child: MaterialApp(
          theme: _theme(apple: apple),
          builder: (BuildContext context, Widget? child) =>
              FushiGlassScope(child: child!),
          home: home,
        ),
      ),
    ),
  );
  final Stopwatch clock = Stopwatch()..start();
  await srsSettle(tester, minRounds: 16);
  while (!until() && clock.elapsed < const Duration(seconds: 30)) {
    await srsSettle(tester, minRounds: 1);
  }
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  group('到期一格的口径', () {
    test('FSRS 不标估计；RWKV 标；准备中与按分钟显示时不标', () {
      const SrsReviewCell fsrs = SrsReviewCell(due: 12, eligible: 12);
      expect(fsrs.numbers, '12');
      expect(fsrs.tooltip, t.srs_count_review);
      expect(fsrs.semanticsLabel, '${t.srs_count_review} 12');
      expect(fsrs.note, isNull);

      const SrsReviewCell rwkv = SrsReviewCell(
        due: 12,
        eligible: 12,
        estimated: true,
      );
      expect(rwkv.numbers, '≈12');
      expect(rwkv.semanticsLabel, '到期 12（估计）');
      expect(rwkv.tooltip, contains(t.srs_count_review_estimated_tip));
      expect(rwkv.note, isNull);

      const SrsReviewCell pending = SrsReviewCell(
        due: 4,
        estimated: true,
        pending: true,
      );
      expect(pending.numbers, '4');
      const SrsReviewCell minutes = SrsReviewCell(
        due: 800,
        eligible: 800,
        estimated: true,
        minutesLeft: 7,
      );
      expect(minutes.numbers, t.srs_count_review_minutes_short(n: 7));
    });

    test('截断与两种归零', () {
      const SrsReviewCell capped = SrsReviewCell(due: 400, eligible: 1130);
      expect(capped.note, t.srs_review_capped_note(total: 1130, n: 400));
      expect(capped.tooltip, contains('1130'));
      expect(capped.semanticsLabel, contains('1130'));

      for (final bool estimated in <bool>[false, true]) {
        final SrsReviewCell used = SrsReviewCell(
          due: 0,
          eligible: 730,
          estimated: estimated,
        );
        expect(used.emptyReason, SrsReviewEmptyReason.limitReached);
        expect(used.note, t.srs_review_limit_reached_note(n: 730));
      }
      expect(
        const SrsReviewCell(due: 0, eligible: 0, estimated: true).emptyReason,
        SrsReviewEmptyReason.aboveTarget,
      );
      const SrsReviewCell fsrsDone = SrsReviewCell(due: 0, eligible: 0);
      expect(fsrsDone.emptyReason, isNull);
      expect(fsrsDone.emptyTitle('done'), 'done');
      expect(
        const SrsReviewCell(due: 0, estimated: true, pending: true).emptyReason,
        isNull,
      );
    });

    test('速览副行：RWKV 写明估计，FSRS 不写', () {
      expect(
        srsNavPeekCountsLabel(
          newCount: 0,
          learnCount: 0,
          reviewCount: 5,
          reviewEstimated: true,
        ),
        '到期 5（估计）',
      );
      expect(
        srsNavPeekCountsLabel(newCount: 0, learnCount: 0, reviewCount: 5),
        '到期 5',
      );
    });
  });

  test('内核同一次排队给出截断前的张数：FSRS 与 RWKV 同一字段', () async {
    for (final double? recall in <double?>[null, 0.1]) {
      final (FushiDatabase db, SrsDbStore store) = await _library(
        limit: 1,
        recall: recall,
      );
      final SrsDeckSummary row = await _root(store);
      expect(row.reviewCount, 1);
      expect(row.reviewEligible, 3);
      expect(row.rwkvScheduled, recall != null);
      final SrsDeckSummary study = (await store.studyState(
        store.defaultDeckId,
      ))!.summary;
      expect(study.reviewEligible, 3);
      await db.close();
    }
  });

  for (final bool apple in <bool>[false, true]) {
    final String ds = apple ? 'Apple' : 'MD3';

    for (final double? recall in <double?>[null, 0.1]) {
      final String kind = recall == null ? 'FSRS' : 'RWKV';
      testWidgets(
        '[$ds] 复习首页：$kind 牌组被上限截断时写明符合多少张，${recall == null ? '不' : ''}标估计',
        (WidgetTester tester) async {
          final SrsDbStore store = await _open(
            tester,
            limit: 1,
            recall: recall,
          );
          final Finder note = find.byKey(
            const ValueKey<String>('srs-home-today-review-note'),
          );
          await _pump(
            tester,
            store,
            const SrsDeckListPage(),
            apple: apple,
            until: () => note.evaluate().isNotEmpty,
          );
          expect(tester.takeException(), isNull);
          expect(
            tester.widget<Text>(note).data,
            t.srs_review_capped_note(total: 3, n: 1),
          );
          expect(
            // Fushi 首页把「≈」写成小字「约」（用户 2026-12-25 定稿）；Apple 仍是「≈」。
            apple
                ? find.textContaining('≈')
                : find.text(t.srs_home_count_approx),
            recall == null ? findsNothing : findsWidgets,
          );
          expect(
            find.textContaining('（估计）'),
            apple && recall != null ? findsWidgets : findsNothing,
          );
          await _unmount(tester);
        },
      );
    }

    testWidgets('[$ds] 「复习完」页：上限用完 / 都高于目标 / FSRS 照常做完三种文案', (
      WidgetTester tester,
    ) async {
      for (final ({int limit, double? recall, String title, String? note}) c
          in <({int limit, double? recall, String title, String? note})>[
            (
              limit: 0,
              recall: 0.1,
              title: t.srs_review_limit_reached_title,
              note: t.srs_review_limit_reached_note(n: 3),
            ),
            (
              limit: 0,
              recall: null,
              title: t.srs_review_limit_reached_title,
              note: t.srs_review_limit_reached_note(n: 3),
            ),
            (
              limit: 200,
              recall: 0.999,
              title: t.srs_review_above_target_title,
              note: t.srs_review_above_target_note,
            ),
          ]) {
        final SrsDbStore store = await _open(
          tester,
          limit: c.limit,
          recall: c.recall,
        );
        final Finder finished = find.byKey(
          const ValueKey<String>('srs-review-finished'),
        );
        await _pump(
          tester,
          store,
          SrsReviewPage(deckId: store.defaultDeckId, deckName: 'Default'),
          apple: apple,
          until: () => finished.evaluate().isNotEmpty,
        );
        expect(finished, findsOneWidget);
        expect(find.text(c.title), findsOneWidget);
        expect(find.text(c.note!), findsOneWidget);
        expect(find.text(t.srs_review_done), findsNothing);
        await _unmount(tester);
      }

      // FSRS 牌组真的没有到期卡：文案照旧。
      final SrsDbStore store = await _open(tester, limit: 200);
      await tester.runAsync(() async {
        for (final String id in await store.cardIdsInDecks(<String>{
          store.defaultDeckId,
        })) {
          await store.answer(id, 4);
        }
      });
      final Finder finished = find.byKey(
        const ValueKey<String>('srs-review-finished'),
      );
      await _pump(
        tester,
        store,
        SrsReviewPage(deckId: store.defaultDeckId, deckName: 'Default'),
        apple: apple,
        until: () => finished.evaluate().isNotEmpty,
      );
      expect(find.text(t.srs_review_done), findsOneWidget);
      expect(find.text(t.srs_review_above_target_title), findsNothing);
      expect(find.text(t.srs_review_limit_reached_title), findsNothing);
      await _unmount(tester);
    });
  }
}
