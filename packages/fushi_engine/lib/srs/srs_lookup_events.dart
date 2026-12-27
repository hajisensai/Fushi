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

/// 查词出自的原句（内核本机附表 `lookup_ctx`）。这是用户在读的内容：只留在记下它的这台设备上——不进操作日志、不同步、
/// 不进备份与捐赠；清除这条查词时一起删。
final class SrsLookupContext {
  const SrsLookupContext({required this.sentence, this.offset, this.shownMs});

  /// 原句（非空）。
  final String sentence;

  /// 查的词在 [sentence] 里的 UTF-16 起点；句里不止一处、分不清是哪一处时为 null。
  final int? offset;

  /// 这段文字出现多久之后查的（毫秒）；宿主不知道文字何时出现时为 null。
  final int? shownMs;

  Map<String, Object?> toJson() => <String, Object?>{
    'sentence': sentence,
    'offset': offset,
    'shownMs': shownMs,
  };

  static SrsLookupContext? fromJson(Object? json) {
    if (json == null) return null;
    if (json is Map) {
      final Object? sentence = json['sentence'];
      final Object? offset = json['offset'];
      final Object? shownMs = json['shownMs'];
      if (sentence is String && offset is int? && shownMs is int?) {
        return SrsLookupContext(
          sentence: sentence,
          offset: offset,
          shownMs: shownMs,
        );
      }
    }
    throw InvariantError('srs lookup event: bad context');
  }

  @override
  bool operator ==(Object other) =>
      other is SrsLookupContext &&
      other.sentence == sentence &&
      other.offset == offset &&
      other.shownMs == shownMs;

  @override
  int get hashCode => Object.hash(sentence, offset, shownMs);
}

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
    this.context,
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

  /// 出自的原句（只在本机，见 [SrsLookupContext]）；没有原句、或读的时候没有要它时为 null。
  final SrsLookupContext? context;

  /// 换上关联的卡。
  SrsLookupEvent withCardId(String cardId) => SrsLookupEvent(
    id: id,
    atMs: atMs,
    headword: headword,
    reading: reading,
    keySource: keySource,
    source: source,
    dwellMs: dwellMs,
    cardId: cardId,
    candidates: candidates,
    context: context,
  );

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
    'context': ?context?.toJson(),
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
      context: SrsLookupContext.fromJson(j['context']),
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
      other.context == context &&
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
    context,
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
