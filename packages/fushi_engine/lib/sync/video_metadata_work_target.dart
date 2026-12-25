/// 把互联 wire 上的作品自然键解析成 `VideoMetadataDatabaseStore.apply` 需要的本地
/// 作品单元，以及反方向（DB 作品行 → 自然键）。host（7a/7b）与客户端（7c）共用。
///
/// **不经计划器**：这里只回答「这个键在本机对应哪条合集行 / 哪些本地成员行」，不
/// 判断作品形态、不找来源库——所以 [VideoSourceScrapeWork.source] 为 null，只能喂
/// `apply`，不能喂 `scrapeSource`。真的要在本机刮（7a host 侧）走
/// `planScrapeWorksForCollection`。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart'
    show VideoMetadataId, VideoMetadataWork;
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart'
    show VideoMetadataLookup;
import 'package:fushi_engine/media/video/metadata/video_metadata_work_loader.dart'
    show lookupOfWork;
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/sync/aggregate_sync_owner.dart';
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/video_metadata_manifest.dart';

/// 自然键 → 本地作品单元；合集不存在 / 单条目不在库 → null。
///
/// 合集单元的成员只含**本机有行**的成员（客户端上「只在 host」的成员没有
/// `VideoBooks` 行，`apply` 对它们只写作品级与分季/分集行，不绑 bookUid），且只含属于
/// 合集那部作品的（[videoBookBelongsToCollectionWork]）：别的成员自己就是一部作品，
/// host 另有它的条目。
Future<VideoSourceScrapeWork?> resolveMetadataWorkTarget(
  FushiDatabase db,
  VideoMetadataWorkKey key,
) async {
  if (key.isCollection) {
    final MediaCollectionRow? collection = await db
        .getMediaCollectionByNaturalKey(
          key.collectionName!,
          key.collectionType!,
        );
    if (collection == null) return null;
    return VideoSourceScrapeWork(
      source: null,
      collection: collection,
      title: collection.name,
      members: <VideoBookRow>[
        for (final VideoBookRow row in await db.getCollectionVideoBooks(
          collection.id,
        ))
          if (videoBookBelongsToCollectionWork(row)) row,
      ],
    );
  }
  final VideoBookRow? row = await db.getVideoBookByBookUid(key.bookUid!);
  if (row == null) return null;
  return VideoSourceScrapeWork(
    source: null,
    title: row.title,
    members: <VideoBookRow>[row],
  );
}

/// 一批 DB 作品行 → 自然键，按作品 id 索引；合集行已不存在（悬空 collectionId）或作品
/// 既无合集也无 bookUid 的不在表里（这种行不上 wire）。
Future<Map<int, VideoMetadataWorkKey>> metadataWorkKeysOf(
  FushiDatabase db,
  Iterable<VideoMetadataWorkRow> rows,
) async {
  final Map<int, MediaCollectionRow> collections = await db
      .getMediaCollectionsByIds(<int>{
        for (final VideoMetadataWorkRow row in rows) ?row.collectionId,
      });
  VideoMetadataWorkKey? keyOf(VideoMetadataWorkRow row) {
    if (row.collectionId case final int collectionId) {
      final MediaCollectionRow? collection = collections[collectionId];
      return collection == null
          ? null
          : VideoMetadataWorkKey.collection(
              name: collection.name,
              collectionType: collection.collectionType,
            );
    }
    final String? bookUid = row.bookUid;
    return bookUid == null || bookUid.isEmpty
        ? null
        : VideoMetadataWorkKey.book(bookUid);
  }

  return <int, VideoMetadataWorkKey>{
    for (final VideoMetadataWorkRow row in rows) row.id: ?keyOf(row),
  };
}

