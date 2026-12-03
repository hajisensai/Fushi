// fushi-ext（Fushi 导出 Anki 包时附带的完整日志与设置）的读取端。
//
// 以前导入把整条 fushi-ext 一次 jsonDecode 成对象图、再在 UI isolate 上把每条日志建成 SrsReviewLog，
// 并且一直留到导入结束（BUG-5750）：真实包里日志动辄几十万条、几百 MB，对象图峰值 3～4 GB，
// 「不含学习进度」导入根本用不到它们照样全建；巨大的常驻堆还让 UI isolate 的每次 GC 都变慢，导入全程卡顿。
//
// 现在：后台 isolate 里只按字节扫一遍 JSON 结构（[_JsonScan]），小部分（牌组设置 / 笔记出处 / 笔记创建时刻）
// 照常解码；日志部分（logs / logCards / revlogIds，占绝大多数字节）只在调用方要日志时才处理，而且不建对象图：
// 只建一张「卡 → 日志字节区间」的紧凑索引（几个 TypedData 列），导入到哪张卡、才从文件里读出那张卡的几条日志解码。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_srs/fushi_srs.dart' show SrsIds, SrsReviewLog;

import 'package:fushi_engine/srs/apkg/srs_apkg_common.dart';

/// 解析好的 fushi-ext。条目存在就有这个对象；[usable] 为 false（format 不认识 / 版本比本机新）时导入不读其中任何内容。
final class SrsFushiExt {
  SrsFushiExt._({
    required this.usable,
    required this.profileUid,
    required this.decks,
    required this.notes,
    required this.noteCreatedAt,
    required this.logs,
  });

  /// format 是 [srsFushiExtFormat] 且版本不高于 [srsFushiExtVersion]。
  final bool usable;

  /// 导出方的 profile。
  final String? profileUid;

  /// 牌组全名 → 牌组设置原值（`decks[].values`）。
  final Map<String, Map<String, Object?>> decks;

  /// 笔记 guid → 出处（`notes`，[SrsSourceRef] 的 JSON）。
  final Map<String, Object?> notes;

  /// 笔记 guid → 创建时刻毫秒（`noteCreatedAt`）。
  final Map<String, int> noteCreatedAt;

  /// 日志索引；解析时没要日志（不含学习进度的导入）为 null。
  final SrsFushiExtLogs? logs;

  /// 从 fushi-ext 的 JSON 字节解析（同步、纯 CPU：放后台 isolate 里调）。
  ///
  /// [withLogs]：要不要处理日志三项（logs / logCards / revlogIds）。要的话 [logSource] 是之后按卡读日志字节的来源，
  /// 它的字节必须与 [bytes] 完全相同（文件版：[bytes] 就是从这个文件读出来的）。
  ///
  /// JSON 不合法（含日志元素不是合法 JSON）抛 [FormatException]。
  /// Valid JSON with a non-object root is treated as an absent extension.
  static SrsFushiExt? parse(
    Uint8List bytes, {
    required bool withLogs,
    SrsFushiExtLogSource? logSource,
  }) {
    final _JsonScan scan = _JsonScan(bytes);
    final Map<String, (int, int)>? top = scan.topLevel();
    if (top == null) return null;
    Object? decodeKey(String key) {
      final (int, int)? r = top[key];
      return r == null ? null : scan.decode(r.$1, r.$2);
    }

    final Object? format = decodeKey('format');
    final Object? version = decodeKey('version');
    final bool usable =
        format == srsFushiExtFormat &&
        version is int &&
        version <= srsFushiExtVersion;
    if (!usable) {
      return SrsFushiExt._(
        usable: false,
        profileUid: null,
        decks: const <String, Map<String, Object?>>{},
        notes: const <String, Object?>{},
        noteCreatedAt: const <String, int>{},
        logs: null,
      );
    }
    final Object? uid = decodeKey('profileUid');
    final Map<String, Map<String, Object?>> decks =
        <String, Map<String, Object?>>{};
    final Object? d = decodeKey('decks');
    if (d is List) {
      for (final Object? e in d) {
        if (e is Map && e['name'] is String) {
          final Object? values = e['values'];
          decks[e['name']! as String] = values is Map
              ? values.cast<String, Object?>()
              : <String, Object?>{};
        }
      }
    }
    final Object? n = decodeKey('notes');
    final Map<String, int> created = <String, int>{};
    final Object? c = decodeKey('noteCreatedAt');
    if (c is Map) {
      for (final MapEntry<Object?, Object?> e in c.entries) {
        if (e.key is String && e.value is int) {
          created[e.key! as String] = e.value! as int;
        }
      }
    }
    return SrsFushiExt._(
      usable: true,
      profileUid: uid is String ? uid : null,
      decks: decks,
      notes: n is Map ? n.cast<String, Object?>() : <String, Object?>{},
      noteCreatedAt: created,
      logs: withLogs
          ? SrsFushiExtLogs._index(
              scan,
              top,
              logSource ?? SrsFushiExtLogSource.bytes(bytes),
            )
          : null,
    );
  }
}

