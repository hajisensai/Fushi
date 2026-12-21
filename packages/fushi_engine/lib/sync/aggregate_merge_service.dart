import 'package:fushi_engine/sync/aggregate_snapshot.dart'
    show StudySegmentRecord, StudyTombstoneRecord;
import 'package:fushi_audio/fushi_audio_core.dart'
    show FavoriteSentence, FavoriteSentenceRepository;
import 'package:fushi_core/fushi_core.dart'
    show capFutureSyncStamp, compareSyncStamps, kActivityMediaGame;

/// Pure, side-effect-free merge semantics for the aggregate families that
/// travel between devices on both offline backup merge-import (TODO-888) and
/// online two-way sync (TODO-1056 phase B/C). "Aggregate" means the families
/// whose merge is a value fold rather than a relational id-remap:
///
/// - per-bucket statistics (reading / video / hourly): MAX-union
/// - per-bucket mining counts: MAX (never SUM)
/// - mined-sentence history: fingerprint dedupe-union
/// - favorite words: uniqueKey dedupe-union
/// - favorite SENTENCES (a preference JSON blob): content dedupe-union
///
/// Every operation obeys the same four invariants, exactly the guarantees
/// online sync needs so a re-sync of the same snapshot is a no-op:
///
/// 1. Only-grows: a merged bucket/collection never loses a key the local side
///    had. Deletions are NOT propagated across the edge (a device that deleted
///    a favorite must not resurrect it on the peer, but a peer's favorite the
///    device never had is added).
/// 2. Never-shrinks-a-value: a numeric bucket only ever moves UP (max), never
///    down. A device that under-counts a bucket cannot pull the peer down.
/// 3. Idempotent: merge(a, a) == a and merge(merge(a, b), b) == merge(a, b).
///    Re-importing / re-syncing the same peer snapshot changes nothing.
/// 4. Commutative on the union set: which side is local vs remote does not
///    change the resulting set of buckets/rows or the per-bucket MAX. (For the
///    collections that keep the "earliest wins" tie-break the retained payload
///    on a content collision is order-independent: it is the row with the
///    smaller createdAt.)
///
/// This class is the SINGLE SOURCE OF TRUTH for these semantics. The offline
/// backup path (BackupMergeEngine) delegates its favorite-sentence pref-blob
/// merge here (there is no other implementation of it), and its SQL MAX-union /
/// dedupe-union statements are the relational projection of the pure folds
/// defined here. The pure functions are what the online sync path (phase B/C)
/// will call directly on materialised snapshots, and the tests pin both paths
/// to the identical contract.
///
/// All members are static; the class holds no state and is never instantiated.
class AggregateMergeService {
  const AggregateMergeService._();

  /// Per-key MAX-union of two counter maps (mining counts keyed by
  /// {sourceType, dateKey}, hourly durations keyed by {dateKey, hour}, ...).
  /// A key present on only one side is kept as-is; a key on both sides takes the
  /// larger value. MAX (not SUM) is what keeps a re-import idempotent: the same
  /// snapshot merged twice yields the same counter (mirrors setMiningCount).
  static Map<K, int> mergeMaxCounters<K>(
    Map<K, int> local,
    Map<K, int> remote,
  ) {
    final Map<K, int> out = Map<K, int>.from(local);
    remote.forEach((K key, int value) {
      final int? existing = out[key];
      out[key] = existing == null
          ? value
          : (existing > value ? existing : value);
    });
    return out;
  }

  /// Per-bucket MAX-union of multi-field statistic rows. Each bucket key (e.g.
  /// {title, dateKey} for reading/video statistics) maps to a [StatBucket]
  /// whose every numeric field is independently MAX-ed. A bucket on only one
  /// side is kept verbatim; a bucket on both sides is the field-wise MAX of the
  /// two. Never folds two distinct keys together (a dateKey shared by many
  /// titles stays as many rows).
  static Map<K, StatBucket> mergeStatBuckets<K>(
    Map<K, StatBucket> local,
    Map<K, StatBucket> remote,
  ) {
    final Map<K, StatBucket> out = Map<K, StatBucket>.from(local);
    remote.forEach((K key, StatBucket value) {
      final StatBucket? existing = out[key];
      out[key] = existing == null ? value : existing.maxWith(value);
    });
    return out;
  }