/// [metadataWorkKeysOf] 的反方向：[keys] 里本机有作品行的那些 → 行。语句数固定。
Future<Map<VideoMetadataWorkKey, VideoMetadataWorkRow>>
videoMetadataWorksByKeys(
  FushiDatabase db,
  Iterable<VideoMetadataWorkKey> keys,
) async {
  final Set<VideoMetadataWorkKey> wanted = keys.toSet();
  final Map<MediaCollectionNaturalKey, MediaCollectionRow> collections =
      await db.getMediaCollectionsByNaturalKeys(<MediaCollectionNaturalKey>[
        for (final VideoMetadataWorkKey key in wanted)
          if (key.isCollection)
            (name: key.collectionName!, type: key.collectionType!),
      ]);
  final Map<int, VideoMetadataWorkRow> byCollection =
      <int, VideoMetadataWorkRow>{};
  final Map<String, VideoMetadataWorkRow> byBook =
      <String, VideoMetadataWorkRow>{};
  for (final VideoMetadataWorkRow row in await db.getVideoMetadataWorksFor(
    collectionIds: <int>[
      for (final MediaCollectionRow row in collections.values) row.id,
    ],
    bookUids: <String>[
      for (final VideoMetadataWorkKey key in wanted) ?key.bookUid,
    ],
  )) {
    if (row.collectionId case final int id) byCollection[id] = row;
    if (row.bookUid case final String uid) byBook[uid] = row;
  }
  return <VideoMetadataWorkKey, VideoMetadataWorkRow>{
    for (final VideoMetadataWorkKey key in wanted)
      key: ?switch (key.bookUid) {
        final String uid => byBook[uid],
        null =>
          byCollection[collections[(
                name: key.collectionName!,
                type: key.collectionType!,
              )]
              ?.id],
      },
  };
}

/// 让 [work] 的主身份与 [lookup] 一致：`apply` 按 `work.provider` 选主身份行、按
/// `work.ids` 写身份表，客户端送来的模型若缺这条 id（或 provider 不同）就补齐，
/// 否则 host 落库后 `confirmedLookup` 读不回客户端选定的身份。
VideoMetadataWork withLookupIdentity(
  VideoMetadataWork work,
  VideoMetadataLookup lookup,
) {
  final String type = lookup.provider.name;
  final bool hasId = work.ids.any(
    (VideoMetadataId id) =>
        id.type.toLowerCase() == type && id.value == lookup.externalId,
  );
  if (hasId && work.provider == lookup.provider) return work;
  // 追加到末尾：`_uniqueIds` 同 type 取**最后**一条，前插会被 work 自带的同 type
  // 旧 id 盖掉（审查 #6）。
  return work.copyWith(
    provider: lookup.provider,
    ids: <VideoMetadataId>[
      ...work.ids,
      if (!hasId) VideoMetadataId(type: type, value: lookup.externalId),
    ],
  );
}

/// [applyRemoteVideoMetadata] 的结果：[applied] 实际落库条数；[deferred] 因本机
/// 还没有目标（合集未同步到 / 单条目未下载）而跳过的条数；[settled] 处理完了、不必
/// 为它再拉一次的作品（落库、本机已有不比它旧的、落库报错已记日志）。
///
/// 不在 [settled] 里的（没有目标、清理刮削资料期间没轮到）由调用方记进
/// `VideoMetadataPullLedger`，等目标出现再按键补拉；增量基线照常推进。
class RemoteVideoMetadataApplyResult {
  const RemoteVideoMetadataApplyResult({
    required this.applied,
    required this.deferred,
    required this.settled,
  });

  final int applied;
  final int deferred;
  final Set<VideoMetadataWorkKey> settled;
}

