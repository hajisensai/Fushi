// 测试用的 `anki.stats.Dataset` 解码器：按 protobuf 线型独立实现（不复用 lib 里的编码器），
// 子消息解成「字段号 → 值」（proto3 省略的字段补 0），供往返与导出内容核对。
import 'dart:typed_data';

/// 解出的数据集：revlogs（字段 1–9）、cards（1–5）、decks（1–3）、next_day_at。
class DecodedDataset {
  DecodedDataset(this.revlogs, this.cards, this.decks, this.nextDayAt);

  final List<Map<int, int>> revlogs;
  final List<Map<int, int>> cards;
  final List<Map<int, int>> decks;
  final int nextDayAt;
}

class _Reader {
  _Reader(this.b, [this.pos = 0, int? end]) : end = end ?? b.length;

  final Uint8List b;
  int pos;
  final int end;

  bool get done => pos >= end;

  int varint() {
    int v = 0;
    int shift = 0;
    while (true) {
      if (pos >= end) throw const FormatException('truncated varint');
      final int x = b[pos++];
      v |= (x & 0x7f) << shift;
      if (x < 0x80) return v;
      shift += 7;
      if (shift > 63) throw const FormatException('varint too long');
    }
  }
}

/// 子消息：只有 varint 字段（这三种消息都是）。int32 字段的负数是 10 字节补码 varint，读出即为负的 int。
Map<int, int> _scalars(Uint8List b, int start, int end, int fieldCount) {
  final Map<int, int> out = <int, int>{
    for (int i = 1; i <= fieldCount; i++) i: 0,
  };
  final _Reader r = _Reader(b, start, end);
  while (!r.done) {
    final int tag = r.varint();
    if (tag & 7 != 0) throw FormatException('unexpected wire type in $tag');
    final int field = tag >> 3;
    if (field < 1 || field > fieldCount) {
      throw FormatException('unknown field $field');
    }
    out[field] = r.varint();
  }
  return out;
}

DecodedDataset decodeRevlogDataset(Uint8List b) {
  final List<Map<int, int>> revlogs = <Map<int, int>>[];
  final List<Map<int, int>> cards = <Map<int, int>>[];
  final List<Map<int, int>> decks = <Map<int, int>>[];
  int nextDayAt = 0;
  final _Reader r = _Reader(b);
  while (!r.done) {
    final int tag = r.varint();
    final int field = tag >> 3;
    final int wire = tag & 7;
    if (field == 4 && wire == 0) {
      nextDayAt = r.varint();
      continue;
    }
    if (wire != 2) throw FormatException('unexpected tag $tag');
    final int len = r.varint();
    final int start = r.pos;
    r.pos += len;
    if (r.pos > b.length) throw const FormatException('truncated message');
    switch (field) {
      case 1:
        revlogs.add(_scalars(b, start, r.pos, 9));
      case 2:
        cards.add(_scalars(b, start, r.pos, 5));
      case 3:
        decks.add(_scalars(b, start, r.pos, 3));
      default:
        throw FormatException('unknown field $field');
    }
  }
  return DecodedDataset(revlogs, cards, decks, nextDayAt);
}