  /// v92 学习事实段的并集（wire v2）：按 `uid` 并集，同 uid 取 `updatedAt` 大者
  /// （LWW；原始戳相等时保留 local，值本就相同）。**不是** MAX-union——段有幂等键，两端
  /// 各写各的 uid，并集天然不重复、不塌缩，四条不变量照样成立：只增（uid 不会丢）、
  /// 值不缩（同 uid 只被更新的覆盖）、幂等、交换。
  ///
  /// 「更大」按 [compareSyncStamps] 的全序判（BUG-3367 毒戳纪律：超出未来余量的戳按 0，
  /// 可信值平手再比原始值——两份都是毒戳时胜者与参数顺序无关，交换律成立），结果里的
  /// 戳一律截到 [capFutureSyncStamp]——时钟走快的设备写下的段既不会永远压住真实更新，
  /// 毒戳也不随并集写回本机、再上行扩散。与 DAO `upsertStudySegmentsIfNewer`、备份合并
  /// 同一口径。
  static Map<String, StudySegmentRecord> mergeStudySegments(
    Iterable<StudySegmentRecord> local,
    Iterable<StudySegmentRecord> remote, {
    required int nowMs,
  }) {
    // 先按原始戳裁决（毒戳在比较里按 0），选定之后再截戳：先截会把毒戳变成一个
    // 「可信的未来值」，反而压住正常值。
    final Map<String, StudySegmentRecord> out = <String, StudySegmentRecord>{
      for (final StudySegmentRecord r in local) r.uid: r,
    };
    for (final StudySegmentRecord r in remote) {
      final StudySegmentRecord? existing = out[r.uid];
      if (existing == null ||
          compareSyncStamps(r.updatedAt, existing.updatedAt, nowMs: nowMs) >
              0) {
        out[r.uid] = r;
      }
    }
    return out.map((String uid, StudySegmentRecord r) {
      final int at = capFutureSyncStamp(r.updatedAt, nowMs: nowMs);
      return MapEntry<String, StudySegmentRecord>(
        uid,
        at == r.updatedAt ? r : r.withUpdatedAt(at),
      );
    });
  }

  /// v92 段墓碑并集：同 (profileName, mediaKind, mediaKey) 取 max deletedAt
  /// （v105 起键带 Profile 名，见 [StudyTombstoneRecord.key]）。比较与截断同
  /// [mergeStudySegments]：毒戳碑既不压住正常碑，也不以未来戳把之后开始的段一并删掉。
  static Map<String, StudyTombstoneRecord> mergeStudyTombstones(
    Iterable<StudyTombstoneRecord> local,
    Iterable<StudyTombstoneRecord> remote, {
    required int nowMs,
  }) {
    final Map<String, StudyTombstoneRecord> out =
        <String, StudyTombstoneRecord>{};
    for (final StudyTombstoneRecord t in <StudyTombstoneRecord>[
      ...local,
      ...remote,
    ]) {
      final StudyTombstoneRecord? prev = out[t.key];
      if (prev == null ||
          compareSyncStamps(t.deletedAt, prev.deletedAt, nowMs: nowMs) > 0) {
        out[t.key] = t;
      }
    }
    return out.map((String key, StudyTombstoneRecord t) {
      final int at = capFutureSyncStamp(t.deletedAt, nowMs: nowMs);
      return MapEntry<String, StudyTombstoneRecord>(
        key,
        at == t.deletedAt ? t : t.withDeletedAt(at),
      );
    });
  }

  /// BUG-2221：游戏（galgame hook 字数段）是本机局域身份（`galgames.id` 不跨端
  /// 搬运，见 tables.dart 的 GalgameTagMappings 注释），段与墓碑都**不进**聚合同步 /
  /// 备份合并——导出、并集仲裁、落地、备份 ATTACH 四处同一判据。
  static bool isStudyKindSyncable(String mediaKind) =>
      mediaKind != kActivityMediaGame;

  /// 「删除 vs 重新学习」仲裁（纯函数）。BUG-2214 / BUG-2220 口径：
  /// - 段存活 iff 可同步种类（[isStudyKindSyncable]）且无同身份墓碑或
  ///   `startAt >= deletedAt`（删除**之后开始**的段）；
  /// - 墓碑**永不退场**：live = 全部合并后的碑（同身份只有 deletedAt 最大的一块，
  ///   [mergeStudyTombstones]），只按种类过滤。
  ///
  /// 旧口径「有 `updatedAt >= deletedAt` 的段则碑出局」的病：删除时仍在跑的时钟
  /// 下一 tick 把开放段的 updatedAt 推过 deletedAt，整块碑被判死、对端持有的全部
  /// 历史随下次并集回灌；且 updatedAt 与本机墙钟直比，两端 skew 会让碑在两端之间
  /// 来回消失。改判 `startAt`：一个段是否「删除之前的学习」在它开始那一刻就定了，
  /// 不随 tick 漂移；skew 只影响删除时刻附近那一段的归属。
  static ({
    List<StudySegmentRecord> segments,
    List<StudyTombstoneRecord> tombstones,
  })
  arbitrateStudySegments({
    required Iterable<StudySegmentRecord> union,
    required Map<String, StudyTombstoneRecord> tombstones,
  }) {
    final List<StudySegmentRecord> segments = <StudySegmentRecord>[
      for (final StudySegmentRecord s in union)
        if (isStudyKindSyncable(s.mediaKind) &&
            (tombstones[s.mediaIdentity]?.deletedAt ?? 0) <= s.startAt)
          s,
    ];
    final List<StudyTombstoneRecord> live = <StudyTombstoneRecord>[
      for (final StudyTombstoneRecord t in tombstones.values)
        if (isStudyKindSyncable(t.mediaKind)) t,
    ];
    return (segments: segments, tombstones: live);
  }