/// 7c 客户端侧：把 host 下发的作品条目落进本地 DB。
///
/// 每条：解析本地目标（合集不在本机 / 单条目未下载 → 延后）→ 本地已有**真刮过**
/// 的作品行且 `updatedAt >= host.updatedAt` → 跳过（host 是刮削权威，但不重放旧
/// 数据）→ `VideoMetadataDatabaseStore.apply`（本地字段锁照旧保护用户在客户端锁的
/// 字段），`updated_at` 同事务写成 host 的戳。单条失败记日志不中断其余条目。
///
/// 有季因为手动指定落不下去时（`PersistedVideoMetadata.skippedSeasons`）戳不推进，同一份资料
/// 还能再落；指定变了，[localVideoMetadataTargets] 的目标标识跟着变，按账补拉回来。
///
/// 每部作品各自一个事务：途中断掉（退出、断线、抛错）已落的留着，没落的下一轮按
/// `updatedAt` 续上，不会有只写了一半的作品。
///
/// 整份清单落地用 [RemoteVideoMetadataLanding]；这里给已经在手上的个别条目。
Future<RemoteVideoMetadataApplyResult> applyRemoteVideoMetadata(
  FushiDatabase db,
  List<VideoMetadataWorkEntry> entries, {
  void Function(Object error, StackTrace stack)? onError,
}) => _landEach(
  <VideoMetadataWorkKey>[for (final VideoMetadataWorkEntry e in entries) e.key],
  (int index) => _landEntry(db, entries[index]),
  onError: onError,
);

/// 一部作品在 host 上的键与更新时刻。
typedef RemoteVideoMetadataHead = ({VideoMetadataWorkKey key, int updatedAt});

/// host 一份作品资料应答体（`{"works": [...]}`，首轮可达十几 MB）的落地。
///
/// 解码与逐部作品的写库都在后台所有者（[AggregateSyncOwner]）里：调用方（UI isolate）
/// 只拿到各作品的键与时刻，再按 [applyRemoteVideoMetadata] 同一规则逐部发落地命令。
/// 清理刮削资料的门在调用方 isolate，每部作品单独进出。用完必须 [close]。
final class RemoteVideoMetadataLanding {
  RemoteVideoMetadataLanding._(this._owner, this.works);

  /// 不大于这个字节数的应答体先就地解一次：每轮的稳态是空清单，不为它起 isolate。
  static const int _inlineProbeMaxBytes = 4 * 1024;

  final AggregateSyncOwner? _owner;

  /// 应答里的作品，与落地顺序一致。
  final List<RemoteVideoMetadataHead> works;

  /// 解码 [body]；[only] 非 null 时只留这些键。应答体不是 JSON → [FormatException]。
  static Future<RemoteVideoMetadataLanding> open(
    FushiDatabase db,
    Uint8List body, {
    Set<VideoMetadataWorkKey>? only,
  }) async {
    if (body.isEmpty ||
        (body.length <= _inlineProbeMaxBytes && _decode(body, only).isEmpty)) {
      return RemoteVideoMetadataLanding._(
        null,
        const <RemoteVideoMetadataHead>[],
      );
    }
    final AggregateSyncOwner owner = await AggregateSyncOwner.spawn(db);
    try {
      return RemoteVideoMetadataLanding._(
        owner,
        await owner.run(_loadCommand(body, only)),
      );
    } catch (_) {
      await owner.close();
      rethrow;
    }
  }

  /// 逐部落地。后台所有者死亡 / 已关闭时抛出，不当成「处理完了」。
  Future<RemoteVideoMetadataApplyResult> apply({
    void Function(Object error, StackTrace stack)? onError,
  }) => _landEach(
    <VideoMetadataWorkKey>[
      for (final RemoteVideoMetadataHead w in works) w.key,
    ],
    (int index) => _owner!.run(_landCommand(index)),
    onError: onError,
  );

  Future<void> close() async => _owner?.close();

  static List<VideoMetadataWorkEntry> _decode(
    Uint8List body,
    Set<VideoMetadataWorkKey>? only,
  ) {
    final List<VideoMetadataWorkEntry> works = parseRemoteJson(
      'video metadata',
      utf8.decoder.fuse(json.decoder).convert(body),
      decodeVideoMetadataWorks,
    );
    if (only == null) return works;
    return <VideoMetadataWorkEntry>[
      for (final VideoMetadataWorkEntry e in works)
        if (only.contains(e.key)) e,
    ];
  }