/// 一条 fushi-ext 日志连同它在 fushi-ext 里的附带信息。
final class SrsFushiExtLog {
  const SrsFushiExtLog(this.log, {this.revlogId, required this.inLogCards});

  final SrsReviewLog log;

  /// `revlogIds[log.id]`：这条日志导出时写成的 revlog id（没有为 null）。
  final int? revlogId;

  /// `logCards` 里有这条日志（「更改笔记类型」继承来的前身卡日志）。
  final bool inLogCards;
}

/// 按卡读日志字节的来源。可随 [SrsFushiExt] 经 `Isolate.exit` 交回（只带路径 / 字节，句柄在用的那个 isolate 里才开）。
sealed class SrsFushiExtLogSource {
  const SrsFushiExtLogSource();

  /// 内存里的 fushi-ext（[SrsAnkiPackage.open] 解内存包时）。
  factory SrsFushiExtLogSource.bytes(Uint8List bytes) = _BytesSource;

  /// 解到工作目录里的 fushi-ext 文件（[SrsAnkiPackage.openFile]）：只按区间读，日志字节不常驻内存。
  factory SrsFushiExtLogSource.file(String path) = _FileSource;

  Future<Uint8List> read(int start, int length);

  Future<void> close();
}

final class _BytesSource extends SrsFushiExtLogSource {
  _BytesSource(this._bytes);
  final Uint8List _bytes;

  @override
  Future<Uint8List> read(int start, int length) async =>
      Uint8List.sublistView(_bytes, start, start + length);

  @override
  Future<void> close() async {}
}

final class _FileSource extends SrsFushiExtLogSource {
  _FileSource(this._path);
  final String _path;
  RandomAccessFile? _raf;

  @override
  Future<Uint8List> read(int start, int length) async {
    final RandomAccessFile raf = _raf ??= await File(_path).open();
    await raf.setPosition(start);
    final Uint8List out = await raf.read(length);
    if (out.length != length) {
      throw FormatException('fushi-ext: truncated log at $start');
    }
    return out;
  }

  @override
  Future<void> close() async {
    final RandomAccessFile? raf = _raf;
    _raf = null;
    await raf?.close();
  }
}

/// fushi-ext 日志的紧凑索引：按「包里的 Anki 卡 id」分组、组内保持 `logs` 原顺序。每条日志只记字节区间与两项附带信息，
/// 不建对象；[forCard] 时才读出那张卡的日志解码。
final class SrsFushiExtLogs {
  SrsFushiExtLogs._(
    this._source,
    this._cards,
    this._starts,
    this._lengths,
    this._revlogs,
    this._flags,
    this.allRevlogIds,
  );

  final SrsFushiExtLogSource _source;

  /// 每条日志归的 Anki 卡 id（升序；同卡内按 `logs` 原顺序）。
  final Int64List _cards;
  final Int64List _starts;
  final Int32List _lengths;
  final Int64List _revlogs;

  /// bit0：有 revlogId；bit1：在 logCards 里。
  final Uint8List _flags;

  /// `revlogIds` 的全部值（升序去重）：已删除卡的 revlog 判重用（[contains] 二分）。
  final Int64List allRevlogIds;

  /// 日志条数。
  int get length => _cards.length;