  /// Dedupe-union of favorite words. [uniqueKeyOf] projects each row to its
  /// business identity ({expression, reading, sourceType} for favorite_words).
  /// On a collision the [local] row is kept (mirrors the SQL engine's "earlier
  /// device row kept" behaviour); a remote row whose key is not present locally
  /// is appended. Local order is preserved, then the new remote rows follow in
  /// their own order: deterministic and idempotent.
  static List<T> mergeUniqueByKey<T>(
    List<T> local,
    List<T> remote,
    String Function(T row) uniqueKeyOf,
  ) {
    final Set<String> seen = <String>{};
    final List<T> out = <T>[];
    for (final T row in local) {
      if (seen.add(uniqueKeyOf(row))) out.add(row);
    }
    for (final T row in remote) {
      if (seen.add(uniqueKeyOf(row))) out.add(row);
    }
    return out;
  }

  /// Dedupe-union of favorite SENTENCES (the favorite_sentences preference JSON
  /// blob). This is the one aggregate family the SQL merge engine could not
  /// reach: favorite sentences are not a table but a JSON list in the
  /// preferences row favorite_sentences, so the SQL ATTACH merge silently
  /// dropped the backup's sentences (they were never merged). This closes that
  /// gap. The union deduplicates on the SAME content tuple the repository's own
  /// add / isFavorited / removeByContent use:
  /// {text, bookKey, sectionIndex, normCharOffset}, so a sentence the device
  /// already has (by content) is never duplicated even though its opaque
  /// timestamp id differs across devices.
  ///
  /// Backup import keeps the earliest identity and merges edits (BUG-5081).
  /// Sync has deletion clocks, so it uses [syncFavoriteSentences].
  static List<FavoriteSentence> mergeFavoriteSentences(
    List<FavoriteSentence> local,
    List<FavoriteSentence> remote,
  ) => _unionSentences(local, remote, _mergeFavoriteSentencePair);

  /// BUG-5142: a delete may reach us several rounds AFTER two adds were
  /// combined. Carry the newest add itself through wire and database. Keeping
  /// the old id or borrowing its edits would give a different result when
  /// the delete arrived first and removed that incarnation entirely.
  static List<FavoriteSentence> syncFavoriteSentences(
    List<FavoriteSentence> local,
    List<FavoriteSentence> remote,
  ) => _unionSentences(local, remote, _syncSentencePair);

  static FavoriteSentence _syncSentencePair(
    FavoriteSentence a,
    FavoriteSentence b,
  ) {
    final int time = a.createdAt.compareTo(b.createdAt);
    if (time != 0) return time > 0 ? a : b;
    final int id = a.id.compareTo(b.id);
    if (id != 0) return id > 0 ? a : b;
    // Same add: preserve the independent recolor clock and write-once metadata.
    return _mergeFavoriteSentencePair(a, b);
  }

  static List<FavoriteSentence> _unionSentences(
    List<FavoriteSentence> local,
    List<FavoriteSentence> remote,
    FavoriteSentence Function(FavoriteSentence, FavoriteSentence) resolve,
  ) {
    final Map<String, FavoriteSentence> byContent =
        <String, FavoriteSentence>{};
    void absorb(FavoriteSentence s) {
      final String key = _favoriteSentenceContentKey(s);
      final FavoriteSentence? existing = byContent[key];
      byContent[key] = existing == null ? s : resolve(existing, s);
    }

    for (final FavoriteSentence s in local) {
      absorb(s);
    }
    for (final FavoriteSentence s in remote) {
      absorb(s);
    }
    final List<FavoriteSentence> out = byContent.values.toList()
      ..sort((FavoriteSentence a, FavoriteSentence b) {
        final int time = b.createdAt.compareTo(a.createdAt);
        return time != 0
            ? time
            : _favoriteSentenceContentKey(
                a,
              ).compareTo(_favoriteSentenceContentKey(b));
      });
    return out;
  }

