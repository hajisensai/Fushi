/// 把互联 wire 上的作品自然键解析成 `VideoMetadataDatabaseStore.apply` 需要的本地
/// 作品单元，以及反方向（DB 作品行 → 自然键）。host（7a/7b）与客户端（7c）共用。
///
/// **不经计划器**：这里只回答「这个键在本机对应哪条合集行 / 哪些本地成员行」，不
/// 判断作品形态、不找来源库——所以 [VideoSourceScrapeWork.source] 为 null，只能喂
/// `apply`，不能喂 `scrapeSource`。真的要在本机刮（7a host 侧）走
/// `planScrapeWorksForCollection`。
library;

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
import 'package:fushi_engine/sync/video_metadata_manifest.dart';

/// 自然键 → 本地作品单元；合集不存在 / 单条目不在库 → null。
///
/// 合集单元的成员只含**本机有行**的成员（客户端上「只在 host」的成员没有
/// `VideoBooks` 行，`apply` 对它们只写作品级与分季/分集行，不绑 bookUid）。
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
      members: await db.getCollectionVideoBooks(collection.id),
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
/// 字段）→ 把 `updatedAt` 钉成 host 的戳。单条失败记日志不中断其余条目。
Future<RemoteVideoMetadataApplyResult> applyRemoteVideoMetadata(
  FushiDatabase db,
  List<VideoMetadataWorkEntry> entries, {
  void Function(Object error, StackTrace stack)? onError,
}) async {
  final VideoMetadataDatabaseStore store = VideoMetadataDatabaseStore(db);
  int applied = 0;
  int deferred = 0;
  final Set<VideoMetadataWorkKey> settled = <VideoMetadataWorkKey>{};
  for (final VideoMetadataWorkEntry entry in entries) {
    try {
      final VideoSourceScrapeWork? target = await resolveMetadataWorkTarget(
        db,
        entry.key,
      );
      if (target == null) {
        deferred += 1;
        continue;
      }
      final VideoMetadataWorkRow? existing = target.collection == null
          ? await db.getVideoMetadataWorkByBook(target.members.single.bookUid)
          : await db.getVideoMetadataWorkByCollection(target.collection!.id);
      // 新旧判定只对「真刮过」的本地行成立：扫描器写的 provider=local 骨架行不算
      // 资料，不能挡住 host（审查 PR#1431 #3）。
      if (existing != null &&
          existing.updatedAt >= entry.updatedAt &&
          await lookupOfWork(db, existing.id) != null) {
        settled.add(entry.key);
        continue;
      }
      final VideoMetadataLookup? lookup = entry.lookup;
      final VideoScrapeOperationLease? lease =
          VideoScrapeOperationGate.tryEnterOperation();
      // 正在清理刮削资料：这一条和剩下的都不算处理完，调用方记着、之后再拉。
      if (lease == null) break;
      try {
        final PersistedVideoMetadata persisted = await store.apply(
          target,
          lookup == null ? entry.work : withLookupIdentity(entry.work, lookup),
        );
        // 落库后把 updatedAt 钉成 host 的戳：apply 写的是本机 now，会让两台互为
        // host 的设备无限乒乓、也让 host 下一次更新被误判为旧（审查 #3）。
        await db.setVideoMetadataWorkUpdatedAt(
          persisted.workId,
          entry.updatedAt,
        );
      } finally {
        lease.release();
      }
      applied += 1;
      settled.add(entry.key);
    } catch (e, stack) {
      settled.add(entry.key);
      onError?.call(e, stack);
    }
  }
  return RemoteVideoMetadataApplyResult(
    applied: applied,
    deferred: deferred,
    settled: settled,
  );
}