  /// `revlogIds` 里有没有 [revlogId] 这个值。
  bool containsRevlogId(int revlogId) {
    int lo = 0;
    int hi = allRevlogIds.length - 1;
    while (lo <= hi) {
      final int mid = (lo + hi) >> 1;
      final int v = allRevlogIds[mid];
      if (v == revlogId) return true;
      if (v < revlogId) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return false;
  }

  /// [ankiCardId] 那组日志在索引里的 [起, 止)。
  (int, int) _rangeOf(int ankiCardId) {
    int lo = 0;
    int hi = _cards.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (_cards[mid] < ankiCardId) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    int to = lo;
    while (to < _cards.length && _cards[to] == ankiCardId) {
      to++;
    }
    return (lo, to);
  }

  /// Anki 卡 [ankiCardId] 有几条 fushi-ext 日志（只查索引，不读不解；进度的工作量估算用）。
  int countForCard(int ankiCardId) {
    final (int from, int to) = _rangeOf(ankiCardId);
    return to - from;
  }

  /// Anki 卡 [ankiCardId] 的全部 fushi-ext 日志（`logs` 原顺序）。
  Future<List<SrsFushiExtLog>> forCard(int ankiCardId) async {
    final (int from, int to) = _rangeOf(ankiCardId);
    if (from == to) return const <SrsFushiExtLog>[];
    // 同卡的日志在 `logs` 里通常相邻（导出按卡写）：一次读出覆盖它们的整段，再逐条切片解码。
    int lowest = _starts[from];
    int highest = _starts[from] + _lengths[from];
    for (int i = from + 1; i < to; i++) {
      if (_starts[i] < lowest) lowest = _starts[i];
      final int end = _starts[i] + _lengths[i];
      if (end > highest) highest = end;
    }
    final List<SrsFushiExtLog> out = <SrsFushiExtLog>[];
    if (highest - lowest <= _kCoalesceBytes) {
      final Uint8List span = await _source.read(lowest, highest - lowest);
      for (int i = from; i < to; i++) {
        final int s = _starts[i] - lowest;
        out.add(_entry(i, Uint8List.sublistView(span, s, s + _lengths[i])));
      }
    } else {
      for (int i = from; i < to; i++) {
        out.add(_entry(i, await _source.read(_starts[i], _lengths[i])));
      }
    }
    return out;
  }

  /// 一张卡的日志跨度不超过它就一次读出（导出按卡相邻写，几十条日志也就几十 KB）。
  static const int _kCoalesceBytes = 1 << 20;

  SrsFushiExtLog _entry(int i, Uint8List element) {
    final Object? j = jsonDecode(utf8.decode(element));
    return SrsFushiExtLog(
      SrsReviewLog.fromJson(
        (j! as Map<Object?, Object?>).cast<String, Object?>(),
      ),
      revlogId: _flags[i] & 1 != 0 ? _revlogs[i] : null,
      inLogCards: _flags[i] & 2 != 0,
    );
  }

  /// 关闭按卡读的文件句柄（导入结束、删工作目录之前）。
  Future<void> close() => _source.close();

  static SrsFushiExtLogs _index(
    _JsonScan scan,
    Map<String, (int, int)> top,
    SrsFushiExtLogSource source,
  ) {
    // logCards / revlogIds 各几十万项：后台 isolate 里临时解成 Map，建完索引就丢。
    final Map<String, int> logCards = <String, int>{};
    final Object? lc = top['logCards'] == null
        ? null
        : scan.decode(top['logCards']!.$1, top['logCards']!.$2);
    if (lc is Map) {
      for (final MapEntry<Object?, Object?> e in lc.entries) {
        if (e.value is int) logCards['${e.key}'] = e.value! as int;
      }
    }
    final Map<String, int> revlogIds = <String, int>{};
    final Object? ri = top['revlogIds'] == null
        ? null
        : scan.decode(top['revlogIds']!.$1, top['revlogIds']!.$2);
    if (ri is Map) {
      for (final MapEntry<Object?, Object?> e in ri.entries) {
        if (e.value is int) revlogIds['${e.key}'] = e.value! as int;
      }
    }
    final List<int> allRevlogs = revlogIds.values.toSet().toList()..sort();

    // 逐条日志：只解一次拿 id / 卡，建完 SrsReviewLog 就丢（与以前同一个校验：坏日志让整个包判坏）。
    final List<int> starts = <int>[];
    final List<int> lengths = <int>[];
    final List<String> ids = <String>[];
    final List<String> cardUuids = <String>[];
    final (int, int)? logsRange = top['logs'];
    if (logsRange != null && scan.isArray(logsRange.$1)) {
      for (final (int s, int e) in scan.arrayElements(logsRange.$1)) {
        final Object? j = scan.decode(s, e);
        if (j is! Map) continue;
        final SrsReviewLog l = SrsReviewLog.fromJson(j.cast<String, Object?>());
        starts.add(s);
        lengths.add(e - s);
        ids.add(l.id);
        cardUuids.add(l.cardId);
      }
    }
    // 没在 logCards 里的日志按自己的卡 UUID 派生 Anki 卡 id（与导出同一套 [SrsIds.ankiNumericId]）；整批一次 FFI。
    final List<String> unique = cardUuids.toSet().toList();
    final List<int> uniqueIds = unique.isEmpty
        ? const <int>[]
        : SrsIds.ankiNumericIds(unique);
    final Map<String, int> numericOf = <String, int>{
      for (int i = 0; i < unique.length; i++) unique[i]: uniqueIds[i],
    };
    final int n = starts.length;
    final List<int> cardOf = List<int>.filled(n, 0);
    for (int i = 0; i < n; i++) {
      cardOf[i] = logCards[ids[i]] ?? numericOf[cardUuids[i]]!;
    }
    // 按卡排序、同卡保持原顺序。
    final List<int> order = List<int>.generate(n, (int i) => i)
      ..sort((int a, int b) {
        final int c = cardOf[a].compareTo(cardOf[b]);
        return c != 0 ? c : a.compareTo(b);
      });
    final Int64List cards = Int64List(n);
    final Int64List st = Int64List(n);
    final Int32List len = Int32List(n);
    final Int64List revs = Int64List(n);
    final Uint8List flags = Uint8List(n);
    for (int k = 0; k < n; k++) {
      final int i = order[k];
      cards[k] = cardOf[i];
      st[k] = starts[i];
      len[k] = lengths[i];
      final int? r = revlogIds[ids[i]];
      if (r != null) revs[k] = r;
      flags[k] = (r != null ? 1 : 0) | (logCards.containsKey(ids[i]) ? 2 : 0);
    }
    return SrsFushiExtLogs._(
      source,
      cards,
      st,
      len,
      revs,
      flags,
      Int64List.fromList(allRevlogs),
    );
  }
}

/// 只认 JSON 结构的字节扫描：找出顶层对象各键的值区间、数组的各元素区间，不建任何值。结构字符全是 ASCII，
/// UTF-8 多字节序列的每个字节都 ≥ 0x80，按字节扫不会误认。不合法时抛 [FormatException]。
final class _JsonScan {
  _JsonScan(this._b);

