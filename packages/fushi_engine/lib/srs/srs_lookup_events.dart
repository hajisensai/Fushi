/// 查词事件的值类型（docs/specs/2026-12-11-srs-rwkv-content-lookup.md「实现契约 A」）。
///
/// 存储与读写在内核：协议 4 的种类 16 `Lookup` 操作（`native/fushi_fsrs/src/gen4/op.rs`），投影表 `lookup_ix`，命令
/// `lookup_record` / `lookup_read`（`native/fushi_fsrs/src/store/gen4/cmd/lookups.rs`）。`SrsDbStore` 上的
/// [SrsDbStore.recordLookup] / [SrsDbStore.lookupEventsBetween] / [SrsDbStore.lookupEventsForWord] /
/// [SrsDbStore.lookupEventsAll] 是它们的 Dart 绑定；这里只放线上形状（与内核回包逐键相同）。
library;

import 'package:fushi_core/fushi_core.dart' show InvariantError;

/// 查词从哪个入口来（线上值冻结在内核 `LOOKUP_SOURCES`，只加不改）。
enum SrsLookupSource {
  reader('reader'),
  video('video'),
  galgame('galgame'),
  global('global'),
  srsReview('srs_review'),
  other('other');

  const SrsLookupSource(this.wire);

  /// 线上值。
  final String wire;

  /// 线上值 → 枚举。更新的版本可能写下这里还不认识的值（内核线格式给新值留了「255 + 文本」），它们按
  /// [other] 读：对这一版来说它就是「别的入口」。
  static SrsLookupSource fromWire(String wire) {
    for (final SrsLookupSource s in values) {
      if (s.wire == wire) return s;
    }
    return other;
  }
}

/// 词键从哪来（线上值冻结在内核 `LOOKUP_KEY_SRCS`）：[jmdict] = JMdict 词条的词头 + 读音；[local] = 查不到 JMdict 时
/// 本机词典还原出来的词头 + 读音。
enum SrsLookupKeySource {
  jmdict('jmdict'),
  local('local');

  const SrsLookupKeySource(this.wire);

  /// 线上值。
  final String wire;

  /// 线上值 → 枚举。更新的版本写下的、这一版不认识的来源按 [local] 读（「不是 JMdict 词键」，不能拿去 JMdict 对词）。
  static SrsLookupKeySource fromWire(String wire) =>
      wire == jmdict.wire ? jmdict : local;
}

/// 一个词键（词头 + 读音；读音可空串）。
typedef SrsLookupKey = ({String headword, String reading});

/// 一次查词（弹窗关闭时写一条，只增不改）。
final class SrsLookupEvent {
  const SrsLookupEvent({
    required this.id,
    required this.atMs,
    required this.headword,
    required this.reading,
    required this.keySource,
    required this.source,
    this.dwellMs = 0,
    this.cardId,
    this.candidates = const <SrsLookupKey>[],
  });

  /// 事件 UUID（调用方生成；同一个 ID 在一个集合里只记一次）。
  final String id;

  /// 弹窗打开的时刻（Unix 毫秒，>= 0）。
  final int atMs;

  /// 用户实际展开 / 制卡的那个词条的词头（非空）。
  final String headword;

  /// 它的读音（可空串）。
  final String reading;

  final SrsLookupKeySource keySource;
  final SrsLookupSource source;

  /// 弹窗停留毫秒数（原值，>= 0；训练时再截断）。
  final int dwellMs;

  /// 这次弹窗里制的卡（卡 UUID；读回来时是读的这一刻的规范卡 ID）。
  final String? cardId;

  /// 同形的其余候选词键（最多 256 个，词头非空）。
  final List<SrsLookupKey> candidates;

  /// 内核 `lookup_record` 的 `event` / `lookup_read` 回包里一条事件的形状。
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'at': atMs,
    'headword': headword,
    'reading': reading,
    'keySrc': keySource.wire,
    'source': source.wire,
    'dwellMs': dwellMs,
    'cardId': cardId,
    'candidates': <Map<String, String>>[
      for (final SrsLookupKey c in candidates)
        <String, String>{'headword': c.headword, 'reading': c.reading},
    ],
  };

  /// 内核回包里的一条事件。形状不符是契约错误（[InvariantError]）。
  factory SrsLookupEvent.fromJson(Map<String, Object?> j) {
    T field<T>(String k) {
      final Object? v = j[k];
      if (v is! T) {
        throw InvariantError('srs lookup event: bad `$k` in $j');
      }
      return v;
    }

    final List<Object?> cands = field<List<Object?>>('candidates');
    return SrsLookupEvent(
      id: field<String>('id'),
      atMs: field<int>('at'),
      headword: field<String>('headword'),
      reading: field<String>('reading'),
      keySource: SrsLookupKeySource.fromWire(field<String>('keySrc')),
      source: SrsLookupSource.fromWire(field<String>('source')),
      dwellMs: field<int>('dwellMs'),
      cardId: field<String?>('cardId'),
      candidates: <SrsLookupKey>[
        for (final Object? c in cands)
          if (c is Map && c['headword'] is String && c['reading'] is String)
            (
              headword: c['headword']! as String,
              reading: c['reading']! as String,
            )
          else
            throw InvariantError('srs lookup event: bad candidate $c'),
      ],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SrsLookupEvent &&
      other.id == id &&
      other.atMs == atMs &&
      other.headword == headword &&
      other.reading == reading &&
      other.keySource == keySource &&
      other.source == source &&
      other.dwellMs == dwellMs &&
      other.cardId == cardId &&
      _sameKeys(other.candidates, candidates);

  @override
  int get hashCode => Object.hash(
    id,
    atMs,
    headword,
    reading,
    keySource,
    source,
    dwellMs,
    cardId,
    Object.hashAll(candidates),
  );

  @override
  String toString() => 'SrsLookupEvent(${toJson()})';
}

bool _sameKeys(List<SrsLookupKey> a, List<SrsLookupKey> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
