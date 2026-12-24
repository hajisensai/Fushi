/// 互联 JSON 报文体的**增量下行**：对端手上有一份旧正文，只发「怎么从它改成现在这份」。
///
/// ## 约定（可选新增，头名与形状只在本文件写一次）
///
/// - GET 带 [kBodyDeltaHeader]：值是手上那份正文的 ETag（没有就是 [kBodyDeltaNoBase]，
///   只表示「我会用增量」）。host 认得那份正文、且增量比整份小，就回 200 + 同名应答头
///   （值 = 基底 ETag），正文是 [BodyDelta] 的 JSON，`ETag` 仍是**新整份正文**的。其余
///   一律照旧回整份：不认识这个头的 host、不带这个头的 client 看到的都是旧行为。
/// - 聚合 PUT 带同一个头：host 在回执里附上「推完之后的正文」相对那份基底的增量，client
///   刚推上去的行用请求体里的区间指代，不原样发回（`AggregatePushReceipt.copy`）。
///
/// ## 变更记录（[BodyHistory]）
///
/// host 的变更序号是**从正文本身推出来的**，不是写库的地方记的：每次算出新正文，就拿它
/// 与上一份逐块比对，多出来的块记「第几版加的」，没了的块记「第几版删的」。所以不存在
/// 「某个写口忘了记」：本机写、对端推入、备份合并 / 还原、别的进程或后台 isolate 写、墓碑、
/// 整体重算，凡是让正文变了的都在下一次比对里。正文算没算新由各端点自己的失效判据管，与
/// 304 是同一个判据。
///
/// 记录只在内存里，跟着那条库连接走：host 重启、库换代之后没有任何旧版本，基底一律不
/// 认识，回整份。client 用应用结果的 ETag（整份正文的 SHA-256）逐次核对，记录里万一有错
/// （哈希相撞、块次序对调）当场发现、当场改要整份，不会带着错的正文往下走。
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_engine/sync/http_etag.dart' show weakContentEtag;
import 'package:fushi_engine/sync/remote_json.dart' show remoteJsonParser;

/// 请求头：手上那份正文的 ETag 或 [kBodyDeltaNoBase]；应答头：增量的基底 ETag。
const String kBodyDeltaHeader = 'X-Fushi-Body-Delta';

/// [kBodyDeltaHeader] 的「还没有基底」。
const String kBodyDeltaNoBase = '1';

/// 推清单（POST）时不要应答体的请求头与它的值（RFC 7240）：合并后的整份清单 client 从来
/// 不读，它的收敛在 GET 那一步。认得的 host 回 204，不认得的照旧回整份。
const String kPreferHeader = 'Prefer';
const String kPreferMinimal = 'return=minimal';

/// 逐块比对与核对要扫整份正文：正文小于这个字节数时整份重发更便宜。只约束在 host / client
/// 的主 isolate 上没有后台计算可搭便车的端点（设置快照、视频清单……）。
const int kBodyDeltaMinBytes = 100 * 1024;

/// 增量的一步。基底从头到尾恰好走完一遍（[BodyCopy] 与 [BodySkip] 的字节数之和 = 基底长度）。
sealed class BodyDeltaOp {
  const BodyDeltaOp();
}

/// 照抄基底接下来的 [length] 字节。
final class BodyCopy extends BodyDeltaOp {
  const BodyCopy(this.length);

  final int length;
}

/// 跳过基底接下来的 [length] 字节。
final class BodySkip extends BodyDeltaOp {
  const BodySkip(this.length);

  final int length;
}

/// 插入 [text]（UTF-8）。
final class BodyInsert extends BodyDeltaOp {
  const BodyInsert(this.text);

  final String text;
}

/// 插入本次请求体的一段字节（只出现在 PUT 的回执里）。
final class BodyPushed extends BodyDeltaOp {
  const BodyPushed(this.offset, this.length);

  final int offset;
  final int length;
}

/// 从一份旧正文到新正文的步骤。
///
/// JSON：`{"ops": [12345, -200, "插入", [起点, 长度], ...]}`（正数照抄、负数跳过）。
final class BodyDelta {
  const BodyDelta(this.ops);

  final List<BodyDeltaOp> ops;

