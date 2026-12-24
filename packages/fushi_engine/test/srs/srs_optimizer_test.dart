import 'dart:math';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_op_ledger.dart';
import 'package:fushi_engine/srs/srs_optimizer.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/srs/srs_storage.dart';

import 'support/srs_legacy_fixtures.dart';
import 'support/srs_test_storage.dart';

const String kProfile = '01928c3e-0000-7000-8000-0000000000aa';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('触发判定', () {
    SrsDeckView deck({int? baseAt, int? baseN, bool auto = true}) {
      final LegacyEditWriter w = LegacyEditWriter('w');
      SrsFieldEdit e(String k, Object? v) => w.create(
        profileUid: kProfile,
        entityKind: SrsEntityKind.deck,
        entityId: 'd',
        fieldKey: k,
        value: v,
        hlc: const Hlc(1, 0, 'w'),
        timeSource: SrsTimeSource.wall,
      );
      return srsMaterializeDecks(<SrsEntitySource>[
        SrsEntitySource.record(
          const SrsEntityRecord(
            id: 'd',
            profileUid: kProfile,
            kind: SrsEntityKind.deck,
            payload: <String, Object?>{},
          ),
          <SrsEditItem>[
            for (final SrsFieldEdit x in <SrsFieldEdit>[
              if (baseAt != null)
                e(SrsFieldKeys.deckOptimizeBaseline, <String, Object?>{
                  'at': baseAt,
                  'n': baseN,
                }),
              e(SrsFieldKeys.deckAutoOptimize, auto),
            ])
              SrsEditItem.of(x, null),
          ],
        ),
      ]).single;
    }

    test('门槛、增长比例、30 天、关闭开关、不认识的 rev', () {
      expect(
        srsShouldOptimize(
          owner: deck(),
          reviewCount: 399,
          nowMs: 0,
          knownAlgorithmRev: true,
        ),
        isFalse,
      );
      expect(
        srsShouldOptimize(
          owner: deck(),
          reviewCount: 400,
          nowMs: 0,
          knownAlgorithmRev: true,
        ),
        isTrue,
      );
      expect(
        srsShouldOptimize(
          owner: deck(baseAt: 0, baseN: 1000),
          reviewCount: 1100,
          nowMs: 1,
          knownAlgorithmRev: true,
        ),
        isFalse,
      );
      expect(
        srsShouldOptimize(
          owner: deck(baseAt: 0, baseN: 1000),
          reviewCount: 1200,
          nowMs: 1,
          knownAlgorithmRev: true,
        ),
        isTrue,
      );
      expect(
        srsShouldOptimize(
          owner: deck(baseAt: 0, baseN: 1000),
          reviewCount: 1000,
          nowMs: kSrsOptimizeIntervalMs,
          knownAlgorithmRev: true,
        ),
        isTrue,
      );
      expect(
        srsShouldOptimize(
          owner: deck(auto: false),
          reviewCount: 5000,
          nowMs: 0,
          knownAlgorithmRev: true,
        ),
        isFalse,
      );
      expect(
        srsShouldOptimize(
          owner: deck(),
          reviewCount: 5000,
          nowMs: 0,
          knownAlgorithmRev: false,
        ),
        isFalse,
      );
    });
  });

  final FfiFsrsEngine engine = FfiFsrsEngine.create();
  group('真实 FFI：准备 → 优化 → 写回', () {
    test('合成复习历史上跑出参数并以机器产出写回', () async {
      int t = DateTime.utc(2026, 1, 1, 12).millisecondsSinceEpoch;
      final SrsStorage srsStorage = await openTestSrsStorage();
      final SrsDbStore store = await SrsDbStore.open(
        core: srsStorage.core,
        profileUid: kProfile,
        deviceId: 'dev',
        engine: engine,
        trustedClock: SrsTrustedClock(
          wallClockMs: () => t,
          bootClockMs: () => t,
        ),
      );
      const int cardCount = 150;
      const int days = 60;
      final Random r = Random(7);
      final List<String> cards = <String>[];
      for (int i = 0; i < cardCount; i++) {
        final String noteId = await store.createNote(
          noteTypeId: store.lapisNoteTypeId,
          fieldsById: <String, String>{
            srsLapisFieldId(kProfile, 'Expression'): 'w$i',
          },
        );
        cards.add((await store.cardsOfNote(noteId)).single.id);
      }
      final Hlc Function(int) tick = legacyTicker('history');
      // 保留首尾两天的逐卡评分。中间的合成历史用实际预览生成，按日批量导入。
      // 一个批次内每张卡至多一次评分，下一天预览前必须提交当天的所有日志。
      for (int day = 0; day < days; day++) {
        t += 86400000;
        // 每条笔记只有一张卡，同一天的评分不会改变其他卡的到期状态。
        // 按原建卡顺序评分，不能让查询返回顺序改变随机数与卡片的对应。
        final SrsDayContext context = await store.dayContext();
        final int today = context.dayIndexOf(t);
        final List<SrsEventDraft> history = <SrsEventDraft>[];
        final Map<String, SrsCardCacheRow> rows = <String, SrsCardCacheRow>{
          for (final SrsCardCacheRow row in await store.cardRows(cards))
            row.id: row,
        };
        for (final String c in cards) {
          final SrsCardCacheRow row = rows[c]!;
          final bool due =
              row.queue == SrsQueue.newCard.wire ||
              (row.queue == SrsQueue.review.wire &&
                  (row.dueDay ?? 0) <= today) ||
              (row.dueAt ?? 0) <= t;
          if (!due) continue;
          final rating = r.nextInt(10) == 0 ? 1 : 3;
          if (day == 0 || day == days - 1) {
            await store.answer(c, rating);
          } else {
            final SrsAnswerPreview preview = await store.preview(c);
            final SrsReviewLog log = SrsReviewLog(
              id: uuidV7(nowMs: preview.nowMs),
              profileUid: kProfile,
              cardId: c,
              kind: SrsLogKind.review,
              rating: rating,
              hlc: tick(preview.nowMs),
              occurredAt: preview.nowMs,
              timeSource: preview.timeSource,
              origin: SrsLogOrigin.fushi,
              reviewType: SrsReviewType.ofQueue(SrsQueue.parse(row.queue)),
              algorithm: preview.algorithm.wire,
              paramsHash: srsParamsHash(preview.algorithm, preview.params),
              utcOffsetMin: context.utcOffsetMin,
              dayRolloverHour: context.rolloverHour,
              result: preview.plan[rating],
            );
            history.add(SrsReadyDraft(SrsLogEvent(log)));
          }
        }
        if (history.isNotEmpty) await store.importDrafts(history);
      }
      final SrsOptimizationInput? input = await srsPrepareOptimization(
        store,
        store.defaultDeckId,
      );
      expect(input, isNotNull);
      expect(input!.reviewCount, greaterThan(kSrsOptimizeMinItems));
      // 保住原始训练规模，漏一天评分或部分导入也要失败。
      addTearDown(input.dispose);
      expect(input.items.cardCount, cardCount);
      expect(input.items.reviewCount, cardCount * days);
      expect(input.reviewCount, cardCount * (days - 1));
      // 不要校准条目列就没有；要了就与条目一一对应。
      expect(input.items.sampleCount, 0);
      final SrsOptimizationResult res = srsRunOptimization(engine, input);
      // 拷回 Dart 再送进去（测试替身那条路）得到同一组参数。
      expect(
        engine.computeParameters(
          algorithm: input.algorithm,
          items: input.items.packed(),
        ),
        res.params,
      );
      // 选取途中取消：不给训练集，之后照常可用。
      final NativeSrsOptimizerControl control = NativeSrsOptimizerControl()
        ..cancel();
      addTearDown(control.dispose);
      await expectLater(
        srsPrepareOptimization(store, store.defaultDeckId, control: control),
        throwsA(
          isA<SrsFsrsException>().having(
            (SrsFsrsException e) => e.isCancelled,
            'isCancelled',
            isTrue,
          ),
        ),
      );
      expect(res.params, hasLength(SrsAlgorithm.fsrs7.paramCount));
      await srsApplyOptimization(store, res, fsrsRev: engine.fsrsRev);
      final SrsDeckView deck = (await store.deckTree())[store.defaultDeckId]!;
      expect(deck.optimizeBaselineCount, input.reviewCount);
      if (res.adopted) {
        expect(deck.fsrs7!.params, res.params);
        expect(
          deck.edits[SrsFieldKeys.deckFsrs7Params]!.winner!.machine,
          isTrue,
        );
      }
      // 恢复默认参数：基线取此刻的条数，只问一次、交回来的只有句柄。
      SrsOpLedger.reset();
      await store.resetDeckParams(store.defaultDeckId);
      final SrsDeckView reset = (await store.deckTree())[store.defaultDeckId]!;
      expect(reset.fsrs7?.params, isNull);
      expect(reset.optimizeBaselineCount, input.reviewCount);
      final ({int count, int totalUs, int maxUs, int bytes}) stat =
          SrsOpLedger.debugWindow()['core:training_set']!;
      expect((stat.count, stat.bytes), (1, 0));
    }, timeout: const Timeout(Duration(minutes: 5)));
  });
}
