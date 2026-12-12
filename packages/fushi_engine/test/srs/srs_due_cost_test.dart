// 「做完还要多久」的每卡用时 [SrsDbStore.dueCost]（内核读 `due_cost`，取样与估算见 native/fushi_fsrs/src/store/due_cost.rs）：
// - 取样看最近 10 个有作答的 SRS 日：停了一阵子再回来不丢历史（日数的截断在内核单测 due_cost.rs 里）；
// - 用时按单次 60 秒封顶（与统计页同口径）；
// - 没有作答时三个数都是先验（每次 20 秒、学习步通过率 85%、复习通过率 90%），样本少时向先验收缩；
// - 每个顶层牌组一份（子牌组的作答算进顶层牌组）：慢牌组与快牌组分开，没有作答的顶层牌组用整体那份；
// - 计数 × 每卡用时 = 做完的期望用时（按顶层牌组各乘各的）；远程线格式往返不丢字段。
import 'dart:convert';

import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsEntityKind, SrsFieldKeys;
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart' show openTestStore;

const String _uid = '01928c3e-0000-7000-8000-00000000d4c2';

void main() {
  test('停了 11 天再回来仍用以前的作答；样本少时向先验收缩，单次用时封顶 60 秒', () async {
    // 本地中午（离日界 4 点远），每次取时钟前进 1 秒。
    int clock = DateTime(2026, 11, 3, 12).millisecondsSinceEpoch;
    final SrsDbStore store = await openTestStore(
      profileUid: _uid,
      deviceId: 'dev',
      now: () => clock += 1000,
    );
    final List<String> cards = <String>[];
    for (final String w in <String>['食べる', '飲む', '走る']) {
      final String note = await store.createNote(
        noteTypeId: store.lapisNoteTypeId,
        fieldsById: <String, String>{
          srsLapisFieldId(_uid, 'Expression'): w,
          srsLapisFieldId(_uid, 'MainDefinition'): 'm',
        },
      );
      cards.add((await store.cardsOfNote(note)).first.id);
    }
    // 没有作答：全是先验——新卡 20 秒 + 1 次学习步 20 秒；在学的卡 20 秒 ÷ 0.85；复习 20 秒 + 10% × 20 秒。
    expect(
      await store.dueCost(),
      const SrsDueCosts(
        all: SrsDueCost(
          newMs: 40000,
          learnMs: 23529,
          reviewMs: 22000,
          samples: 0,
        ),
      ),
    );

    // 11 天前的一次（之后没学过：仍在最近 10 个有作答的日子里）。
    await store.answer(cards[0], 3, durationMs: 30000);
    clock += const Duration(days: 11).inMilliseconds;

    await store.answer(cards[1], 3, durationMs: 10000);
    // 走神 10 分钟：按 60 秒算。
    await store.answer(cards[2], 3, durationMs: 600000);

    final SrsDueCosts costs = await store.dueCost();
    final SrsDueCost cost = costs.all;
    expect(cost.samples, 3);
    // 三张卡都在默认牌组里：它有自己的一份（同样 3 条作答）。
    expect(costs.roots.keys, <String>[store.defaultDeckId]);
    expect(costs.of(store.defaultDeckId).samples, 3);
    // 新卡：(30 + 10 + 60 + 先验 10 × 20) / 13 ≈ 23.08 秒，加学习步 (0 + 10) / (3 + 10) 次 × 20 秒 ≈ 15.38 秒。
    expect(cost.newMs, 38462);
    expect(cost.learnMs, 23529);
    expect(cost.reviewMs, 22000);
    expect(
      cost.etaFor(newCount: 2, learnCount: 1, reviewCount: 3),
      const Duration(milliseconds: 2 * 38462 + 23529 + 3 * 22000),
    );
  });

  test('计数为负按 0', () {
    const SrsDueCost c = SrsDueCost(
      newMs: 1000,
      learnMs: 2000,
      reviewMs: 3000,
      samples: 9,
    );
    expect(
      c.etaFor(newCount: -4, learnCount: 1, reviewCount: 0),
      const Duration(milliseconds: 2000),
    );
  });

  test('每个顶层牌组一份：慢牌组与快牌组分开，子牌组算进顶层，没有作答的用整体', () async {
    int clock = DateTime(2026, 11, 3, 12).millisecondsSinceEpoch;
    final SrsDbStore store = await openTestStore(
      profileUid: _uid,
      deviceId: 'dev',
      now: () => clock += 1000,
    );
    final String kanji = await store.ensureDeckPath('Kanji');
    final String kanjiN1 = await store.ensureDeckPath('Kanji::N1');
    final String vocab = await store.ensureDeckPath('Vocab');
    final String idle = await store.ensureDeckPath('Idle');
    // 新卡上限放宽：今天学了 20 张之后各牌组仍有待学的新卡。
    for (final String d in <String>[kanji, vocab]) {
      await store.editField(
        SrsEntityKind.deck,
        d,
        SrsFieldKeys.deckLimits,
        <String, Object?>{'new': 100, 'review': 200},
      );
    }
    int seq = 0;
    Future<String> card(String deck) async {
      final String note = await store.createNote(
        noteTypeId: store.lapisNoteTypeId,
        fieldsById: <String, String>{
          srsLapisFieldId(_uid, 'Expression'): 'w${seq++}',
        },
        deckId: deck,
      );
      return (await store.cardsOfNote(note)).single.id;
    }

    // 汉字（含子牌组）每张 50 秒，词汇每张 5 秒，各 20 张新卡。
    for (int i = 0; i < 10; i++) {
      await store.answer(await card(kanji), 3, durationMs: 50000);
      await store.answer(await card(kanjiN1), 3, durationMs: 50000);
    }
    for (int i = 0; i < 20; i++) {
      await store.answer(await card(vocab), 3, durationMs: 5000);
    }
    // 没作答过的牌组里待学的新卡。
    for (final String d in <String>[kanji, vocab, idle]) {
      await card(d);
    }

    final SrsDueCosts costs = await store.dueCost();
    expect(costs.all.samples, 40);
    expect(costs.roots.keys.toSet(), <String>{kanji, vocab});
    expect(costs.of(kanji).samples, 20, reason: '子牌组的作答算进顶层牌组');
    expect(costs.of(vocab).samples, 20);
    expect(costs.of(idle), costs.all, reason: '没有作答的顶层牌组用整体那份');
    // 新卡：汉字 (20 × 50 + 10 × 整体) / 30 秒，词汇 (20 × 5 + 10 × 整体) / 30 秒，整体在两者之间。
    expect(costs.of(kanji).newMs, greaterThan(costs.all.newMs));
    expect(costs.of(vocab).newMs, lessThan(costs.all.newMs));
    expect(costs.of(kanji).newMs, greaterThan(2 * costs.of(vocab).newMs));

    // 牌组列表的行：只按顶层行算（子牌组的行不重复算），各乘各的。
    final List<SrsDeckSummary> decks = await store.deckSummaries();
    final Map<String, SrsDeckSummary> byId = <String, SrsDeckSummary>{
      for (final SrsDeckSummary d in decks) d.deck.id: d,
    };
    expect(byId[kanji]!.newCount, 1);
    Duration rootEta(String id) => costs
        .of(id)
        .etaFor(
          newCount: byId[id]!.newCount,
          learnCount: byId[id]!.learnCount,
          reviewCount: byId[id]!.reviewCount,
        );
    expect(
      costs.etaFor(decks),
      rootEta(kanji) + rootEta(vocab) + rootEta(idle),
    );
  });

  test('远程线格式往返不丢字段', () {
    const SrsDueCosts c = SrsDueCosts(
      all: SrsDueCost(
        newMs: 36000,
        learnMs: 18000,
        reviewMs: 11500,
        samples: 8,
      ),
      roots: <String, SrsDueCost>{
        'deck-a': SrsDueCost(
          newMs: 50000,
          learnMs: 21000,
          reviewMs: 15000,
          samples: 5,
        ),
      },
    );
    final Object? json = jsonDecode(jsonEncode(SrsRemoteWire.dueCost(c)));
    expect(SrsRemoteWire.dueCostFrom(json), c);
    expect(SrsDueCosts.fromJson(c.toJson()), c);
  });
}
