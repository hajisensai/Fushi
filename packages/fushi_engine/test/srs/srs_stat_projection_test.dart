// 有效复习投影（srs.db 的 srs_stat_reviews）的真实库契约（BUG-3772）：
// - 增量维护的结果 = 整份重建的结果 = 参考实现（全部日志按卡分组、前身卡日志并到继承卡、每组选取后分类）；
// - undo / 再答 / 导入 revlog 都随卡片缓存重算；保留原始时刻，日界换了读时重分桶；
// - 更改笔记类型后旧卡的复习归到新卡；对端并发复习旧卡按合并历史分类；新设备首次同步得出同样的行；
// - 笔记彻底清除（v2 Purge）后复习照样计入，重建也不丢；
// - 统计读取路径不再读复习日志原文。
// 新代：投影只经公开读命令看（统计页的读取 [statsRowsOf]），参考实现的日志 / 服务器时刻取自导出（`read events`）与
// `server_times` 读命令。协议 3 的「缓存修订号 1 / 2 的存量库打开时补齐投影」两条已删：新代没有本机状态行的
// `cacheRev`（派生层是真相的纯函数，配置随 `cache_config_set` 进内核，协议 3 的旧库只经换代迁移整份重建），
// 对应的保证由「投影行被删光后整份重建复原、且 = 增量 = 参考实现」覆盖（[expectRebuildRestores]：先经原始通道
// 删掉派生表 `stats` 的行再 [SrsDbStore.rebuildCaches]，只比重建前后同值测不出重建坏掉）。
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_engine/srs/srs_purge.dart';
import 'package:fushi_engine/srs/srs_stats.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart' show FakeFsrsEngine, openTestStore;
import 'support/srs_bulk_fixture.dart' show importBench;
import 'support/srs_stats_rows.dart';
import 'support/srs_test_storage.dart';
import 'support/srs_sync2_peers.dart';
import 'support/srs_query_counter.dart';

const String _uid = '01928c3e-0000-7000-8000-00000000a682';

/// 记下每条 SELECT 的 SQL（判「读取路径碰没碰日志表」）。
const int _dayMs = 86400000;
const int _hourMs = 3600000;

/// 「成熟」的间隔下限（内核 history.rs 同名常量）。
const int _matureIntervalDays = 21;

/// 投影的公开读出（统计页读取，固定 JST 4 点翻日）：每条有效复习一行 `r ...`、每次成熟变化一行 `m ...`，排序后可比。
/// 新代不再直接看投影表。
Future<List<String>> projectionRows(SrsDbStore s) =>
    fromLoader(s, const SrsDayContext(rolloverHour: 4, utcOffsetMin: 540));

/// [projectionRows] 里的复习行数（一条有效复习一行）。
Future<int> projectedReviews(SrsDbStore s) async =>
    (await projectionRows(s)).where((String r) => r.startsWith('r ')).length;

/// 统计页读到的复习记录 + 成熟变化（排序后逐条比较）。
Future<List<String>> fromLoader(SrsDbStore s, SrsDayContext day) async {
  final StatsRows d = await statsRowsOf(s, day: day);
  return <String>[...d.reviews.map(_review), ...d.maturity.map(_maturity)]
    ..sort();
}