  final Uint8List _b;

  static const int _quote = 0x22;
  static const int _backslash = 0x5C;
  static const int _lbrace = 0x7B;
  static const int _rbrace = 0x7D;
  static const int _lbracket = 0x5B;
  static const int _rbracket = 0x5D;
  static const int _comma = 0x2C;
  static const int _colon = 0x3A;

  Never _fail(String what, int at) =>
      throw FormatException('fushi-ext: $what', null, at);

  int _ws(int i) {
    while (i < _b.length) {
      final int c = _b[i];
      if (c != 0x20 && c != 0x09 && c != 0x0A && c != 0x0D) break;
      i++;
    }
    return i;
  }

  int _at(int i) => i < _b.length ? _b[i] : -1;

  bool _digit(int c) => c >= 0x30 && c <= 0x39;

  int _string(int i) {
    while (++i < _b.length) {
      final int c = _b[i];
      if (c == _quote) return i + 1;
      if (c < 0x20) _fail('control character in string', i);
      if (c == _backslash) {
        final int escape = _at(++i);
        if (escape == 0x75) {
          for (int n = 0; n < 4; n++) {
            final int hex = _at(++i);
            if (!_digit(hex) &&
                !(hex >= 0x41 && hex <= 0x46) &&
                !(hex >= 0x61 && hex <= 0x66)) {
              _fail('invalid Unicode escape', i);
            }
          }
        } else if (escape < 0 ||
            !r'"\/bfnrt'.contains(String.fromCharCode(escape))) {
          _fail('invalid escape', i);
        }
      } else if (c >= 0x80) {
        // Validate UTF-8 without materializing the skipped string. The first
        // continuation also rules out overlong encodings and surrogate values.
        if (c < 0xC2 || c > 0xF4) _fail('invalid UTF-8', i);
        final int count = c < 0xE0 ? 1 : (c < 0xF0 ? 2 : 3);
        final int first = _at(i + 1);
        if ((c == 0xE0 && first < 0xA0) ||
            (c == 0xED && first > 0x9F) ||
            (c == 0xF0 && first < 0x90) ||
            (c == 0xF4 && first > 0x8F)) {
          _fail('invalid UTF-8', i);
        }
        for (int n = 0; n < count; n++) {
          if ((_at(++i) & 0xC0) != 0x80) _fail('invalid UTF-8', i);
        }
      }
    }
    _fail('unterminated string', i);
  }

  int _literal(int i, String literal) {
    for (int n = 0; n < literal.length; n++) {
      if (_at(i + n) != literal.codeUnitAt(n)) _fail('invalid literal', i);
    }
    return i + literal.length;
  }