  Map<String, Object?> toJson() => <String, Object?>{
    'ops': <Object?>[
      for (final BodyDeltaOp op in ops)
        switch (op) {
          BodyCopy(:final int length) => length,
          BodySkip(:final int length) => -length,
          BodyInsert(:final String text) => text,
          BodyPushed(:final int offset, :final int length) => <int>[
            offset,
            length,
          ],
        },
    ],
  };

  /// 形状不对（含不认识的步骤）返回 null。
  @remoteJsonParser
  static BodyDelta? fromJson(Object? json) {
    if (json is! Map) return null;
    final Object? raw = json['ops'];
    if (raw is! List) return null;
    final List<BodyDeltaOp> ops = <BodyDeltaOp>[];
    for (final Object? step in raw) {
      switch (step) {
        case final int n when n > 0:
          ops.add(BodyCopy(n));
        case final int n when n < 0:
          ops.add(BodySkip(-n));
        case final String text:
          ops.add(BodyInsert(text));
        case [final int offset, final int length]:
          ops.add(BodyPushed(offset, length));
        case _:
          return null;
      }
    }
    return BodyDelta(ops);
  }

  /// 增量报文体 → 步骤；不是合法 JSON / 形状不对返回 null。
  static BodyDelta? decode(Uint8List bytes) {
    try {
      return fromJson(jsonDecode(utf8.decode(bytes)));
    } on FormatException {
      return null;
    }
  }

  /// 从 [base] 改出新正文；步骤越界、没走完 [base]，或结果的内容 ETag 不是 [etag]，都
  /// 返回 null（调用方改要整份）。[pushed] 是这次请求推上去的报文体。
  Uint8List? apply(Uint8List base, {required String etag, Uint8List? pushed}) {
    // 对端给的步骤不可信：先把长度算一遍再分配，[BodyPushed] 不许把输出放大到没边。
    int at = 0;
    int size = 0;
    final int limit =
        math.max(base.length, pushed?.length ?? 0) * 2 + _maxGrowth;
    final List<Uint8List> parts = <Uint8List>[];
    for (final BodyDeltaOp op in ops) {
      switch (op) {
        case BodyCopy(:final int length):
          if (length > base.length - at) return null;
          parts.add(Uint8List.sublistView(base, at, at += length));
        case BodySkip(:final int length):
          if (length > base.length - at) return null;
          at += length;
        case BodyInsert(:final String text):
          parts.add(utf8.encode(text));
        case BodyPushed(:final int offset, :final int length):
          if (pushed == null ||
              offset < 0 ||
              length < 0 ||
              offset > pushed.length ||
              length > pushed.length - offset) {
            return null;
          }
          parts.add(Uint8List.sublistView(pushed, offset, offset + length));
      }
      if (parts.isNotEmpty && op is! BodySkip) size += parts.last.length;
      if (size > limit) return null;
    }
    if (at != base.length) return null;
    final Uint8List out = Uint8List(size);
    int o = 0;
    for (final Uint8List part in parts) {
      out.setAll(o, part);
      o += part.length;
    }
    return weakContentEtag(out) == etag ? out : null;
  }

  static const int _maxGrowth = 64 * 1024 * 1024;
}

/// 一份 JSON 正文切成的块：`[` 与每个 `}`（字符串之外）后面各切一刀，于是每个对象自成
/// 一块（`{行}` / `,{行}`），增删一行只动一块。切点只看局部语法，两份正文里相同的行切出
/// 相同的块。
final class _Chunks {
  _Chunks._(this.hashes, this.lengths);

  factory _Chunks.of(Uint8List body) {
    Int64List hashes = Int64List(256);
    Uint32List lengths = Uint32List(256);
    int count = 0;
    int start = 0;
    int hash = _fnvOffset;
    bool quoted = false;
    bool escaped = false;
    for (int i = 0; i < body.length; i++) {
      final int c = body[i];
      hash = (hash ^ c) * _fnvPrime;
      if (quoted) {
        if (escaped) {
          escaped = false;
        } else if (c == 0x5c) {
          escaped = true;
        } else if (c == 0x22) {
          quoted = false;
        }
        if (i + 1 < body.length) continue;
      } else if (c == 0x22) {
        quoted = true;
        if (i + 1 < body.length) continue;
      } else if (c != 0x7d && c != 0x5b && i + 1 < body.length) {
        continue;
      }
      if (count == hashes.length) {
        hashes = Int64List(count * 2)..setAll(0, hashes);
        lengths = Uint32List(count * 2)..setAll(0, lengths);
      }
      hashes[count] = hash;
      lengths[count++] = i + 1 - start;
      start = i + 1;
      hash = _fnvOffset;
    }
    return _Chunks._(
      Int64List.sublistView(hashes, 0, count),
      Uint32List.sublistView(lengths, 0, count),
    );
  }

