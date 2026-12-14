// SrsDbStore.deckSummariesAt：按某一刻（桌面小组件预排的「明天开始时」）排队算的牌组汇总，与那一刻打开牌组列表
// 看到的数相同：
// - 那天还没学过：新卡额度重新放出，复习上限从头算；
// - 今天没做完、那天仍到期的积压照样算进到期数，再套那天的复习上限；
// - 学习卡按内核的提前窗口进入计数（Dart 的副本 kSrsLearnAhead 与内核一致）。
import 'package:fushi_core/fushi_core.dart' show SrsCardCacheRow;
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart' show openTestStore;

const String _uid = '01928c3e-0000-7000-8000-00000000d5a7';

void main() {
  late int clock;
  late SrsDbStore store;
  late String deck;
  int seq = 0;

  setUp(() async {
    // UTC 中午（离 4 点日界远）。
    clock = DateTime.utc(2026, 11, 3, 12).millisecondsSinceEpoch;
    store = await openTestStore(
      profileUid: _uid,
      deviceId: 'dev',
      now: () => clock,
      localOffsetMin: () => 0,
    );
    deck = await store.ensureDeckPath('Limits');
    // 答「重来」要留在学习队列：写上学习步（缺省的 RWKV 牌组不用步长）。
    await store.editFields(SrsEntityKind.deck, deck, <String, Object?>{
      SrsFieldKeys.deckSteps: <String, Object?>{
        'learn': <double>[1, 10],
        'relearn': <double>[10],
      },
    });
  });

  Future<void> limits({required int newPerDay, required int reviews}) =>
      store.editField(
        SrsEntityKind.deck,
        deck,
        SrsFieldKeys.deckLimits,
        <String, Object?>{'new': newPerDay, 'review': reviews},
      );

  Future<List<String>> addNew(int n) async {
    final List<String> out = <String>[];
    for (int i = 0; i < n; i++) {
      final String note = await store.createNote(
        noteTypeId: store.lapisNoteTypeId,
        fieldsById: <String, String>{
          srsLapisFieldId(_uid, 'Expression'): 'w${seq++}',
        },
        deckId: deck,
      );
      out.add((await store.cardsOfNote(note)).single.id);
    }
    return out;
  }

  Future<SrsDeckSummary> row(Future<List<SrsDeckSummary>> all) async =>
      (await all).singleWhere((SrsDeckSummary d) => d.deck.id == deck);

  test('明天开始时：复习上限从头算并截断到期数，新卡额度重新放出，积压照算', () async {
    await limits(newPerDay: 2, reviews: 3);
    final SrsDayContext day = await store.dayContext();
    final int today = day.dayIndexOf(clock);
    final int tomorrowStart = day.dayStartMs(today + 1);

    final List<String> due = await addNew(5);
    final List<String> backlog = await addNew(1);
    final List<String> fresh = await addNew(6);
    await store.setDueDays(<String, int>{
      for (final String id in due) id: today + 1,
      backlog.single: today - 1,
    });
    // 今天学掉两张新卡（答「重来」留在学习队列）：今天的新卡额度用完。
    await store.answer(fresh[0], 1);
    await store.answer(fresh[1], 1);

    final SrsDeckSummary now = await row(store.deckSummaries());
    expect(now.newCount, 0, reason: '今天的新卡额度已用完');
    expect(now.learnCount, 2);
    expect(now.reviewCount, 1, reason: '只有积压那张今天到期');

    final SrsDeckSummary next = await row(store.deckSummariesAt(tomorrowStart));
    expect(next.newCount, 2, reason: '明天新卡额度重新放出（还剩 4 张新卡）');
    expect(next.learnCount, 2);
    expect(next.reviewCount, 3, reason: '5 张明天到期 + 1 张积压，截到复习上限 3');

    // 放宽上限：积压与明天到期的都在。
    await limits(newPerDay: 2, reviews: 10);
    final SrsDeckSummary wide = await row(store.deckSummariesAt(tomorrowStart));
    expect(wide.reviewCount, 6);
    // 此刻的计数不受影响。
    expect((await row(store.deckSummaries())).newCount, 0);
  });

  test('学习卡在到期前 kSrsLearnAhead 进入计数（与内核的提前窗口一致）', () async {
    final String card = (await addNew(1)).single;
    await store.answer(card, 1);
    final SrsCardCacheRow learning = (await store.cardRow(card))!;
    expect(learning.queue, isIn(<String>['learning', 'relearning']));
    final int dueAt = learning.dueAt!;
    // 一小时后它早已到期；把「此刻」挪回进入窗口的前后看。
    clock += const Duration(hours: 1).inMilliseconds;
    final int enters = dueAt - kSrsLearnAhead.inMilliseconds;
    expect((await row(store.deckSummariesAt(enters))).learnCount, 1);
    expect((await row(store.deckSummariesAt(enters - 1))).learnCount, 0);
    expect((await row(store.deckSummaries())).learnCount, 1);
  });
}
