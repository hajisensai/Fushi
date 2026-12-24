// tests-for-changes: fushi/lib/src/srs/**
// 复习库按类别叫醒界面数据源（SrsStoreChangeFeed，srs_providers.dart）：真实 SrsDbStore（真内核）接上去，钉两头——
// - 变化之后仍能刷新：评分让计数 / 统计重读并给出新值，加笔记让全部重读，冲突角标随内容变；
// - 不该重读的不重读：查一次词（只落查词日志）一个都不重读，评分不叫醒只看内容的角标。
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/home_srs_panel.dart';
import 'package:fushi/src/srs/srs_due_eta.dart';
import 'package:fushi/src/srs/srs_home_stats.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_engine/srs/srs_builtin.dart' show srsLapisFieldId;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart';

import 'srs_test_support.dart';

/// 数每个数据源重读了几次（重读 = 又进入载入中）。
class _Rereads extends ProviderObserver {
  _Rereads(this.names);

  final Map<ProviderBase<Object?>, String> names;
  final Set<String> seen = <String>{};

  @override
  void didUpdateProvider(
    ProviderBase<Object?> provider,
    Object? previousValue,
    Object? newValue,
    ProviderContainer container,
  ) {
    final String? name = names[provider];
    if (name != null && newValue is AsyncValue && newValue.isLoading) {
      seen.add(name);
    }
  }
}

void main() {
  test('查词不重读任何复习列表；评分、加笔记、收起牌组只重读依赖它们的，且读到新值', () async {
    final SrsTestClock clock = SrsTestClock();
    final (FushiDatabase db, SrsDbStore store) = await openSrsTestStore(
      clock: clock,
      engine: FfiFsrsEngine.create(),
    );
    addTearDown(db.close);
    Future<String> add(String word) async {
      final String note = await store.createNote(
        noteTypeId: store.lapisNoteTypeId,
        fieldsById: <String, String>{
          srsLapisFieldId(store.profileUid, 'Expression'): word,
        },
      );
      return (await store.cardsOfNote(note)).first.id;
    }

    final String card = await add('猫');
    final Map<FutureProvider<Object?>, String> sources =
        <FutureProvider<Object?>, String>{
          srsDeckListProvider: '牌组列表',
          srsHomeStatsProvider: '首页统计',
          srsTodayReviewSummaryProvider: '今日已复习',
          srsDueCostProvider: '每卡用时',
          srsConflictCountProvider: '冲突角标',
          srsLimitUnitLegacyCountProvider: '上限单位提醒',
          srsCollectionBindingProvider: '绑定状态',
        };
    final _Rereads rereads = _Rereads(sources);
    final ProviderContainer c = ProviderContainer(
      overrides: <Override>[
        srsStoreProvider.overrideWith((Ref ref) async => store),
      ],
      observers: <ProviderObserver>[rereads],
    );
    addTearDown(c.dispose);
    for (final FutureProvider<Object?> p in sources.keys) {
      c.listen<AsyncValue<Object?>>(p, (_, _) {});
    }

    Future<void> settle() async {
      await Future<void>.delayed(Duration.zero);
      for (final FutureProvider<Object?> p in sources.keys) {
        await c.read(p.future);
      }
    }

    /// 跑 [body]，返回它让哪几个数据源重读了。
    Future<Set<String>> reread(Future<Object?> Function() body) async {
      await settle();
      rereads.seen.clear();
      await body();
      await settle();
      return rereads.seen.toSet();
    }

    int total() => c
        .read(srsDeckListProvider)
        .requireValue!
        .decks
        .where((SrsDeckSummary d) => d.deck.id == store.defaultDeckId)
        .single
        .totalCards;

    await settle();
    expect(c.read(srsTodayReviewSummaryProvider).requireValue!.count, 0);
    final int cards = total();

    expect(
      await reread(
        () => store.recordLookup(
          SrsLookupEvent(
            id: '0193a1b2-0000-7000-8000-00000000f001',
            atMs: clock.nowMs,
            headword: '犬',
            reading: '',
            keySource: SrsLookupKeySource.values.first,
            source: SrsLookupSource.values.first,
          ),
        ),
      ),
      isEmpty,
      reason: '查词只落查词日志，这些列表读的东西一样没变',
    );

    const Set<String> counts = <String>{'牌组列表', '首页统计', '今日已复习', '每卡用时'};
    expect(await reread(() => store.answer(card, 3)), counts);
    expect(c.read(srsTodayReviewSummaryProvider).requireValue!.count, 1);

    expect(
      await reread(() => store.setDeckCollapsed(store.defaultDeckId, true)),
      <String>{'牌组列表'},
      reason: '收起是界面状态：牌组树的读者要看，统计不变',
    );
    expect(
      c
          .read(srsDeckListProvider)
          .requireValue!
          .decks
          .singleWhere((SrsDeckSummary d) => d.deck.id == store.defaultDeckId)
          .deck
          .collapsed,
      isTrue,
    );

    expect(await reread(() => add('犬')), sources.values.toSet());
    expect(total(), cards + 1);
  });
}