  final Int64List hashes;
  final Uint32List lengths;

  int get length => hashes.length;
}

/// FNV-1a 64 位（按 `int` 回绕）。相撞只会让 client 的 ETag 核对失败、改要整份。
const int _fnvOffset = 0xcbf29ce484222325;
const int _fnvPrime = 0x100000001b3;

int _fnv(Uint8List bytes, int from, int to) {
  int hash = _fnvOffset;
  for (int i = from; i < to; i++) {
    hash = (hash ^ bytes[i]) * _fnvPrime;
  }
  return hash;
}

/// 一份正文的变更记录（见库注释）：全部块按次序排成一条，活着的块依次相连就是当前正文，
/// 删掉的块留在原位。第 N 版 = 「第 N 版或之前加的、第 N 版之后才删的」那些块，次序不变，
/// 所以任何一份还记得的旧正文都能与当前正文逐块对上，与期间出过多少版、谁在问无关。
///
/// 不可变；全是定长数组与字符串，可以直接在 isolate 之间传。
final class BodyHistory {
  const BodyHistory._(
    this._hashes,
    this._lengths,
    this._added,
    this._removed,
    this._etags,
    this._firstVersion,
  );

  /// 记得的旧版本最多这么多份。
  static const int maxVersions = 256;

  /// 删掉的块最多留这么多（活着的块更多时按活着的算），超了从最老的版本丢起。
  static const int minDeadChunks = 1024;

  final Int64List _hashes;
  final Uint32List _lengths;

  /// 每块在第几版加进来 / 删掉（0 = 还在）。版本号从 1 起。
  final Uint32List _added;
  final Uint32List _removed;

  /// 记得的版本的 ETag，第 i 个是第 `_firstVersion + i` 版，最后一个是当前正文。
  final List<String> _etags;
  final int _firstVersion;

  /// 当前正文的 ETag。
  String get etag => _etags.last;

  /// 还记不记得 [etag] 那份正文。
  bool knows(String etag) => _etags.contains(etag);

  /// 记得的版本数 / 留着的块数（含删掉的）。
  int get versions => _etags.length;
  int get chunks => _hashes.length;

  /// [previous] 之后又出了一版 [body]（ETag [etag]）。没有 [previous] 就从这一版开始记。
  static BodyHistory record(
    BodyHistory? previous,
    Uint8List body,
    String etag,
  ) {
    if (previous != null && previous.etag == etag) return previous;
    final _Chunks now = _Chunks.of(body);
    if (previous == null) {
      return BodyHistory._(
        now.hashes,
        now.lengths,
        Uint32List(now.length)..fillRange(0, now.length, 1),
        Uint32List(now.length),
        <String>[etag],
        1,
      );
    }
    return previous._next(now, etag);
  }