/// 参考实现：删除前的 Dart 旧算法语义（BUG-3772 之前的 `srsStatsFromHistory` 逐条照抄）。
///
/// - 全部日志（落库原文 + 本机记下的服务器时刻）按卡分组；
/// - 归属：卡自己可见 → 自己；否则 [SrsDbStore.historyOwnerIndex]（继承它历史的可见卡，id 最小）；
/// - **新规则**（旧实现没有）：都不可见（笔记已删）时归它的后代里没有后代者（链尾）中 id 最小的；
///   没有后代 → 归自己。旧实现在「换类型后又删笔记」时把旧卡日志留在旧卡名下单独重放，这里有意按新规则写，
///   与 `SrsDbStore._refreshStatProjection` 同；后代按链接表（[SrsDbStore.successorIndex]）传递求；
/// - 每个归属组的日志合成一份 [SrsCardHistory] 选取有效日志，按合并历史分类；记录的卡 = 归属卡。
Future<List<String>> fromReference(SrsDbStore s, SrsDayContext day) async {
  final Map<String, List<SrsReviewLog>> byCard = <String, List<SrsReviewLog>>{};
  for (final SrsEvent e in await s.exportAll()) {
    if (e case SrsLogEvent(:final SrsReviewLog log)) {
      (byCard[log.cardId] ??= <SrsReviewLog>[]).add(log);
    }
  }
  final SrsColumns st = await s.readTable(
    'server_times',
    const <String, Object?>{},
  );
  final Map<String, int> serverTimes = <String, int>{
    for (int i = 0; i < st.strings('id').length; i++)
      st.strings('id')[i]: st.ints('st')[i],
  };
  final Set<String> visible = <String>{
    for (final SrsCardCacheRow c in await s.allCardRows())
      if (!c.hidden) c.id,
  };
  final Map<String, String> inherited = await s.historyOwnerIndex();
  final Map<String, List<String>> succ = await s.successorIndex();

  Set<String> descendantsOf(String c) {
    final Set<String> out = <String>{};
    final List<String> queue = <String>[...?succ[c]];
    while (queue.isNotEmpty) {
      final String x = queue.removeLast();
      if (x == c || !out.add(x)) continue;
      queue.addAll(succ[x] ?? const <String>[]);
    }
    return out;
  }

  String ownerOf(String c) {
    if (visible.contains(c)) return c;
    final String? heir = inherited[c];
    if (heir != null) return heir;
    final Set<String> d = descendantsOf(c);
    if (d.isEmpty) return c;
    final List<String> tails = <String>[
      for (final String x in d)
        if (succ[x]?.isEmpty ?? true) x,
    ]..sort();
    return tails.isNotEmpty ? tails.first : (d.toList()..sort()).first;
  }

  final Map<String, List<SrsReviewLog>> groups = <String, List<SrsReviewLog>>{};
  for (final MapEntry<String, List<SrsReviewLog>> e in byCard.entries) {
    (groups[ownerOf(e.key)] ??= <SrsReviewLog>[]).addAll(e.value);
  }
  final List<String> out = <String>[];
  for (final MapEntry<String, List<SrsReviewLog>> g in groups.entries) {
    final SrsCardHistory h = SrsCardHistory(
      g.value,
      serverTimeOf: (String id) => serverTimes[id],
    );
    final ({List<StatReviewRow> reviews, List<StatMaturityRow> maturity}) one =
        _classify(g.key, h, day);
    out.addAll(one.reviews.map(_review));
    out.addAll(one.maturity.map(_maturity));
  }
  return out..sort();
}