  /// One content collision: the row with the EARLIER createdAt keeps its
  /// identity (id, createdAt, every other field — ties keep [existing]); the
  /// color and its clock come from the side with the newer
  /// [FavoriteSentence.colorClock]. Equal clocks with different colors (two
  /// devices recolored within the same microsecond) break the tie on the color
  /// name so the outcome does not depend on argument order. The winning clock
  /// is written out explicitly so every device converges on the same JSON.
  static FavoriteSentence _mergeFavoriteSentencePair(
    FavoriteSentence existing,
    FavoriteSentence incoming,
  ) {
    final FavoriteSentence identity =
        incoming.createdAt.isBefore(existing.createdAt) ? incoming : existing;
    final FavoriteSentence other = identical(identity, existing)
        ? incoming
        : existing;
    final int clockOrder = other.colorClock.compareTo(identity.colorClock);
    final bool otherColorWins =
        clockOrder > 0 ||
        (clockOrder == 0 &&
            (other.color ?? '').compareTo(identity.color ?? '') > 0);
    // The remote-source identity (v179, BUG-5402) and its reopen locator (v180)
    // are write-once: whichever side recorded them (an older device syncs the
    // same favorite without them) keeps them, so the "jump back" on every
    // device finds the right source. They travel as a pair: the locator is
    // only borrowed from a side that names the same source.
    final bool borrowOrigin =
        identity.originSourceId == null && other.originSourceId != null;
    final bool borrowLocator =
        !borrowOrigin &&
        identity.originLocator == null &&
        other.originLocator != null &&
        identity.originSourceId == other.originSourceId;
    final FavoriteSentence withOrigin = borrowOrigin || borrowLocator
        ? identity.withOrigin(
            originSourceId: other.originSourceId,
            originLocator: other.originLocator,
          )
        : identity;
    // The primary / secondary subtitle texts frozen at favorite time (v187,
    // design-favorite-mining-subtitle-tracks) are write-once too: a side
    // without them (an older device, or a favorite written before v187)
    // borrows the pair from the side that recorded it. Never mixed across
    // sides — the two were frozen together at one moment.
    final FavoriteSentence withTracks =
        !withOrigin.hasSubtitleTracks && other.hasSubtitleTracks
        ? withOrigin.withSubtitleTracks(
            primarySubtitle: other.primarySubtitle,
            secondarySubtitle: other.secondarySubtitle,
          )
        : withOrigin;
    if (!otherColorWins) return withTracks;
    return withTracks.withColor(other.color, other.colorClock);
  }

  /// Content identity of a favorite sentence — delegates to the single source of
  /// truth [FavoriteSentenceRepository.itemKeyOf] so this dedup key, the deletion
  /// tombstone itemKey, and the receiver-side removal all use one identical
  /// string (no key divergence). Each nullable field uses an explicit null
  /// sentinel so a missing bookKey never collides with an empty string, nor a
  /// null sectionIndex with 0; text is length-prefixed so a separator inside text
  /// cannot forge a field boundary.
  static String _favoriteSentenceContentKey(FavoriteSentence s) =>
      FavoriteSentenceRepository.itemKeyOf(s);
}

/// A single statistics bucket's numeric payload, MAX-merged field-by-field.
/// Reading statistics carry charactersRead + readingTimeMs; video carry
/// subtitleChars + watchTimeMs; both also carry a lastModified watermark.
/// Rather than one class per table we model the shared shape: a set of named
/// numeric fields, each independently MAX-ed. Two buckets are only ever merged
/// when they share the SAME field names (same table), so a mismatch is a
/// programming error and throws rather than silently corrupting.
class StatBucket {
  const StatBucket(this.fields);

  /// Field name to value. Insertion order is irrelevant to equality/merge.
  final Map<String, int> fields;

  /// Field-wise MAX of this bucket and [other]. Requires identical field sets
  /// (same source table); a divergent field set is a caller bug.
  StatBucket maxWith(StatBucket other) {
    if (fields.length != other.fields.length ||
        !fields.keys.every(other.fields.containsKey)) {
      throw ArgumentError(
        'StatBucket.maxWith: field sets differ '
        '(${fields.keys.toList()} vs ${other.fields.keys.toList()})',
      );
    }
    final Map<String, int> merged = <String, int>{};
    fields.forEach((String name, int value) {
      final int otherValue = other.fields[name]!;
      merged[name] = value > otherValue ? value : otherValue;
    });
    return StatBucket(merged);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! StatBucket) return false;
    if (fields.length != other.fields.length) return false;
    for (final MapEntry<String, int> e in fields.entries) {
      if (other.fields[e.key] != e.value) return false;
    }
    return true;
  }

  @override
  int get hashCode {
    int h = 0;
    // Order-independent hash (XOR of per-entry hashes) so equal maps built in a
    // different insertion order hash the same.
    for (final MapEntry<String, int> e in fields.entries) {
      h ^= Object.hash(e.key, e.value);
    }
    return h;
  }

  @override
  String toString() => 'StatBucket($fields)';
}
