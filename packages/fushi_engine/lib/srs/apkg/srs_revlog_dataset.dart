/// Anki 研究数据集（`.revlog`）的 protobuf 编码：`anki.stats.Dataset`。
///
/// 与 Anki 的 `Collection::export_dataset`（ankitects/anki `rslib/src/scheduler/fsrs/params.rs`）写出的文件
/// 同一格式：文件内容就是 `Dataset.encode_to_vec()` 的字节，没有额外文件头。消息定义抄自
/// `proto/anki/stats.proto`（字段号、类型一字不改）：
///
/// ```proto
/// message RevlogEntry {
///   int64 id = 1; int64 cid = 2; int32 usn = 3; uint32 button_chosen = 4; int32 interval = 5;
///   int32 last_interval = 6; uint32 ease_factor = 7; uint32 taken_millis = 8; ReviewKind review_kind = 9;
/// }
/// message CardEntry { int64 id = 1; int64 note_id = 2; int64 deck_id = 3; uint32 template_idx = 4; int64 notetype_id = 5; }
/// message DeckEntry { int64 id = 1; int64 parent_id = 2; int64 preset_id = 3; }
/// message Dataset { repeated RevlogEntry revlogs = 1; repeated CardEntry cards = 2; repeated DeckEntry decks = 3; int64 next_day_at = 4; }
/// ```
///
/// 编码与 prost（Anki 用的 protobuf 实现）逐字节相同：proto3 标量取默认值（0）时不写、字段按字段号升序、
/// 负的 int32 / int64 按 64 位补码写 10 字节 varint。只有编码：数据集只出不进（捐赠上传）。
/// 编码放 Dart 不放 Rust：行数据由 Dart 导出器按 Fushi→Anki 映射算出（srs_apkg_export.dart），这里只是
/// 几十行的线性序列化，放到 Rust 反而要把每行再跨一次 FFI。
library;

import 'dart:typed_data';

/// `anki.stats.RevlogEntry`。各字段语义同 Anki revlog 表（`interval` / `lastInterval` 负数 = 秒）。
final class AnkiRevlogEntry {
  const AnkiRevlogEntry({
    required this.id,
    required this.cid,
    required this.buttonChosen,
    required this.interval,
    required this.lastInterval,
    required this.easeFactor,
    required this.takenMillis,
    required this.reviewKind,
    this.usn = 0,
  });

  /// 复习时刻（毫秒），同 revlog.id。
  final int id;
  final int cid;

  /// Anki 的数据集导出恒写 0。
  final int usn;

  /// 评分 1–4；手动改期 0。
  final int buttonChosen;
  final int interval;
  final int lastInterval;

  /// 难度系数（千分比，2500 = 250%）；新卡 / 手动改期 0。
  final int easeFactor;
  final int takenMillis;

  /// `ReviewKind`：0 学习 / 1 复习 / 2 重学 / 3 筛选 / 4 手动 / 5 重排（同 revlog.type）。
  final int reviewKind;
}

/// `anki.stats.CardEntry`。
final class AnkiCardEntry {
  const AnkiCardEntry({
    required this.id,
    required this.noteId,
    required this.deckId,
    required this.templateIdx,
    required this.notetypeId,
  });

  final int id;
  final int noteId;
  final int deckId;
  final int templateIdx;
  final int notetypeId;
}

/// `anki.stats.DeckEntry`。
final class AnkiDeckEntry {
  const AnkiDeckEntry({
    required this.id,
    required this.parentId,
    required this.presetId,
  });

  final int id;

  /// 直接父牌组 id；顶层牌组 0。
  final int parentId;
  final int presetId;
}

/// `anki.stats.Dataset`。
final class AnkiDataset {
  const AnkiDataset({
    required this.revlogs,
    required this.cards,
    required this.decks,
    required this.nextDayAt,
  });

  final List<AnkiRevlogEntry> revlogs;
  final List<AnkiCardEntry> cards;
  final List<AnkiDeckEntry> decks;

  /// 「今天」之后那一天的开始时刻（秒）。
  final int nextDayAt;

  /// `Dataset.encode_to_vec()` 的字节。
  Uint8List encode() {
    final _ProtoWriter out = _ProtoWriter();
    final _ProtoWriter msg = _ProtoWriter();
    for (final AnkiRevlogEntry r in revlogs) {
      msg
        ..clear()
        ..int64(1, r.id)
        ..int64(2, r.cid)
        ..int32(3, r.usn)
        ..uint32(4, r.buttonChosen)
        ..int32(5, r.interval)
        ..int32(6, r.lastInterval)
        ..uint32(7, r.easeFactor)
        ..uint32(8, r.takenMillis)
        ..int32(9, r.reviewKind);
      out.message(1, msg);
    }
    for (final AnkiCardEntry c in cards) {
      msg
        ..clear()
        ..int64(1, c.id)
        ..int64(2, c.noteId)
        ..int64(3, c.deckId)
        ..uint32(4, c.templateIdx)
        ..int64(5, c.notetypeId);
      out.message(2, msg);
    }
    for (final AnkiDeckEntry d in decks) {
      msg
        ..clear()
        ..int64(1, d.id)
        ..int64(2, d.parentId)
        ..int64(3, d.presetId);
      out.message(3, msg);
    }
    out.int64(4, nextDayAt);
    return out.takeBytes();
  }
}

/// 最小的 protobuf 写入器（只有本文件用到的 varint 与长度定界两种线型）。
class _ProtoWriter {
  Uint8List _buf = Uint8List(256);
  int _len = 0;

  static const int _int32Min = -0x80000000;
  static const int _int32Max = 0x7fffffff;
  static const int _uint32Max = 0xffffffff;

  void clear() => _len = 0;

  void _ensure(int extra) {
    if (_len + extra <= _buf.length) return;
    int cap = _buf.length * 2;
    while (cap < _len + extra) {
      cap *= 2;
    }
    _buf = Uint8List(cap)..setRange(0, _len, _buf);
  }

  /// 无符号 64 位 varint（负数按补码，恰好 10 字节）。
  void _varint(int v) {
    _ensure(10);
    int x = v;
    while (x < 0 || x > 0x7f) {
      _buf[_len++] = (x & 0x7f) | 0x80;
      x = x >>> 7;
    }
    _buf[_len++] = x;
  }

  void _tag(int field, int wireType) => _varint((field << 3) | wireType);

  void int64(int field, int v) {
    if (v == 0) return;
    _tag(field, 0);
    _varint(v);
  }

  /// 超出 int32 的值钳到边界（字段类型的值域；Fushi 的间隔 / 类型都远在范围内）。
  void int32(int field, int v) =>
      int64(field, v.clamp(_int32Min, _int32Max).toInt());

  /// 负数写 0、超出 uint32 的钳到上限（同上：值域约束，不是数据修补）。
  void uint32(int field, int v) => int64(field, v.clamp(0, _uint32Max).toInt());

  void message(int field, _ProtoWriter m) {
    _tag(field, 2);
    _varint(m._len);
    _ensure(m._len);
    _buf.setRange(_len, _len + m._len, m._buf);
    _len += m._len;
  }

  Uint8List takeBytes() => Uint8List.sublistView(_buf, 0, _len);
}