/// 旧 `srsStatsFromHistory`（c82c1eb7a9 之前的 lib/srs/srs_stats.dart）照抄，记录的卡换成归属卡 [owner]。
({List<StatReviewRow> reviews, List<StatMaturityRow> maturity}) _classify(
  String owner,
  SrsCardHistory history,
  SrsDayContext day,
) {
  final List<StatReviewRow> reviews = <StatReviewRow>[];
  final List<StatMaturityRow> maturity = <StatMaturityRow>[];
  SrsScheduleResult prev = SrsScheduleResult.initial;
  bool prevMature = false;
  for (final SrsReviewLog l in history.effective) {
    final int dayIndex = day.dayIndexOf(l.occurredAt);
    final int? rating = l.rating;
    if (l.kind == SrsLogKind.review &&
        rating != null &&
        rating >= 1 &&
        rating <= 4) {
      final SrsStatReviewKind? kind = switch (l.reviewType) {
        SrsReviewType.learn =>
          prev.queue == SrsQueue.newCard
              ? SrsStatReviewKind.newCard
              : SrsStatReviewKind.learn,
        SrsReviewType.review =>
          prev.scheduledDays >= _matureIntervalDays
              ? SrsStatReviewKind.mature
              : SrsStatReviewKind.young,
        SrsReviewType.relearn => SrsStatReviewKind.relearn,
        SrsReviewType.filtered => SrsStatReviewKind.filtered,
        _ => null,
      };
      if (kind != null) {
        final int offsetMs = l.utcOffsetMin * 60000;
        reviews.add(
          StatReviewRow(
            cardId: owner,
            at: l.occurredAt,
            day: dayIndex,
            hour: ((l.occurredAt + offsetMs) % _dayMs) ~/ _hourMs,
            rating: rating,
            kind: kind,
            // 日志存真实用时，投影按计入口径（Fushi 记的单次封顶 60 秒）。
            durationMs: srsCountedAnswerMs(l),
            early:
                l.algorithm != SrsAlgorithm.rwkv.wire &&
                l.reviewType == SrsReviewType.review &&
                prev.queue == SrsQueue.review &&
                prev.dueDay != null &&
                prev.dueDay! > dayIndex,
          ),
        );
      }
    }
    final SrsScheduleResult? res = l.result;
    if (res == null) continue;
    final bool mature =
        res.queue == SrsQueue.review &&
        res.scheduledDays >= _matureIntervalDays;
    if (mature != prevMature) {
      maturity.add(StatMaturityRow(owner, dayIndex, mature ? 1 : -1));
      prevMature = mature;
    }
    prev = res;
  }
  return (reviews: reviews, maturity: maturity);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  // JST 2026-10-14 10:00。
  int now = DateTime.utc(2026, 10, 14, 1).millisecondsSinceEpoch;
  const SrsDayContext jst = SrsDayContext(rolloverHour: 4, utcOffsetMin: 540);

  late SrsReadCounter reads;
  late TestSrs srs;
  late SrsDbStore store;

  Future<SrsDbStore> open() => SrsDbStore.open(
    core: srs.core,
    profileUid: _uid,
    deviceId: 'dev',
    engine: const FakeFsrsEngine(),
    trustedClock: SrsTrustedClock(
      wallClockMs: () => now,
      bootClockMs: () => now,
    ),
    fallbackRolloverHour: () => 4,
  );

  setUp(() async {
    now = DateTime.utc(2026, 10, 14, 1).millisecondsSinceEpoch;
    reads = SrsReadCounter();
    final Directory tmp = Directory.systemTemp.createTempSync('srs_stat_proj_');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // 句柄晚释放。
      }
    });
    srs = openTestSrsIn(tmp.path);
    store = await open();
  });

  /// 导入 3 条笔记（6 张卡、每卡 3 条 revlog）+ 原生复习 / 撤销 / 隔天再答。
  Future<void> scenario() async {
    await importBench(store, 3);
    final List<String> cards = <String>[
      for (final SrsCardCacheRow c in await store.allCardRows()) c.id,
    ]..sort();
    await store.answer(cards[0], 3, durationMs: 4000);
    final SrsReviewLog wrong = await store.answer(cards[1], 1);
    expect(await store.undo(cards[1], wrong.id), isTrue);
    now += 26 * 3600 * 1000;
    await store.answer(cards[0], 4, durationMs: 2500);
    await store.answer(cards[2], 2, durationMs: 9000);
    // 走神 10 分钟：日志存原值，投影封到 60 秒（参考实现同口径）。
    await store.answer(cards[3], 3, durationMs: 600000);
  }

  test('增量 = 整份重建 = 参考实现（按卡分组、前身并到继承卡、选取后分类）', () async {
    await scenario();
    final List<String> incremental = await projectionRows(store);
    expect(incremental, isNotEmpty);
    final List<String> want = await fromReference(store, jst);
    expect(want.where((String s) => s.startsWith('r ')), hasLength(6 * 3 + 4));
    expect(await fromLoader(store, jst), want);
    // 10 分钟那次：日志原值，统计行封到 60 秒。
    final List<String> ids = <String>[
      for (final SrsCardCacheRow c in await store.allCardRows()) c.id,
    ]..sort();
    expect((await store.history(ids[3])).lastEffective!.durationMs, 600000);
    final List<int> durations = <int>[
      for (final StatReviewRow r in (await statsRowsOf(
        store,
        day: jst,
      )).reviews)
        r.durationMs,
    ];
    expect(durations, contains(kSrsMaxAnswerDurationMs));
    expect(durations.every((int d) => d <= kSrsMaxAnswerDurationMs), isTrue);

    await expectRebuildRestores(store, 'stats', 'DELETE FROM stats');
    expect(await projectionRows(store), incremental);
    expect(await fromLoader(store, jst), want);
  });

  test('undo 撤掉的复习不在投影里，再答进来；原始时刻保留、日界读时重分桶', () async {
    await importBench(store, 1);
    final String card = (await store.allCardRows()).first.id;
    final int before = await projectedReviews(store);
    final SrsReviewLog l = await store.answer(card, 3, durationMs: 1234);
    expect(await projectedReviews(store), before + 1);
    expect(await store.undo(card, l.id), isTrue);
    expect(await projectedReviews(store), before);

    // JST 次日凌晨 2 点：按 4 点翻日算 10/14，按 0 点翻日算 10/15。
    now = DateTime.utc(2026, 10, 14, 17).millisecondsSinceEpoch;
    final SrsReviewLog again = await store.answer(card, 3, durationMs: 777);
    expect(again.occurredAt, now);
    final StatReviewRow row = (await statsRowsOf(
      store,
      day: jst,
    )).reviews.singleWhere((StatReviewRow r) => r.at == now);
    expect(row.durationMs, 777);

    int dayOf(StatsRows d) =>
        d.reviews.firstWhere((StatReviewRow r) => r.at == now).day;
    final StatsRows at4 = await statsRowsOf(store, day: jst);
    const SrsDayContext midnight = SrsDayContext(
      rolloverHour: 0,
      utcOffsetMin: 540,
    );
    final StatsRows at0 = await statsRowsOf(store, day: midnight);
    expect(dayOf(at4), srsDateToDay(2026, 10, 14));
    expect(dayOf(at0), srsDateToDay(2026, 10, 15));
    expect(await fromLoader(store, jst), await fromReference(store, jst));
  });

  test('统计读取路径不读复习日志表（大量日志：240 条笔记 × 2 卡 × 4 条）', () async {
    await importBench(store, 240);
    final int logs = (await store.exportAll()).whereType<SrsLogEvent>().length;
    expect(logs, greaterThanOrEqualTo(1440));
    reads.reset();
    final StatsRows b = await statsRowsOf(store, day: jst, nowMs: now);
    expect(b.reviews, hasLength(240 * 2 * 3));
    // 读复习日志原文的读命令（`logs` / `anki_logs_at` / `events`）一条都不该发。
    expect(
      <String>[
        for (final String q in reads.counts.keys)
          if (q == 'logs' || q == 'anki_logs_at' || q == 'events') q,
      ],
      isEmpty,
      reason: '统计页回到全量读日志 + 逐条 jsonDecode，就会随日志量线性变慢（${reads.summary()}）',
    );
    expect(await fromLoader(store, jst), await fromReference(store, jst));
  });

  test('删笔记 → 彻底清除：投影不变（复习照样计入），再整份重建仍不变', () async {
    final String expr = srsLapisFieldId(_uid, 'Expression');
    final String note = await store.createNote(
      noteTypeId: store.lapisNoteTypeId,
      fieldsById: <String, String>{expr: '猫'},
    );
    final String keep = await store.createNote(
      noteTypeId: store.lapisNoteTypeId,
      fieldsById: <String, String>{expr: '犬'},
    );
    final String card = (await store.cardsOfNote(note)).single.id;
    final String other = (await store.cardsOfNote(keep)).single.id;
    await store.answer(card, 3, durationMs: 3000);
    now += 26 * 3600 * 1000;
    await store.answer(card, 4, durationMs: 2000);
    await store.answer(other, 3, durationMs: 1000);
    final List<String> before = await projectionRows(store);
    final List<String> stats = await fromLoader(store, jst);
    expect(stats.where((String s) => s.startsWith('r ')), hasLength(3));
    expect(stats, await fromReference(store, jst));

    await store.deleteNote(note);
    expect(await projectionRows(store), before, reason: '删除只隐藏卡，复习仍归自己');
    final SrsPurgeReport r = await srsPurgeNotesNow(store, <String>[
      note,
    ], kept: SrsPurgeKept.leave);
    expect(r.notes, 1);
    expect(
      (await store.cardRow(card))!.hidden,
      isTrue,
      reason: '彻底清除只抹内容：卡行留着（复习历史要用），不再出现在队列',
    );
    expect(await projectionRows(store), before);
    expect(await fromLoader(store, jst), stats);

    await expectRebuildRestores(store, 'stats', 'DELETE FROM stats');
    expect(
      await projectionRows(store),
      before,
      reason: '重建按全部有日志的卡算投影，含已没有缓存行的卡',
    );
    expect(await fromLoader(store, jst), stats);
    expect(await fromReference(store, jst), stats);
  });

  group('更改笔记类型 / 两台设备', () {
    late SrsMemoryLocationStore dir;

    setUp(() => dir = SrsMemoryLocationStore());

    Future<SrsDbStore> device(String id) =>
        openTestStore(profileUid: _uid, deviceId: id, now: () => now);

    Future<void> syncAll(List<SrsDbStore> stores) async {
      for (int round = 0; round < 3; round++) {
        for (final SrsDbStore s in stores) {
          await srsSyncOnce(s, dir);
        }
      }
    }

    test('反向笔记一张卡复习两次后换类型：增量 = 重建 = 新设备首次同步；2 条复习归新卡', () async {
      final SrsDbStore a = await device('a');
      final String from = await a.createStockNoteType(
        SrsStockNoteType.basicReversed,
        'Rev',
      );
      final String to = await a.createStockNoteType(
        SrsStockNoteType.basic,
        'Basic',
      );
      final SrsNoteTypeView vf = (await a.noteType(from))!;
      final SrsNoteTypeView vt = (await a.noteType(to))!;
      final String note = await a.createNote(
        noteTypeId: from,
        fieldsById: <String, String>{
          vf.fields[0].id: '猫',
          vf.fields[1].id: 'cat',
        },
      );
      final String card2 = SrsIds.card(note, vf.templates[1].id, 0);
      await a.answer(card2, 3, durationMs: 1500);
      now += 26 * 3600 * 1000;
      await a.answer(card2, 3, durationMs: 2500);
      final List<String> beforeChange = await fromLoader(a, jst);
      expect(beforeChange.where((String s) => s.startsWith('r ')), <Matcher>[
        startsWith('r $card2 '),
        startsWith('r $card2 '),
      ]);

      await a.changeNoteType(
        noteIds: <String>[note],
        targetTypeId: to,
        fieldMap: <String, String?>{
          vt.fields[0].id: vf.fields[1].id,
          vt.fields[1].id: vf.fields[0].id,
        },
        templateMap: <String, String?>{vt.templates[0].id: vf.templates[1].id},
      );
      final String newCard = SrsIds.card(note, vt.templates[0].id, 0);
      expect(await a.cardRow(card2), isNull, reason: '前身卡不再生成，删缓存行；增量与重建同一张表');

      final List<String> incremental = await projectionRows(a);
      final List<String> stats = await fromLoader(a, jst);
      final List<String> reviews = <String>[
        for (final String s in stats)
          if (s.startsWith('r ')) s,
      ];
      expect(reviews, hasLength(2));
      expect(reviews, everyElement(startsWith('r $newCard ')));
      // 分类按合并历史：与换类型前那张卡上的两条逐项相同，只是卡换了。
      expect(stats, <String>[
        for (final String s in beforeChange) s.replaceAll(card2, newCard),
      ]);
      expect(stats, await fromReference(a, jst));

      await expectRebuildRestores(a, 'stats', 'DELETE FROM stats');
      expect(await projectionRows(a), incremental);
      expect(await fromLoader(a, jst), stats);

      final SrsDbStore b = await device('b');
      await syncAll(<SrsDbStore>[a, b]);
      expect(await projectionRows(b), incremental);
      expect(await fromLoader(b, jst), stats);
      expect(await fromReference(b, jst), stats);

      // 新规则：换类型后又删笔记，前身与新卡都不可见 → 旧卡的复习归链尾（新卡），不回落到旧卡名下。
      await b.deleteNote(note);
      expect((await b.cardRow(newCard))!.hidden, isTrue);
      expect(await projectionRows(b), incremental);
      expect(await fromLoader(b, jst), stats);
      expect(await fromReference(b, jst), stats);
      await expectRebuildRestores(b, 'stats', 'DELETE FROM stats');
      expect(await projectionRows(b), incremental);
    });

    test('对端并发复习旧卡（还没收到换类型）：分类与成熟净值按合并历史', () async {
      final SrsDbStore a = await device('a');
      final SrsDbStore b = await device('b');
      // 新卡 → 学习 → 成熟要经过学习步：RWKV 牌组缺省不用步长，这里写上步长。
      await a.editFields(SrsEntityKind.deck, a.defaultDeckId, <String, Object?>{
        SrsFieldKeys.deckSteps: <String, Object?>{
          'learn': <double>[1, 10],
          'relearn': <double>[10],
        },
      });
      final String to = await a.createStockNoteType(
        SrsStockNoteType.basic,
        'Basic',
      );
      final SrsNoteTypeView lapis = (await a.noteType(a.lapisNoteTypeId))!;
      final SrsNoteTypeView vt = (await a.noteType(to))!;
      final String expr = srsLapisFieldId(_uid, 'Expression');
      final String note = await a.createNote(
        noteTypeId: lapis.id,
        fieldsById: <String, String>{expr: '犬'},
      );
      final String oldCard = (await a.cardsOfNote(note)).single.id;
      await a.answer(oldCard, 3, durationMs: 1000);
      now += 26 * 3600 * 1000;
      await a.answer(oldCard, 4, durationMs: 2000);
      await syncAll(<SrsDbStore>[a, b]);

      await a.changeNoteType(
        noteIds: <String>[note],
        targetTypeId: to,
        fieldMap: srsDefaultFieldMap(lapis, vt)..[vt.fields[0].id] = expr,
        templateMap: <String, String?>{
          vt.templates[0].id: lapis.templates[0].id,
        },
      );
      now += 30 * 24 * 3600 * 1000;
      final SrsReviewLog offline = await b.answer(oldCard, 3, durationMs: 3000);
      await syncAll(<SrsDbStore>[a, b]);
      final String newCard = SrsIds.card(note, vt.templates[0].id, 0);

      final List<String> stats = await fromLoader(a, jst);
      final List<String> reviews = <String>[
        for (final String s in stats)
          if (s.startsWith('r ')) s,
      ];
      expect(reviews, hasLength(3));
      expect(reviews, everyElement(startsWith('r $newCard ')));
      expect(
        reviews.where((String s) => s.contains(' ${offline.occurredAt} ')),
        hasLength(1),
        reason: '对端那次复习流到新卡上',
      );
      expect(stats, await fromReference(a, jst));

      int maturityNet(List<String> s) => s
          .where((String x) => x.startsWith('m '))
          .fold(0, (int acc, String x) => acc + int.parse(x.split(' ').last));
      final SrsCardCacheRow c = (await a.cardRow(newCard))!;
      expect(c.lastLogId, offline.id);
      // 对端那次复习的前序状态来自 a 在旧卡上的两次（合并历史，同步 v2 重放）：新卡 → 学习 → 成熟（a 第二次评
      // 「简单」时按确定性 FSRS 的真实间隔已 ≥ 21 天；旧实现用替身引擎的固定间隔，这里曾是「年轻」）。
      expect(
        <String>[for (final String s in reviews) s.split(' ')[6]],
        <String>['newCard', 'learn', 'mature'],
      );
      expect(maturityNet(stats), 1);
      expect(
        maturityNet(stats),
        c.queue == SrsQueue.review.wire &&
                c.scheduledDays >= _matureIntervalDays
            ? 1
            : 0,
        reason: '成熟净值 = 新卡当前是否成熟（按合并历史的最后状态）',
      );

      expect(await projectionRows(b), await projectionRows(a));
      expect(await fromLoader(b, jst), stats);
      expect(await fromReference(b, jst), stats);
      final List<String> incremental = await projectionRows(a);
      await expectRebuildRestores(a, 'stats', 'DELETE FROM stats');
      expect(await projectionRows(a), incremental);
    });
  });
}

String _review(StatReviewRow r) =>
    'r ${r.cardId} ${r.at} ${r.day} ${r.hour} ${r.rating} ${r.kind.name} '
    '${r.durationMs} ${r.early}';

String _maturity(StatMaturityRow m) => 'm ${m.cardId} ${m.day} ${m.delta}';
