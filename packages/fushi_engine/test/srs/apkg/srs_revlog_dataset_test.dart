// `.revlog`（anki.stats.Dataset）编码：黄金字节对照 prost（Anki 用的 protobuf 实现）+ 独立的线型解码往返。
//
// 黄金字节的来历：按 ankitects/anki proto/anki/stats.proto 写 prost 派生结构（与 prost-build 生成的一致：
// RevlogEntry{int64 id=1, int64 cid=2, int32 usn=3, uint32 button_chosen=4, int32 interval=5,
// int32 last_interval=6, uint32 ease_factor=7, uint32 taken_millis=8, ReviewKind review_kind=9}、
// CardEntry{int64 id=1, int64 note_id=2, int64 deck_id=3, uint32 template_idx=4, int64 notetype_id=5}、
// DeckEntry{int64 id=1, int64 parent_id=2, int64 preset_id=3}、
// Dataset{repeated revlogs=1, repeated cards=2, repeated decks=3, int64 next_day_at=4}），
// 用 prost 0.13 对 [_sample] 同样的值 `encode_to_vec()` 得到，且 `Dataset::decode` 往返相等。
import 'dart:typed_data';

import 'package:fushi_engine/srs/apkg/srs_revlog_dataset.dart';
import 'package:test/test.dart';

import 'revlog_dataset_decoder.dart';

const String _goldenHex =
    '0a1b0880c2e0a59033108507200328a8fbffffffffffffff0140c0a9070a210880b293f8'
    '90331085072001280330a8fbffffffffffffff0138c41340a01f48020a1d0880a2c6ca91'
    '3310ffffffffffffff07200428949d02300138940a480312130885071080d8b697863318'
    '0128e5d095ffbc31121d08ffffffffffffff07100718ffffffffffffff0f200228e6d095'
    'ffbc311a04080118011a1408ffffffffffffff0f100118ffffffffffffff0f20c0cef2c6'
    '06';

/// 覆盖：负的 int32（学习步的秒数间隔，10 字节 varint）、全 0 字段省略（usn / ease_factor / taken_millis /
/// template_idx / parent_id）、53 位大 id、各个 ReviewKind。
const AnkiDataset _sample = AnkiDataset(
  revlogs: <AnkiRevlogEntry>[
    AnkiRevlogEntry(
      id: 1756720800000,
      cid: 901,
      buttonChosen: 3,
      interval: -600,
      lastInterval: 0,
      easeFactor: 0,
      takenMillis: 120000,
      reviewKind: 0,
    ),
    AnkiRevlogEntry(
      id: 1756893600000,
      cid: 901,
      buttonChosen: 1,
      interval: 3,
      lastInterval: -600,
      easeFactor: 2500,
      takenMillis: 4000,
      reviewKind: 2,
    ),
    AnkiRevlogEntry(
      id: 1757066400000,
      cid: 4503599627370495,
      buttonChosen: 4,
      interval: 36500,
      lastInterval: 1,
      easeFactor: 1300,
      takenMillis: 0,
      reviewKind: 3,
    ),
  ],
  cards: <AnkiCardEntry>[
    AnkiCardEntry(
      id: 901,
      noteId: 1754006400000,
      deckId: 1,
      templateIdx: 0,
      notetypeId: 1700000000101,
    ),
    AnkiCardEntry(
      id: 4503599627370495,
      noteId: 7,
      deckId: 9007199254740991,
      templateIdx: 2,
      notetypeId: 1700000000102,
    ),
  ],
  decks: <AnkiDeckEntry>[
    AnkiDeckEntry(id: 1, parentId: 0, presetId: 1),
    AnkiDeckEntry(
      id: 9007199254740991,
      parentId: 1,
      presetId: 9007199254740991,
    ),
  ],
  nextDayAt: 1759291200,
);

String _hex(Uint8List b) =>
    b.map((int x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  test('与 prost 编出的黄金字节逐字节相同', () {
    expect(_hex(_sample.encode()), _goldenHex);
  });

  test('线型解码往返：每个字段都回到原值', () {
    final DecodedDataset d = decodeRevlogDataset(_sample.encode());
    expect(d.nextDayAt, _sample.nextDayAt);
    expect(d.revlogs, hasLength(3));
    for (int i = 0; i < 3; i++) {
      final AnkiRevlogEntry a = _sample.revlogs[i];
      expect(d.revlogs[i], <int, int>{
        1: a.id,
        2: a.cid,
        3: 0,
        4: a.buttonChosen,
        5: a.interval,
        6: a.lastInterval,
        7: a.easeFactor,
        8: a.takenMillis,
        9: a.reviewKind,
      });
    }
    expect(d.cards, <Map<int, int>>[
      for (final AnkiCardEntry c in _sample.cards)
        <int, int>{
          1: c.id,
          2: c.noteId,
          3: c.deckId,
          4: c.templateIdx,
          5: c.notetypeId,
        },
    ]);
    expect(d.decks, <Map<int, int>>[
      for (final AnkiDeckEntry k in _sample.decks)
        <int, int>{1: k.id, 2: k.parentId, 3: k.presetId},
    ]);
  });

  test('空数据集只有 next_day_at；全空时是零字节', () {
    expect(
      _hex(
        const AnkiDataset(
          revlogs: <AnkiRevlogEntry>[],
          cards: <AnkiCardEntry>[],
          decks: <AnkiDeckEntry>[],
          nextDayAt: 1,
        ).encode(),
      ),
      '2001',
    );
    expect(
      const AnkiDataset(
        revlogs: <AnkiRevlogEntry>[],
        cards: <AnkiCardEntry>[],
        decks: <AnkiDeckEntry>[],
        nextDayAt: 0,
      ).encode(),
      isEmpty,
    );
  });

  test('超出字段值域的钳到边界', () {
    final DecodedDataset d = decodeRevlogDataset(
      const AnkiDataset(
        revlogs: <AnkiRevlogEntry>[
          AnkiRevlogEntry(
            id: 1,
            cid: 2,
            buttonChosen: 3,
            interval: 1 << 40,
            lastInterval: -(1 << 40),
            easeFactor: -5,
            takenMillis: 1 << 40,
            reviewKind: 1,
          ),
        ],
        cards: <AnkiCardEntry>[],
        decks: <AnkiDeckEntry>[],
        nextDayAt: 9,
      ).encode(),
    );
    expect(d.revlogs.single[5], 0x7fffffff);
    expect(d.revlogs.single[6], -0x80000000);
    expect(d.revlogs.single[7], 0);
    expect(d.revlogs.single[8], 0xffffffff);
  });
}