  BodyHistory _next(_Chunks now, String etag) {
    final int version = _firstVersion + _etags.length;
    final Uint32List live = Uint32List(_hashes.length);
    int liveCount = 0;
    for (int i = 0; i < _hashes.length; i++) {
      if (_removed[i] == 0) live[liveCount++] = i;
    }
    // 旧块 → 它在新正文里的位置（-1 = 没了），递增。
    final Int32List kept = _align(
      Int64List.fromList(<int>[
        for (int i = 0; i < liveCount; i++) _hashes[live[i]],
      ]),
      now.hashes,
    );

    // 记得到第几版：删掉的块太多、版本太多就从最老的丢起。
    final List<int> deaths = <int>[
      for (final int r in _removed)
        if (r != 0) r,
      for (final int k in kept)
        if (k < 0) version,
    ]..sort();
    final int spare = deaths.length - math.max(minDeadChunks, now.length);
    final int first = math.max(
      math.max(_firstVersion, version - maxVersions + 1),
      spare > 0 ? deaths[spare - 1] : 0,
    );

    final int capacity = _hashes.length + now.length;
    final Int64List hashes = Int64List(capacity);
    final Uint32List lengths = Uint32List(capacity);
    final Uint32List added = Uint32List(capacity);
    final Uint32List removed = Uint32List(capacity);
    int n = 0;
    int next = 0;
    int liveAt = 0;
    void insertUpTo(int end) {
      for (; next < end; next++) {
        hashes[n] = now.hashes[next];
        lengths[n] = now.lengths[next];
        added[n++] = version;
      }
    }

    for (int i = 0; i < _hashes.length; i++) {
      int gone = _removed[i];
      if (gone == 0) {
        final int to = kept[liveAt++];
        if (to < 0) {
          gone = version;
        } else {
          insertUpTo(to);
          next = to + 1;
        }
      }
      // 第 `gone` 版起就没了：只有更老的版本还用得着它。
      if (gone != 0 && gone <= first) continue;
      hashes[n] = _hashes[i];
      lengths[n] = _lengths[i];
      added[n] = _added[i];
      removed[n++] = gone;
    }
    insertUpTo(now.length);
    return BodyHistory._(
      Int64List.fromList(Int64List.sublistView(hashes, 0, n)),
      Uint32List.fromList(Uint32List.sublistView(lengths, 0, n)),
      Uint32List.fromList(Uint32List.sublistView(added, 0, n)),
      Uint32List.fromList(Uint32List.sublistView(removed, 0, n)),
      <String>[..._etags.skip(first - _firstVersion), etag],
      first,
    );
  }

  /// 从 [baseEtag] 那份正文到当前正文 [body] 的增量。不认识那份正文，或要插入的字节超过
  /// [maxInsert]（缺省是整份的一半）时返回 null，发整份。
  ///
  /// [pushed]：这次请求推上来的报文体，逐字节相同的块改用请求体里的区间指代，不计入插入。
  BodyDelta? deltaFrom(
    String baseEtag,
    Uint8List body, {
    Uint8List? pushed,
    int? maxInsert,
  }) {
    // 内容改回去过的话同一个 ETag 有好几版，正文相同，取最近的。
    final int slot = _etags.lastIndexOf(baseEtag);
    if (slot < 0) return null;
    final int base = _firstVersion + slot;
    final _PushedChunks? mine = pushed == null ? null : _PushedChunks(pushed);
    final int budget = maxInsert ?? body.length ~/ 2;
    int inserted = 0;
    final List<BodyDeltaOp> ops = <BodyDeltaOp>[];
    int copy = 0;
    int skip = 0;
    int insertFrom = -1;
    int insertTo = -1;
    (int, int)? ref;
    int at = 0;

    void flushBase() {
      if (copy > 0) ops.add(BodyCopy(copy));
      if (skip > 0) ops.add(BodySkip(skip));
      copy = skip = 0;
    }

    void flushNew() {
      if (insertFrom >= 0) {
        ops.add(
          BodyInsert(
            utf8.decode(Uint8List.sublistView(body, insertFrom, insertTo)),
          ),
        );
        insertFrom = insertTo = -1;
      }
      if (ref case (final int offset, final int length)) {
        ops.add(BodyPushed(offset, length));
        ref = null;
      }
    }

    void insert(int from, int to) {
      inserted += to - from;
      if (ref != null || insertTo != from) flushNew();
      if (insertFrom < 0) insertFrom = from;
      insertTo = to;
    }

    for (int i = 0; i < _hashes.length; i++) {
      final int length = _lengths[i];
      final int gone = _removed[i];
      if (_added[i] <= base) {
        if (gone != 0 && gone <= base) continue;
        flushNew();
        if (gone == 0) {
          if (skip > 0) flushBase();
          copy += length;
          at += length;
        } else {
          skip += length;
        }
        continue;
      }
      if (gone != 0) continue;
      flushBase();
      final int from = at;
      final int to = at += length;
      if (mine?.find(body, from, to) case (
        final int offset,
        final bool comma,
      )) {
        // 请求体里它前面没有逗号（那边是数组的第一行）：逗号单独插。
        if (!comma && body[from] == _comma) insert(from, from + 1);
        final int size = to - from - (comma || body[from] != _comma ? 0 : 1);
        if (ref case (
          final int start,
          final int run,
        ) when start + run == offset) {
          ref = (start, run + size);
        } else {
          if (ref != null) flushNew();
          ref = (offset, size);
        }
      } else {
        insert(from, to);
      }
      if (inserted > budget) return null;
    }
    flushNew();
    flushBase();
    return BodyDelta(ops);
  }
}