  int _digits(int i) {
    if (!_digit(_at(i))) _fail('expected digit', i);
    do {
      i++;
    } while (_digit(_at(i)));
    return i;
  }

  int _number(int i) {
    if (_at(i) == 0x2D) i++;
    i = _at(i) == 0x30 ? i + 1 : _digits(i);
    if (_at(i) == 0x2E) i = _digits(i + 1);
    final int exponent = _at(i);
    if (exponent == 0x45 || exponent == 0x65) {
      final int sign = _at(++i);
      if (sign == 0x2D || sign == 0x2B) i++;
      i = _digits(i);
    }
    return i;
  }

  /// After the opening object brace or a comma, skip its key and colon.
  int _member(int i) {
    if (_at(i) != _quote) _fail('expected a key', i);
    i = _ws(_string(i));
    if (_at(i) != _colon) _fail('expected ":"', i);
    return _ws(i + 1);
  }

  // Reused by successive values. Only nesting depth contributes to space,
  // even when skipping hundreds of thousands of review log objects.
  final List<int> _closers = <int>[];

  /// Validate one complete value and return its exclusive end offset.
  int _value(int i) {
    while (true) {
      final int c = _at(i);
      if (c == _lbrace || c == _lbracket) {
        final int close = c == _lbrace ? _rbrace : _rbracket;
        i = _ws(i + 1);
        if (_at(i) != close) {
          _closers.add(close);
          if (close == _rbrace) i = _member(i);
          continue;
        }
        i++;
      } else {
        i = switch (c) {
          _quote => _string(i),
          0x74 => _literal(i, 'true'),
          0x66 => _literal(i, 'false'),
          0x6E => _literal(i, 'null'),
          _ => _number(i),
        };
      }

      while (true) {
        if (_closers.isEmpty) return i;
        final int close = _closers.last;
        i = _ws(i);
        if (_at(i) == close) {
          _closers.removeLast();
          i++;
          continue;
        }
        if (_at(i) != _comma) _fail('expected comma or closing delimiter', i);
        i = _ws(i + 1);
        if (close == _rbrace) i = _member(i);
        break;
      }
    }
  }

  /// 顶层对象：键 → 值的 [起, 止) 区间（重复键后者为准，同 jsonDecode）。
  Map<String, (int, int)>? topLevel() {
    final Map<String, (int, int)> out = <String, (int, int)>{};
    // utf8.decode, used by the old importer, consumes an initial byte-order mark.
    final bool bom = _at(0) == 0xEF && _at(1) == 0xBB && _at(2) == 0xBF;
    int i = _ws(bom ? 3 : 0);
    if (_at(i) != _lbrace) {
      final int end = _ws(_value(i));
      if (end != _b.length) _fail('trailing data', end);
      return null;
    }
    i = _ws(i + 1);
    if (_at(i) != _rbrace) {
      while (true) {
        if (i >= _b.length || _b[i] != _quote) _fail('expected a key', i);
        final int ke = _string(i);
        final Object? key = decode(i, ke);
        i = _ws(ke);
        if (i >= _b.length || _b[i] != _colon) _fail('expected ":"', i);
        i = _ws(i + 1);
        final int vs = i;
        final int ve = _value(i);
        out[key! as String] = (vs, ve);
        i = _ws(ve);
        if (i < _b.length && _b[i] == _comma) {
          i = _ws(i + 1);
          continue;
        }
        if (i < _b.length && _b[i] == _rbrace) break;
        _fail('expected "," or "}"', i);
      }
    }
    if (_ws(i + 1) != _b.length) _fail('trailing data', i + 1);
    return out;
  }

  bool isArray(int at) => at < _b.length && _b[at] == _lbracket;

  /// 数组（[at] 是 `[`）的各元素区间。
  Iterable<(int, int)> arrayElements(int at) sync* {
    int i = _ws(at + 1);
    if (i < _b.length && _b[i] == _rbracket) return;
    while (true) {
      final int s = i;
      final int e = _value(i);
      yield (s, e);
      i = _ws(e);
      if (i < _b.length && _b[i] == _comma) {
        i = _ws(i + 1);
        continue;
      }
      if (i < _b.length && _b[i] == _rbracket) return;
      _fail('expected "," or "]"', i);
    }
  }

  /// 解码 [s, e) 这一段 JSON 值。
  Object? decode(int s, int e) =>
      jsonDecode(utf8.decode(Uint8List.sublistView(_b, s, e)));
}
