/// 「重新定位新卡」（浏览页批量操作）：把选中的新卡按列表里的顺序（或随机）排到指定位置。只改新卡的位置
/// （[SrsFieldKeys.cardNewPosition]），不碰排程与复习记录；预览与落库用同一份 [SrsRepositionPlan]。
///
/// 对照 Anki（rslib/src/scheduler/new.rs `sort_cards_inner`、qt 的 `reposition_new_cards_dialog`）：
///
/// - 起始位置 + 间隔 × 第几条**笔记**：同一条笔记的几张卡同一个位置（彼此按卡 id 断平，挨着出）。
/// - 顺序 = 选中项在列表里的顺序，或随机；已经学过的卡跳过。
/// - 「后移现有卡片」：全库里位置 ≥ 起始位置的其它新卡整体后移；默认关，同 Anki。
///   Anki 按选中的卡数后移，这里按笔记数——位置本来就是一条笔记一个，按卡数会多留出空档。
/// - 与 Anki 不同：Fushi 的卡可以从没排过位置（`newPosition` 为 null，出卡时接在排过的后面），后移时它们不写。
library;

import 'dart:math';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi_engine/srs/srs_browse.dart';
import 'package:fushi_engine/srs/srs_browse_ops.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';

/// 位置的上限：AnkiConnect 兼容层与 apkg 导出把它当 Anki 的 `due`（32 位有符号整数）。
const int kSrsMaxNewPosition = 0x7fffffff;

bool _isNew(SrsCardCacheRow c) => !c.hidden && c.queue == SrsQueue.newCard.wire;

/// 用户的选择。
class SrsRepositionOptions {
  const SrsRepositionOptions({
    required this.start,
    this.step = 1,
    this.randomSeed,
    this.shiftExisting = false,
  });

  /// 第一条笔记的位置（≥ 0）。
  final int start;

  /// 相邻两条笔记的位置差（≥ 1）。
  final int step;

  /// 非 null = 随机顺序，按这个种子打乱（预览与落库同一个种子，看到的就是写下的）。
  final int? randomSeed;

  /// 位置 ≥ [start] 的其它新卡后移，给选中的让出位置。
  final bool shiftExisting;
}

/// 一张要排的卡：[before] 为 null = 从没排过。
typedef SrsRepositionItem = ({
  String cardId,
  String noteId,
  int? before,
  int after,
});

/// 一次重新定位要写的全部内容。
class SrsRepositionPlan {
  const SrsRepositionPlan({
    required this.items,
    required this.shifted,
    required this.interleaved,
  });

  /// 选中的新卡，按新的先后。
  final List<SrsRepositionItem> items;

  /// 被后移的其它新卡 → 新位置。
  final Map<String, int> shifted;

  /// 没后移时，位置落在这一段之内、会与选中的卡穿插的其它新卡数。
  final int interleaved;

  /// 真正要写的位置（值没变的不在内）。
  Map<String, int> get writes => <String, int>{
    for (final SrsRepositionItem i in items)
      if (i.before != i.after) i.cardId: i.after,
    ...shifted,
  };

  /// 有位置超出上限：不能写。
  bool get outOfRange =>
      items.any((SrsRepositionItem i) => i.after > kSrsMaxNewPosition) ||
      shifted.values.any((int p) => p > kSrsMaxNewPosition);
}

/// 重新定位要读的数据：读一次，之后每改一次选项只重算 [plan]（纯函数）。
class SrsRepositionSource {
  const SrsRepositionSource({
    required this.cards,
    required this.skipped,
    required this.others,
    required this.byFrequency,
  });

  /// 选中的新卡，按列表顺序。
  final List<SrsCardCacheRow> cards;

  /// 选中项里不是新卡、不会动的张数。
  final int skipped;

  /// 库里其它排过位置的新卡 → 位置。
  final Map<String, int> others;

  /// 选中的新卡里，所在牌组「新卡顺序」是「按词频」的张数：在那里位置只决定没有词频名次的卡的先后。
  final int byFrequency;

  /// 库里排过位置的新卡的最小 / 最大位置；一张都没有为 null。
  (int, int)? get range {
    final List<int> all = <int>[
      ...others.values,
      for (final SrsCardCacheRow c in cards) ?c.newPosition,
    ];
    return all.isEmpty ? null : (all.reduce(min), all.reduce(max));
  }