const int _comma = 0x2c;

/// 请求体的块，按「去掉行首逗号后的内容」查。
final class _PushedChunks {
  _PushedChunks(this._body) {
    final _Chunks chunks = _Chunks.of(_body);
    int at = 0;
    for (int i = 0; i < chunks.length; i++) {
      final int end = at + chunks.lengths[i];
      final int from = _body[at] == _comma ? at + 1 : at;
      _byContent[_fnv(_body, from, end)] = (from, end - from);
      at = end;
    }
  }

  final Uint8List _body;
  final Map<int, (int, int)> _byContent = <int, (int, int)>{};

  /// [body] 的 `[from, to)` 这一块在请求体里的起点，与「行首的逗号是否也在」。逐字节
  /// 核对过。
  (int, bool)? find(Uint8List body, int from, int to) {
    final bool leading = body[from] == _comma;
    final int start = leading ? from + 1 : from;
    final (int, int)? hit = _byContent[_fnv(body, start, to)];
    if (hit == null || hit.$2 != to - start) return null;
    for (int i = 0; i < hit.$2; i++) {
      if (_body[hit.$1 + i] != body[start + i]) return null;
    }
    return leading && hit.$1 > 0 && _body[hit.$1 - 1] == _comma
        ? (hit.$1 - 1, true)
        : (hit.$1, false);
  }
}

/// 旧块序列 [before] 的每一块在新序列 [after] 里的位置（没有 = -1），位置递增。
///
/// 掐掉相同的头尾之后，相同内容的块按出现次序一一配对，再取配对里最长的递增子序列：
/// O(n log n)，换了次序的块当成删掉再加。
Int32List _align(Int64List before, Int64List after) {
  final Int32List to = Int32List(before.length)
    ..fillRange(0, before.length, -1);
  int head = 0;
  final int shorter = math.min(before.length, after.length);
  while (head < shorter && before[head] == after[head]) {
    to[head] = head;
    head++;
  }
  int tail = 0;
  while (tail < shorter - head &&
      before[before.length - 1 - tail] == after[after.length - 1 - tail]) {
    to[before.length - 1 - tail] = after.length - 1 - tail;
    tail++;
  }
  final int beforeEnd = before.length - tail;
  final int afterEnd = after.length - tail;
  if (head == beforeEnd || head == afterEnd) return to;

  // 倒着建链，取用时就是出现次序。
  final Map<int, int> first = <int, int>{};
  final Int32List nextSame = Int32List(afterEnd - head);
  for (int j = afterEnd - 1; j >= head; j--) {
    nextSame[j - head] = first[after[j]] ?? -1;
    first[after[j]] = j;
  }
  final List<int> from = <int>[];
  final List<int> pair = <int>[];
  for (int i = head; i < beforeEnd; i++) {
    final int? j = first[before[i]];
    if (j == null || j < 0) continue;
    first[before[i]] = nextSame[j - head];
    from.add(i);
    pair.add(j);
  }
  final List<int> tops = <int>[];
  final Int32List link = Int32List(pair.length);
  for (int k = 0; k < pair.length; k++) {
    int lo = 0;
    int hi = tops.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (pair[tops[mid]] < pair[k]) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    link[k] = lo == 0 ? -1 : tops[lo - 1];
    if (lo == tops.length) {
      tops.add(k);
    } else {
      tops[lo] = k;
    }
  }
  for (int k = tops.isEmpty ? -1 : tops.last; k >= 0; k = link[k]) {
    to[from[k]] = pair[k];
  }
  return to;
}