  static AggregateOwnerCommand<List<RemoteVideoMetadataHead>> _loadCommand(
    Uint8List body,
    Set<VideoMetadataWorkKey>? only,
  ) => (AggregateOwnerContext context) {
    final List<VideoMetadataWorkEntry> entries = _decode(body, only);
    context.session = entries;
    return <RemoteVideoMetadataHead>[
      for (final VideoMetadataWorkEntry e in entries)
        (key: e.key, updatedAt: e.updatedAt),
    ];
  };

  static AggregateOwnerCommand<_LandOutcome> _landCommand(int index) =>
      (AggregateOwnerContext context) => _landEntry(
        context.db,
        (context.session! as List<VideoMetadataWorkEntry>)[index],
      );
}

/// 一条作品的落地结局：三选一的正常结局，或单条失败（记下、不中断其余）。
sealed class _LandOutcome {
  const _LandOutcome();
}

/// 落了库。
final class _LandApplied extends _LandOutcome {
  const _LandApplied();
}

/// 本机已有不比它旧的，没动。
final class _LandUpToDate extends _LandOutcome {
  const _LandUpToDate();
}

/// 本机还没有它的目标。
final class _LandDeferred extends _LandOutcome {
  const _LandDeferred();
}

final class _LandFailed extends _LandOutcome {
  const _LandFailed(this.error, this.stack);

  final Object error;
  final StackTrace stack;
}

/// 逐条落地 [keys]（第 i 条由 [land] 执行）并汇总。
Future<RemoteVideoMetadataApplyResult> _landEach(
  List<VideoMetadataWorkKey> keys,
  Future<_LandOutcome> Function(int index) land, {
  void Function(Object error, StackTrace stack)? onError,
}) async {
  int applied = 0;
  int deferred = 0;
  final Set<VideoMetadataWorkKey> settled = <VideoMetadataWorkKey>{};
  for (int i = 0; i < keys.length; i++) {
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    // 正在清理刮削资料：这一条和剩下的都不算处理完，调用方记着、之后再拉。
    if (lease == null) break;
    final _LandOutcome outcome;
    try {
      outcome = await land(i);
    } finally {
      lease.release();
    }
    switch (outcome) {
      case _LandDeferred():
        deferred += 1;
        continue;
      case _LandApplied():
        applied += 1;
      case _LandUpToDate():
        break;
      case _LandFailed(:final Object error, :final StackTrace stack):
        onError?.call(error, stack);
    }
    settled.add(keys[i]);
  }
  return RemoteVideoMetadataApplyResult(
    applied: applied,
    deferred: deferred,
    settled: settled,
  );
}

/// 规则见 [applyRemoteVideoMetadata]。
Future<_LandOutcome> _landEntry(
  FushiDatabase db,
  VideoMetadataWorkEntry entry,
) async {
  try {
    final VideoSourceScrapeWork? target = await resolveMetadataWorkTarget(
      db,
      entry.key,
    );
    if (target == null) return const _LandDeferred();
    final VideoMetadataWorkRow? existing = target.collection == null
        ? await db.getVideoMetadataWorkByBook(target.members.single.bookUid)
        : await db.getVideoMetadataWorkByCollection(target.collection!.id);
    // 新旧判定只对「真刮过」的本地行成立：扫描器写的 provider=local 骨架行不算
    // 资料，不能挡住 host（审查 PR#1431 #3）。
    if (existing != null &&
        existing.updatedAt >= entry.updatedAt &&
        await lookupOfWork(db, existing.id) != null) {
      return const _LandUpToDate();
    }
    final VideoMetadataLookup? lookup = entry.lookup;
    await VideoMetadataDatabaseStore(db).apply(
      target,
      lookup == null ? entry.work : withLookupIdentity(entry.work, lookup),
      updatedAt: entry.updatedAt,
    );
    return const _LandApplied();
  } on NativeLibraryUnavailableError {
    // 原生库是硬依赖：装载失败不是「这一部没落成」，原样上抛。
    rethrow;
  } catch (e, stack) {
    return _LandFailed(e, stack);
  }
}
