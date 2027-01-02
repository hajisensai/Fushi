import 'package:drift/drift.dart' show Expression, TypedResult;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart'
    show DiscoveryDownloadTask;
import 'package:fushi_engine/media/video/discovery/video_media_reference_codec.dart'
    show decodeDownloadWorkOwnership;
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/metadata/download_confirmed_identity.dart'
    show
        VideoDownloadJobDisc,
        downloadJobImportedVideoPaths,
        videoDownloadJobDiscs;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/video/video_subscription_updates.dart';
import 'package:fushi/src/ops/ctl_data_wire.dart'
    show kCtlDirectDownloadIdPrefix;
import 'package:fushi/src/ops/ctl_locked_works.dart';

typedef _Identity = ({String provider, String externalId});

/// 下载中心里属于上锁（未解锁）作品的任务与订阅。任务清单与订阅清单都问它，不各自拿行上的
/// 一两个字段判：任务的 `collectionId` 入库之后才写（电影、原盘一直没有），订阅的
/// `collectionId` 下载流程从不回写，标题又是发布名，光看行自己认不出来。
///
/// 任务属于上锁作品（#6293：一律按已记录的作品归属判定，绝不拿任务标题猜测）：
/// - 管线任务：归进了上锁的合集（`collectionId`）、`identityJson` 里显式记录了上锁作品归属
///   （创建时绑定或非视频发现导入完成后回写的 `ownerWorkKeys`）、下到库里的文件是上锁的视频、
///   元数据身份就是上锁作品的（还没下完的新一集），或者是上锁作品的订阅拉起的；
/// - 直链任务（[directTasks]）：任务上显式记录的 `ownerWorkKey` 或导入结果
///   `importOutcome.importedKeys` 命中上锁作品。
/// - 没有任何归属记录的自由手动任务 / 直链任务在绑定或入库前不被按标题猜隐。
///
/// 订阅属于上锁作品：归属上锁合集（`collectionId` 或 [subscribedVideoCollectionIds]）、
/// 拉起过上锁作品的任务、元数据身份或标题是上锁作品的。
final class CtlLockedDownloads {
  const CtlLockedDownloads._(this.works, this._jobs, this._subscriptions);

  static Future<CtlLockedDownloads> load(
    FushiDatabase db, {
    Iterable<DiscoveryDownloadTask> directTasks =
        const <DiscoveryDownloadTask>[],
  }) async {
    final CtlLockedWorks works = await CtlLockedWorks.load(db);
    final MediaVisibility v = works.visibility;
    if (!v.hidesAnything) {
      return CtlLockedDownloads._(works, const <String>{}, const <String>{});
    }
    final List<VideoDownloadJobRow> jobs = await db.getVideoDownloadJobs();
    final List<VideoDownloadSubscriptionRow> subscriptions = await db
        .getVideoDownloadSubscriptions();
    final Map<String, List<VideoDownloadSubscriptionItemRow>> items =
        <String, List<VideoDownloadSubscriptionItemRow>>{
          for (final VideoDownloadSubscriptionRow s in subscriptions)
            s.subscriptionId: await db.getVideoDownloadSubscriptionItems(
              s.subscriptionId,
            ),
        };
    final Set<String> byFile = await _jobsWithLockedFiles(db, v);
    bool hidesCollection(int? id) => id != null && v.hidesCollection(id);

    final Set<String> lockedJobs = <String>{
      for (final VideoDownloadJobRow job in jobs)
        if (hidesCollection(job.collectionId) ||
            byFile.contains(job.jobId) ||
            decodeDownloadWorkOwnership(
              job.identityJson,
            ).any(works.hidesOwnerKey))
          job.jobId,
      for (final DiscoveryDownloadTask task in directTasks)
        if (_directTaskOwnedByLockedWork(task, works))
          '$kCtlDirectDownloadIdPrefix${task.taskId}',
    };
    // 上锁作品的元数据身份：刮削认定的，加上已经认出来的任务带的。
    final Set<_Identity> identities = <_Identity>{
      for (final VideoDownloadJobRow job in jobs)
        if (lockedJobs.contains(job.jobId))
          ?_identity(job.metadataProvider, job.externalId),
    };
    final Map<String, int> collectionByIdentity = <String, int>{};
    for (final MapEntry<_Identity, VideoMetadataWorkRow> e
        in (await db.getVideoMetadataWorksByProviderIdentities(<_Identity>[
          for (final VideoDownloadJobRow job in jobs)
            ?_raw(job.metadataProvider, job.externalId),
          for (final VideoDownloadSubscriptionRow s in subscriptions)
            ?_raw(s.metadataProvider, s.externalId),
        ])).entries) {
      final VideoMetadataWorkRow work = e.value;
      final String? bookUid = work.bookUid;
      if (!hidesCollection(work.collectionId) &&
          (bookUid == null || !v.hidesVideo(bookUid))) {
        continue;
      }
      identities.add(_identity(e.key.provider, e.key.externalId)!);
      if (work.collectionId case final int id) {
        collectionByIdentity[providerIdentityKey(
              e.key.provider,
              e.key.externalId,
            )] =
            id;
      }
    }
    for (final VideoDownloadJobRow job in jobs) {
      if (identities.contains(
        _identity(job.metadataProvider, job.externalId),
      )) {
        lockedJobs.add(job.jobId);
      }
    }

    final List<VideoDownloadJobRow> known = <VideoDownloadJobRow>[
      for (final VideoDownloadJobRow job in jobs)
        if (hidesCollection(job.collectionId)) job,
    ];
    final List<MediaCollectionRow> collections = <MediaCollectionRow>[
      for (final MediaCollectionRow c in await db.getAllMediaCollections())
        if (v.hidesCollection(c.id)) c,
    ];
    final Set<String> lockedSubscriptions = <String>{
      for (final VideoDownloadSubscriptionRow s in subscriptions)
        if (hidesCollection(s.collectionId) ||
            works.names(s.title) ||
            identities.contains(_identity(s.metadataProvider, s.externalId)) ||
            items[s.subscriptionId]!.any(
              (VideoDownloadSubscriptionItemRow i) =>
                  lockedJobs.contains(i.jobId),
            ) ||
            subscribedVideoCollectionIds(
              subscriptions: <VideoDownloadSubscriptionRow>[s],
              itemsBySubscription: items,
              jobs: known,
              collectionIdByProviderIdentity: collectionByIdentity,
              collections: collections,
            ).any(v.hidesCollection))
          s.subscriptionId,
    };
    return CtlLockedDownloads._(works, <String>{
      ...lockedJobs,
      for (final String id in lockedSubscriptions)
        for (final VideoDownloadSubscriptionItemRow item in items[id]!)
          ?item.jobId,
    }, lockedSubscriptions);
  }

