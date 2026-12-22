// 「重新定位新卡」（反馈 XUoTpFxTCT）：按位置查看、算计划（对照 Anki sort_cards）、只写新卡的位置、撤销还原。
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_core/fushi_core.dart' show SrsCardCacheRow;
import 'package:fushi_engine/srs/srs_browse.dart';
import 'package:fushi_engine/srs/srs_browse_ops.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_reposition.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart';

const String kProfile = '01928c3e-0000-7000-8000-0000000000c9';

SrsCardCacheRow _card(String id, String note, int? position) => SrsCardCacheRow(
  id: id,
  profileUid: kProfile,
  noteId: note,
  templateId: 't',
  clozeOrd: 0,
  deckId: 'd',
  suspended: false,
  flag: 0,
  hidden: false,
  queue: SrsQueue.newCard.wire,
  scheduledDays: 0,
  reps: 0,
  lapses: 0,
  scheduler: 'fsrs6',
  noteCreatedAt: 0,
  newPosition: position,
);

SrsRepositionSource _source(
  List<SrsCardCacheRow> cards, {
  Map<String, int> others = const <String, int>{},
}) => SrsRepositionSource(
  cards: cards,
  skipped: 0,
  others: others,
  byFrequency: 0,
);

List<(String, int)> _after(SrsRepositionPlan p) => <(String, int)>[
  for (final SrsRepositionItem i in p.items) (i.cardId, i.after),
];

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('计划', () {
    test('起始 + 间隔 × 第几条笔记；同一条笔记的卡同一个位置；值没变的不写', () {
      final SrsRepositionPlan p = _source(<SrsCardCacheRow>[
        _card('a1', 'a', null),
        _card('b1', 'b', 15),
        _card('a2', 'a', 3),
        _card('c1', 'c', null),
      ]).plan(const SrsRepositionOptions(start: 10, step: 5));
      expect(_after(p), <(String, int)>[
        ('a1', 10),
        ('a2', 10),
        ('b1', 15),
        ('c1', 20),
      ]);
      expect(p.writes, <String, int>{'a1': 10, 'a2': 10, 'c1': 20});
    });

    test('后移只动位置 ≥ 起始的其它卡；不后移时报出会穿插几张', () {
      final SrsRepositionSource s = _source(
        <SrsCardCacheRow>[_card('a', 'a', null), _card('b', 'b', null)],
        others: <String, int>{'x': 1, 'y': 2, 'z': 9},
      );
      final SrsRepositionPlan plain = s.plan(
        const SrsRepositionOptions(start: 2, step: 3),
      );
      expect(plain.shifted, isEmpty);
      expect(plain.interleaved, 1);
      final SrsRepositionPlan shifted = s.plan(
        const SrsRepositionOptions(start: 2, step: 3, shiftExisting: true),
      );
      expect(shifted.shifted, <String, int>{'y': 8, 'z': 15});
      expect(shifted.interleaved, 0);
      expect(s.range, (1, 9));
    });

    test('随机：同一个种子同一个结果，位置仍是同一组', () {
      final SrsRepositionSource s = _source(<SrsCardCacheRow>[
        for (int i = 0; i < 20; i++) _card('c$i', 'n$i', null),
      ]);
      final SrsRepositionPlan a = s.plan(
        const SrsRepositionOptions(start: 0, randomSeed: 7),
      );
      final SrsRepositionPlan b = s.plan(
        const SrsRepositionOptions(start: 0, randomSeed: 7),
      );
      expect(_after(a), _after(b));
      expect(<String>[
        for (final SrsRepositionItem i in a.items) i.cardId,
      ], isNot(<String>[for (int i = 0; i < 20; i++) 'c$i']));
      expect(
        <int>[for (final SrsRepositionItem i in a.items) i.after],
        <int>[for (int i = 0; i < 20; i++) i],
      );
    });

    test('超出 32 位上限：标出，不许写', () {
      final SrsRepositionPlan p = _source(
        <SrsCardCacheRow>[_card('a', 'a', null)],
        others: <String, int>{'x': kSrsMaxNewPosition},
      ).plan(const SrsRepositionOptions(start: 0, shiftExisting: true));
      expect(p.outOfRange, isTrue);
    });
  });

  group('库', () {
    int t = 0;
    setUp(() => t = DateTime.utc(2026, 12, 22, 12).millisecondsSinceEpoch);

    Future<SrsDbStore> open() =>
        openTestStore(profileUid: kProfile, deviceId: 'a', now: () => t);

    Future<List<String>> addNotes(SrsDbStore s, List<String> words) async {
      final List<String> out = <String>[];
      for (final String w in words) {
        t += 1000;
        final String note = await s.createNote(
          noteTypeId: s.lapisNoteTypeId,
          fieldsById: <String, String>{
            srsLapisFieldId(kProfile, 'Expression'): w,
          },
        );
        out.add((await s.cardsOfNote(note)).single.id);
      }
      return out;
    }

    Future<List<(String, int?)>> byPosition(SrsDbStore s) async {
      final SrsBrowseSession session = SrsBrowseSession(s);
      final SrsBrowseResult r = await session.query(
        sort: const SrsBrowseSort(
          column: SrsBrowseSortColumn.position,
          ascending: true,
        ),
      );
      final List<(String, int?)> out = <(String, int?)>[
        for (final SrsBrowseRow row in await r.all())
          (row.cardId, row.position),
      ];
      await session.close();
      return out;
    }

    Future<String> positionDeck(SrsDbStore s) async {
      await s.editField(
        SrsEntityKind.deck,
        s.defaultDeckId,
        SrsFieldKeys.deckNewOrder,
        SrsNewCardOrder.position.wire,
      );
      return s.defaultDeckId;
    }

    test('重排后浏览按位置排与出卡一致；学过的卡跳过且复习记录不变；撤销整批还原', () async {
      final SrsDbStore s = await open();
      final List<String> c = await addNotes(s, <String>[
        '一',
        '二',
        '三',
        '四',
        '五',
      ]);
      final String deck = await positionDeck(s);
      await s.answer(c[4], 4);
      final SrsCardCacheRow learned = (await s.cardRow(c[4]))!;
      await s.setNewCardPositions(<String, int>{c[3]: 7});

      final SrsRepositionSource source = await loadSrsReposition(s, <String>[
        c[4],
        c[2],
        c[1],
      ]);
      expect(source.cards.map((SrsCardCacheRow r) => r.id), <String>[
        c[2],
        c[1],
      ]);
      expect(source.skipped, 1);
      expect(source.others, <String, int>{c[3]: 7});
      expect(source.byFrequency, 0);

      final SrsRepositionPlan plan = source.plan(
        const SrsRepositionOptions(start: 7, shiftExisting: true),
      );
      final SrsBatchOutcome out = await srsBatchReposition(s, plan);
      expect(out.changed, 3);
      expect(await byPosition(s), <(String, int?)>[
        (c[2], 7),
        (c[1], 8),
        (c[3], 9),
        (c[0], null),
        (c[4], null),
      ]);
      expect(await s.nextCard(deck), c[2]);
      final SrsCardCacheRow after = (await s.cardRow(c[4]))!;
      expect(after.toJson(), learned.toJson());

      final SrsBatchRevertResult undone = await out.revert!(s);
      expect(undone.complete, isTrue);
      expect(await byPosition(s), <(String, int?)>[
        (c[3], 7),
        (c[0], null),
        (c[1], null),
        (c[2], null),
        (c[4], null),
      ]);
    });

    test('预览之后学过的卡不写；牌组按词频出卡时数得出来', () async {
      final SrsDbStore s = await open();
      final List<String> c = await addNotes(s, <String>['一', '二']);
      final SrsRepositionSource source = await loadSrsReposition(s, c);
      expect(source.byFrequency, 2, reason: '新卡顺序缺省是按词频');
      await s.editField(
        SrsEntityKind.deck,
        s.defaultDeckId,
        SrsFieldKeys.deckNewOrder,
        SrsNewCardOrder.frequencyWaiting.wire,
      );
      expect(
        (await loadSrsReposition(s, <String>[
          for (final SrsCardCacheRow r in source.cards) r.id,
        ])).byFrequency,
        2,
        reason: '词频 + 等待同样不看有名次的卡的位置',
      );
      final SrsRepositionPlan plan = source.plan(
        const SrsRepositionOptions(start: 1),
      );
      await s.answer(c[0], 4);
      final SrsBatchOutcome out = await srsBatchReposition(s, plan);
      expect(out.changed, 1);
      final SrsEntityEdits edits = await s.entityEdits(
        SrsEntityKind.card,
        c[0],
      );
      expect(edits[SrsFieldKeys.cardNewPosition], isNull);
      expect((await s.cardRow(c[1]))!.newPosition, 2);
    });
  });
}