  /// 按 [options] 算出每张卡的位置。
  SrsRepositionPlan plan(SrsRepositionOptions options) {
    if (options.start < 0) {
      throw ArgumentError.value(options.start, 'start', 'must be >= 0');
    }
    if (options.step < 1) {
      throw ArgumentError.value(options.step, 'step', 'must be >= 1');
    }
    final Map<String, List<SrsCardCacheRow>> byNote =
        <String, List<SrsCardCacheRow>>{};
    for (final SrsCardCacheRow c in cards) {
      (byNote[c.noteId] ??= <SrsCardCacheRow>[]).add(c);
    }
    final List<String> notes = byNote.keys.toList();
    if (options.randomSeed case final int seed) notes.shuffle(Random(seed));
    int at = options.start;
    final List<SrsRepositionItem> items = <SrsRepositionItem>[];
    for (final String note in notes) {
      for (final SrsCardCacheRow c in byNote[note]!) {
        items.add((
          cardId: c.id,
          noteId: note,
          before: c.newPosition,
          after: at,
        ));
      }
      at += options.step;
    }
    final int last = at - options.step;
    return SrsRepositionPlan(
      items: items,
      shifted: !options.shiftExisting || notes.isEmpty
          ? const <String, int>{}
          : <String, int>{
              for (final MapEntry<String, int> e in others.entries)
                if (e.value >= options.start)
                  e.key: e.value + options.step * notes.length,
            },
      interleaved: options.shiftExisting || notes.isEmpty
          ? 0
          : others.values
                .where((int p) => p >= options.start && p <= last)
                .length,
    );
  }
}

/// 读齐重新定位 [cardIds]（列表顺序）要的数据。
///
/// 其它新卡经浏览会话找（`is:new`，含暂停 / 搁置的），所以本机库与远程复习的主机走同一条路。
Future<SrsRepositionSource> loadSrsReposition(
  SrsCollection store,
  List<String> cardIds,
) async {
  final Map<String, SrsCardCacheRow> rows = <String, SrsCardCacheRow>{
    for (final SrsCardCacheRow c in await store.cardRows(cardIds)) c.id: c,
  };
  final Set<String> seen = <String>{};
  final List<SrsCardCacheRow> cards = <SrsCardCacheRow>[
    for (final String id in cardIds)
      if (seen.add(id))
        if (rows[id] case final SrsCardCacheRow c when _isNew(c)) c,
  ];
  final Set<String> selected = <String>{
    for (final SrsCardCacheRow c in cards) c.id,
  };
  final Map<String, int> others = <String, int>{};
  if (cards.isNotEmpty) {
    final SrsBrowseSession session = SrsBrowseSession(store);
    try {
      final SrsBrowseResult all = await session.query(query: 'is:new');
      final List<String> rest = <String>[
        for (final String id in await all.ids())
          if (!selected.contains(id)) id,
      ];
      for (final SrsCardCacheRow c in await store.cardRows(rest)) {
        final int? p = c.newPosition;
        if (p != null && _isNew(c)) others[c.id] = p;
      }
    } finally {
      await session.close();
    }
  }
  final SrsDeckTree tree = await store.deckTree();
  bool byFrequency(SrsCardCacheRow c) {
    final String deck = tree.effectiveDeckOf(
      c.deckId,
      fallback: store.defaultDeckId,
    );
    return tree[deck] != null &&
        tree.paramsOwner(deck).newCardOrder == SrsNewCardOrder.frequency;
  }

  return SrsRepositionSource(
    cards: cards,
    skipped: seen.length - cards.length,
    others: others,
    byFrequency: cards.where(byFrequency).length,
  );
}

/// 落库：预览期间学过 / 删掉的卡已不是新卡，跳过不写。撤销走 [SrsEditUndo]（之后又被别处改过的位置保留现值）。
Future<SrsBatchOutcome> srsBatchReposition(
  SrsCollection store,
  SrsRepositionPlan plan,
) => store.runExclusive(() async {
  if (plan.outOfRange) {
    throw ArgumentError.value(plan, 'plan', 'position out of range');
  }
  final Map<String, int> writes = plan.writes;
  if (writes.isEmpty) return const SrsBatchOutcome(changed: 0);
  return SrsBatchOutcome.ofUndo(
    await store.editFieldsUndoable(<SrsFieldChange>[
      for (final SrsCardCacheRow c in await store.cardRows(writes.keys))
        if (_isNew(c))
          SrsFieldChange(
            SrsEntityKind.card,
            c.id,
            SrsFieldKeys.cardNewPosition,
            writes[c.id],
          ),
    ]),
  );
});
