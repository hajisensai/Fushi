// #5571 Batch 1：高频只读聚合查询（`card_histories`、`history_owners`、`deck_new_cards`）的
// 新旧等价校验、单跳往返次数守卫与大牌组耗时对比。

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_engine/srs/srs_reads.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart';

const String _kProfile = '01928c3e-0000-7000-8000-000000005571';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  int nowMs = DateTime.utc(2026, 12, 26, 12).millisecondsSinceEpoch;

  setUp(() {
    nowMs = DateTime.utc(2026, 12, 26, 12).millisecondsSinceEpoch;
  });

  Future<SrsDbStore> open() =>
      openTestStore(profileUid: _kProfile, deviceId: 'dev-a', now: () => nowMs);

  /// 独立参考实现（搬迁前的 Dart 多跳路径）：`deckTree` + `cardRowsWhere` + `noteStates` + `noteTypesById` + `noteFieldTexts`。
  Future<List<SrsNewCardEntry>> legacyNewCardsInDeck(
    SrsDbStore s,
    String deckFullName, {
    Map<String, String?> Function(SrsNoteTypeView type)? fieldsOf,
  }) async {
    final SrsDeckTree tree = await s.deckTree();
    final Set<String> sub = <String>{
      for (final SrsDeckView d in tree.decks)
        if (tree.fullName(d.id) == deckFullName) ...tree.subtree(d.id),
    };
    if (sub.isEmpty) return const <SrsNewCardEntry>[];
    final List<SrsCardCacheRow> rows =
        await s.cardRowsWhere(<String, Object?>{
            'decks': sub.toList(),
            'visibleOnly': true,
            'queue': SrsQueue.newCard.wire,
          })
          ..sort(SrsDbStore.compareNewCardOrder);
    if (rows.isEmpty) return const <SrsNewCardEntry>[];
    final Map<String, SrsNoteState> states = await s.noteStates(<String>[
      for (final SrsCardCacheRow c in rows) c.noteId,
    ]);
    final Map<String, SrsNoteTypeView?> typesById = await s.noteTypesById(
      <String>{for (final SrsNoteState n in states.values) n.noteTypeId},
    );
    final Map<String, Map<String, String?>> wanted =
        <String, Map<String, String?>>{
          if (fieldsOf != null)
            for (final SrsNoteTypeView t in typesById.values.nonNulls)
              t.id: fieldsOf(t),
        };
    final Map<String, Map<String, String>> texts = await s
        .noteFieldTexts(states.keys, <String>[
          for (final Map<String, String?> fields in wanted.values)
            ...fields.values.nonNulls,
        ]);
    int next = 0;
    for (final SrsCardCacheRow c in rows) {
      final int? pos = c.newPosition;
      if (pos != null && pos > next) next = pos;
    }
    final List<SrsNewCardEntry> out = <SrsNewCardEntry>[];
    for (final SrsCardCacheRow c in rows) {
      final SrsNoteState? n = states[c.noteId];
      if (n == null || n.deletedAt != null) continue;
      final SrsNoteTypeView? t = typesById[n.noteTypeId];
      if (t == null) continue;
      final Map<String, String>? text = texts[c.noteId];
      final int ord = t.isCloze
          ? max(0, c.clozeOrd - 1)
          : (t.templates
                    .where((SrsTemplateDef x) => x.id == c.templateId)
                    .firstOrNull
                    ?.ord ??
                0);
      out.add(
        SrsNewCardEntry(
          card: c,
          noteId: c.noteId,
          fields: <String, String>{
            for (final MapEntry<String, String?> f
                in (wanted[n.noteTypeId] ?? const <String, String?>{}).entries)
              f.key: text?[f.value] ?? '',
          },
          noteType: t,
          ord: ord,
          position: c.newPosition ?? ++next,
        ),
      );
    }
    return out;
  }

  /// 独立参考实现（搬迁前的 Dart 多跳路径）：`lineages` + `logs` + `SrsCardHistory.many`。
  Future<Map<String, SrsCardHistory>> legacyHistories(
    SrsDbStore s,
    Iterable<String> cardIds,
  ) async {
    final List<String> ids = cardIds.toSet().toList();
    if (ids.isEmpty) return <String, SrsCardHistory>{};
    final Object? raw = s.core.sync2(SrsKernelOp.lineages, <String, Object?>{
      'profile': s.profileUid,
      'cards': ids,
    }).json;
    final List<List<String>> lineages = <List<String>>[
      for (final Object? l in raw! as List<Object?>)
        <String>[for (final Object? id in l! as List<Object?>) id! as String],
    ];
    final List<String> allCards = <String>{
      for (final List<String> l in lineages) ...l,
    }.toList();
    final SrsColumns c = await s.readTable('logs', <String, Object?>{
      'cards': allCards,
    });
    final SrsStringColumn idCol = c.strings('id');
    final SrsStringColumn cardCol = c.strings('card_id');
    final SrsStringColumn jsonCol = c.strings('json');
    final SrsIntColumn stCol = c.ints('st');
    final SrsStringColumn? oidCol = c.has('oid') ? c.strings('oid') : null;
    final Map<String, List<SrsReviewLog>> logsByCard =
        <String, List<SrsReviewLog>>{};
    final Map<String, int> serverTimes = <String, int>{};
    final Map<String, String> orderIds = <String, String>{};
    for (int i = 0; i < c.rows; i++) {
      final String logId = idCol[i];
      (logsByCard[cardCol[i]] ??= <SrsReviewLog>[]).add(
        SrsReviewLog.fromJson(
          (jsonDecode(jsonCol[i]) as Map).cast<String, Object?>(),
        ),
      );
      final int? st = stCol.at(i);
      if (st != null) serverTimes[logId] = st;
      final String? oid = oidCol?.at(i);
      if (oid != null) orderIds[logId] = oid;
    }
    int? serverTimeOf(String logId) => serverTimes[logId];
    final List<SrsCardHistory> hs = SrsCardHistory.many(<SrsHistoryInput>[
      for (final List<String> l in lineages)
        (
          <SrsReviewLog>[for (final String cid in l) ...?logsByCard[cid]],
          serverTimeOf,
        ),
    ], orderIdOf: (String logId) => orderIds[logId]);
    return <String, SrsCardHistory>{
      for (int k = 0; k < ids.length; k++) ids[k]: hs[k],
    };
  }

  /// 独立参考实现（搬迁前的 Dart 多跳路径）：`successorIndex` + `cardRows` + `lineages`。
  Future<Map<String, String>> legacyHistoryOwnerIndex(SrsDbStore s) async {
    final Map<String, List<String>> successors = await s.successorIndex();
    if (successors.isEmpty) return const <String, String>{};
    final Set<String> candidates = <String>{
      for (final List<String> l in successors.values) ...l,
    };
    final List<String> visible = <String>[
      for (final SrsCardCacheRow c in await s.cardRows(candidates))
        if (!c.hidden) c.id,
    ]..sort();
    final Object? raw = s.core.sync2(SrsKernelOp.lineages, <String, Object?>{
      'profile': s.profileUid,
      'cards': visible,
    }).json;
    final Map<String, String> out = <String, String>{};
    final List<Object?> lins = raw! as List<Object?>;
    for (int k = 0; k < visible.length; k++) {
      final List<Object?> l = lins[k]! as List<Object?>;
      for (final Object? id in l.skip(1)) {
        out.putIfAbsent(id! as String, () => visible[k]);
      }
    }
    for (final SrsCardCacheRow c in await s.cardRows(out.keys.toList())) {
      if (!c.hidden) out.remove(c.id);
    }
    return out;
  }

  test('newCardsInDeck / newCardIdsInDeck 新旧逐项一致且读命令数降至 1/2', () async {
    final SrsDbStore s = await open();
    final String rootName = (await s.deckTree()).fullName(s.defaultDeckId);
    final String childDeck = await s.ensureDeckPath('$rootName::Sub');
    final String otherDeck = await s.ensureDeckPath('Other');
    final String exprField = srsLapisFieldId(_kProfile, 'Expression');

    final List<String> cardIds = <String>[];
    final List<String> noteIds = <String>[];
    for (int i = 0; i < 6; i++) {
      nowMs += 1000;
      final String deck = i < 3
          ? s.defaultDeckId
          : (i < 5 ? childDeck : otherDeck);
      final String nid = await s.createNote(
        noteTypeId: s.lapisNoteTypeId,
        fieldsById: <String, String>{exprField: 'word-$i'},
        deckId: deck,
      );
      noteIds.add(nid);
      cardIds.add((await s.cardsOfNote(nid)).single.id);
    }
    // 1 张学过、1 张删除笔记、2 张显式排位置。
    await s.answer(cardIds[0], 3);
    await s.deleteNote(noteIds[1]);
    await s.setNewCardPositions(<String, int>{cardIds[4]: 1, cardIds[2]: 2});

    // ① 无 fieldsOf：单跳读命令完成，与旧多跳路径逐项一致。
    final int reads0 = srsDebugReadCommands;
    final List<SrsNewCardEntry> gotBare = await s.newCardsInDeck(rootName);
    expect(srsDebugReadCommands - reads0, 1);
    final List<SrsNewCardEntry> wantBare = await legacyNewCardsInDeck(
      s,
      rootName,
    );
    expect(
      gotBare.map((SrsNewCardEntry e) => (e.card.id, e.position, e.ord)),
      wantBare.map((SrsNewCardEntry e) => (e.card.id, e.position, e.ord)),
    );

    // ② 带 fieldsOf：仅 2 跳（deck_new_cards + note_fields），字段逐条一致。
    Map<String, String?> pick(SrsNoteTypeView t) => <String, String?>{
      'Expression': exprField,
      'Missing': null,
    };
    final int reads1 = srsDebugReadCommands;
    final List<SrsNewCardEntry> gotFields = await s.newCardsInDeck(
      rootName,
      fieldsOf: pick,
    );
    expect(srsDebugReadCommands - reads1, 2);
    final List<SrsNewCardEntry> wantFields = await legacyNewCardsInDeck(
      s,
      rootName,
      fieldsOf: pick,
    );
    List<Map<String, Object?>> shapeOf(List<SrsNewCardEntry> list) =>
        <Map<String, Object?>>[
          for (final SrsNewCardEntry e in list)
            <String, Object?>{
              'id': e.card.id,
              'pos': e.position,
              'ord': e.ord,
              'fields': e.fields,
            },
        ];
    expect(shapeOf(gotFields), shapeOf(wantFields));

    // ③ newCardIdsInDeck：单跳完成，与 newCardsInDeck 的 ID 集合一致。
    final int reads2 = srsDebugReadCommands;
    final Set<String> gotIds = await s.newCardIdsInDeck(rootName);
    expect(srsDebugReadCommands - reads2, 1);
    expect(gotIds, gotBare.map((SrsNewCardEntry e) => e.card.id).toSet());

    // ④ 不存在的牌组：单跳返回空。
    final int reads3 = srsDebugReadCommands;
    expect(await s.newCardsInDeck('NoSuchDeck'), isEmpty);
    expect(srsDebugReadCommands - reads3, 1);
  });

  test(
    'history / histories / historyOwnerIndex / visibleHeirsOf 新旧一致且均单跳',
    () async {
      final SrsDbStore s = await open();
      final String exprField = srsLapisFieldId(_kProfile, 'Expression');
      final List<String> cards = <String>[];
      for (int i = 0; i < 4; i++) {
        nowMs += 1000;
        final String nid = await s.createNote(
          noteTypeId: s.lapisNoteTypeId,
          fieldsById: <String, String>{exprField: 'hist-$i'},
        );
        final String cid = (await s.cardsOfNote(nid)).single.id;
        cards.add(cid);
        for (int r = 0; r < 3; r++) {
          nowMs += 86400000;
          await s.answer(cid, 3);
        }
      }
      // 造一条换类型前身链：给 notes[0] 换到基础类型，旧卡 cards[0] 隐藏、新卡继承其历史。
      final String oldCard = cards[0];
      final String note0 = (await s.cardRow(oldCard))!.noteId;
      final String targetId = await s.createStockNoteType(
        SrsStockNoteType.basic,
        'Basic',
      );
      final SrsNoteTypeView lapis = (await s.noteType(s.lapisNoteTypeId))!;
      final SrsNoteTypeView target = (await s.noteType(targetId))!;
      await s.changeNoteType(
        noteIds: <String>[note0],
        targetTypeId: target.id,
        fieldMap: srsDefaultFieldMap(lapis, target)
          ..[target.fields.first.id] = exprField,
        templateMap: <String, String?>{
          target.templates.first.id: (await s.cardRow(oldCard))!.templateId,
        },
      );
      final String heirCard = (await s.cardsOfNote(
        note0,
      )).firstWhere((SrsCardCacheRow c) => !c.hidden).id;
      nowMs += 86400000;
      await s.answer(heirCard, 4);

      // ① history(heirCard)：单跳，含前身日志。
      final int reads0 = srsDebugReadCommands;
      final SrsCardHistory gotOne = await s.history(heirCard);
      expect(srsDebugReadCommands - reads0, 1);
      expect(gotOne.effective.length, 4);

      // ② histories(batch)：单跳，与旧路径逐条 wire 相等。
      final List<String> batch = <String>[heirCard, ...cards.skip(1)];
      final int reads1 = srsDebugReadCommands;
      final Map<String, SrsCardHistory> gotBatch = await s.histories(batch);
      expect(srsDebugReadCommands - reads1, 1);
      final Map<String, SrsCardHistory> wantBatch = await legacyHistories(
        s,
        batch,
      );
      expect(gotBatch.keys.toSet(), wantBatch.keys.toSet());
      for (final String cid in batch) {
        expect(gotBatch[cid]!.toWire(), wantBatch[cid]!.toWire());
      }

      // ③ historyOwnerIndex：单跳，与旧路径一致。
      final int reads2 = srsDebugReadCommands;
      final Map<String, String> gotOwners = await s.historyOwnerIndex();
      expect(srsDebugReadCommands - reads2, 1);
      expect(gotOwners, await legacyHistoryOwnerIndex(s));
      expect(gotOwners[oldCard], heirCard);

      // ④ visibleHeirsOf：单跳。
      final int reads3 = srsDebugReadCommands;
      final Map<String, String> gotHeirs = await s.visibleHeirsOf(<String>[
        oldCard,
        cards[1],
      ]);
      expect(srsDebugReadCommands - reads3, 1);
      expect(gotHeirs, <String, String>{oldCard: heirCard});
    },
  );

  test('大批卡的 histories：日志解码与选取不占住调用方 isolate', () async {
    const int kCards = 200;
    const int kReviews = 30;
    final SrsDbStore s = await open();
    final String exprField = srsLapisFieldId(_kProfile, 'Expression');
    final List<String> cardIds = <String>[];
    for (int i = 0; i < kCards; i++) {
      nowMs += 100;
      final String nid = await s.createNote(
        noteTypeId: s.lapisNoteTypeId,
        fieldsById: <String, String>{exprField: 'w$i'},
      );
      cardIds.add((await s.cardsOfNote(nid)).single.id);
    }
    // 历史一批落库（同导入）：逐张作答 / 改到期要 6000 次排程，光铺数据就要几十秒。
    final int start = nowMs - 86400000 * 2 * (kReviews + 1);
    int seq = 0;
    await s.importEvents(<SrsEvent>[
      for (int r = 0; r < kReviews; r++)
        for (final String cid in cardIds)
          SrsLogEvent(
            SrsReviewLog(
              id: uuidV7(),
              profileUid: _kProfile,
              cardId: cid,
              kind: SrsLogKind.review,
              rating: 3,
              hlc: Hlc(start + 86400000 * 2 * r, seq++, 'w'),
              occurredAt: start + 86400000 * 2 * r + seq,
              timeSource: SrsTimeSource.wall,
              origin: SrsLogOrigin.anki,
              reviewType: SrsReviewType.review,
              result: SrsScheduleResult(
                queue: SrsQueue.review,
                scheduledDays: r + 1,
                dueDay: 0,
              ),
            ),
          ),
    ]);

    // 期间调用方 isolate 两次拿到事件循环之间的最长间隔。
    Future<(Map<String, SrsCardHistory>, int us)> timed(
      Future<Map<String, SrsCardHistory>> Function() body,
    ) async {
      int longest = 0;
      final Stopwatch gap = Stopwatch()..start();
      final Timer ticks = Timer.periodic(const Duration(milliseconds: 1), (_) {
        longest = max(longest, gap.elapsedMicroseconds);
        gap.reset();
      });
      final Map<String, SrsCardHistory> out = await body();
      longest = max(longest, gap.elapsedMicroseconds);
      ticks.cancel();
      return (out, longest);
    }

    await s.histories(cardIds.take(1)); // 起 worker。
    final (Map<String, SrsCardHistory> got, int busy) = await timed(
      () => s.histories(cardIds),
    );
    final (Map<String, SrsCardHistory> want, int legacyBusy) = await timed(
      () => legacyHistories(s, cardIds),
    );
    expect(got.keys, cardIds);
    expect(got.values.first.effective, hasLength(kReviews));
    for (final String cid in cardIds) {
      expect(got[cid]!.toWire(), want[cid]!.toWire());
    }
    // ignore: avoid_print
    print(
      'BENCH($kCards cards × $kReviews logs): histories 占住调用方最长 '
      'new=$busyµs old=$legacyBusyµs',
    );
    // 旧路径在同一台机器、同一批数据上就地解码，是它的参照，不写死毫秒数。
    expect(busy, lessThan(legacyBusy ~/ 2));
  });

  test('大牌组（1000 卡）耗时对比：新聚合命令显著减少往返与耗时', () async {
    const int kCards = 1000;
    final SrsDbStore s = await open();
    final String rootName = (await s.deckTree()).fullName(s.defaultDeckId);
    final String exprField = srsLapisFieldId(_kProfile, 'Expression');

    final List<String> cardIds = <String>[];
    for (int i = 0; i < kCards; i++) {
      nowMs += 100;
      final String nid = await s.createNote(
        noteTypeId: s.lapisNoteTypeId,
        fieldsById: <String, String>{exprField: 'w$i'},
      );
      cardIds.add((await s.cardsOfNote(nid)).single.id);
    }

    // 预热一次消除冷启动噪音。
    await s.newCardsInDeck(rootName);
    await legacyNewCardsInDeck(s, rootName);

    final Stopwatch swNew = Stopwatch()..start();
    final List<SrsNewCardEntry> newOut = await s.newCardsInDeck(rootName);
    swNew.stop();

    final Stopwatch swOld = Stopwatch()..start();
    final List<SrsNewCardEntry> oldOut = await legacyNewCardsInDeck(
      s,
      rootName,
    );
    swOld.stop();

    expect(newOut.length, kCards);
    expect(
      newOut.map((SrsNewCardEntry e) => e.card.id).toList(),
      oldOut.map((SrsNewCardEntry e) => e.card.id).toList(),
    );

    // histories 同样跑一次大批量对比（全部 1000 卡，都没有日志：只量往返；带日志的见上一条）。
    await s.histories(cardIds);
    await legacyHistories(s, cardIds);

    final Stopwatch swHistNew = Stopwatch()..start();
    final Map<String, SrsCardHistory> hNew = await s.histories(cardIds);
    swHistNew.stop();

    final Stopwatch swHistOld = Stopwatch()..start();
    final Map<String, SrsCardHistory> hOld = await legacyHistories(s, cardIds);
    swHistOld.stop();

    expect(hNew.length, kCards);
    expect(hOld.length, kCards);

    // 打印实测数据供 PR 描述引用。
    // ignore: avoid_print
    print(
      'BENCH($kCards cards): '
      'newCardsInDeck new=${swNew.elapsedMilliseconds}ms old=${swOld.elapsedMilliseconds}ms | '
      'histories new=${swHistNew.elapsedMilliseconds}ms old=${swHistOld.elapsedMilliseconds}ms',
    );
  });
}