  static bool _directTaskOwnedByLockedWork(
    DiscoveryDownloadTask task,
    CtlLockedWorks works,
  ) {
    final String? ownerKey = task.ownerWorkKey;
    if (ownerKey != null && works.hidesOwnerKey(ownerKey)) return true;
    final List<String> importedKeys =
        task.importOutcome?.importedKeys ?? const <String>[];
    return importedKeys.any(works.hidesOwnerKey);
  }

  final CtlLockedWorks works;
  final Set<String> _jobs;
  final Set<String> _subscriptions;

  bool hidesJob(String jobId) => _jobs.contains(jobId);

  bool hidesSubscription(String subscriptionId) =>
      _subscriptions.contains(subscriptionId);

  /// 下到库里的文件（散装视频或整盘）是上锁视频的任务。
  static Future<Set<String>> _jobsWithLockedFiles(
    FushiDatabase db,
    MediaVisibility v,
  ) async {
    final Set<String> paths = <String>{
      for (final TypedResult r
          in await (db.selectOnly(db.videoBooks)
                ..addColumns(<Expression<Object>>[
                  db.videoBooks.bookUid,
                  db.videoBooks.videoPath,
                ]))
              .get())
        if (v.hidesVideo(r.read(db.videoBooks.bookUid)!))
          normalizeVideoPath(
            rootRegistry.localPathOrEmpty(
              r.readWithConverter<StoredPath?, String>(db.videoBooks.videoPath),
            ),
          ),
    };
    if (paths.isEmpty) return const <String>{};
    final Map<String, List<VideoDownloadJobFileRow>> discs =
        <String, List<VideoDownloadJobFileRow>>{};
    for (final VideoDownloadJobFileRow f
        in await db.getPlacedDiscVideoDownloadJobFiles()) {
      (discs[f.jobId] ??= <VideoDownloadJobFileRow>[]).add(f);
    }
    return <String>{
      for (final VideoDownloadJobFileRow f
          in await db.getImportedVideoDownloadJobFiles())
        if (downloadJobImportedVideoPaths(<VideoDownloadJobFileRow>[
          f,
        ]).any(paths.contains))
          f.jobId,
      for (final MapEntry<String, List<VideoDownloadJobFileRow>> e
          in discs.entries)
        if (videoDownloadJobDiscs(e.value)
            .map((VideoDownloadJobDisc d) => normalizeVideoPath(d.rootPath))
            .any(
              (String root) => paths.any(
                (String path) => path == root || p.isWithin(root, path),
              ),
            ))
          e.key,
    };
  }

  static _Identity? _raw(String? provider, String? externalId) =>
      provider == null || externalId == null
      ? null
      : (provider: provider, externalId: externalId);

  /// 身份按 [videoIdentityFold] 比（与库里按身份找任务 / 订阅同一口径）。
  static _Identity? _identity(String? provider, String? externalId) =>
      provider == null || externalId == null
      ? null
      : (
          provider: videoIdentityFold(provider),
          externalId: videoIdentityFold(externalId),
        );
}
