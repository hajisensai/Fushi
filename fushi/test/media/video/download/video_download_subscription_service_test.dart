import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:sqlite3/common.dart' show CommonDatabase;

import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import '../../../helpers/real_until.dart';

const int _nowAt = 1000;

/// 用户 BT 站（测试数据）：provider id = `nyaa:<siteId>`，候选的 instance = siteId。
/// 订阅行上存的仍是旧内置源写法 `nyaa`，由注册表解析到这个站。
const String _nyaaSiteId = 'site-nyaa';
const String _nyaaProviderId = 'nyaa:$_nyaaSiteId';

Future<FushiDatabase> _openDatabase() async {
  final FushiDatabase database = FushiDatabase.forTesting(
    NativeDatabase.memory(
      setup: (CommonDatabase raw) => raw.execute('PRAGMA foreign_keys = ON'),
    ),
  );
  addTearDown(database.close);
  return database;
}

Future<int> _insertVideoSource(FushiDatabase database) =>
    database.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Managed videos',
        mediaKind: 'video',
        rootPath: r'D:\Videos',
        createdAt: _nowAt,
      ),
    );

Future<void> _insertSubscription(
  FushiDatabase database, {
  required String id,
  required int sourceId,
  required String resourceProvider,
  required String mediaKind,
  required String discoveryCategory,
  required Map<String, Object?> filters,
  String mode = 'ongoing',
  int? startAfterEpisode,
  int? season,
}) => database.upsertVideoDownloadSubscription(
  VideoDownloadSubscriptionsCompanion.insert(
    subscriptionId: id,
    resourceProvider: resourceProvider,
    metadataProvider: const Value<String?>('anilist'),
    externalId: Value<String?>('media-$id'),
    mediaKind: mediaKind,
    discoveryCategory: Value<String?>(discoveryCategory),
    title: 'Example Show',
    season: Value<int?>(season),
    searchQuery: 'Example Show',
    filterJson: Value<String>(jsonEncode(filters)),
    mode: Value<String>(mode),
    startAfterEpisode: Value<int?>(startAfterEpisode),
    backendKind: 'embedded',
    backendProfileId: const Value<String?>('embedded'),
    fingerprint: 'backend-fingerprint',
    category: const Value<String?>('fushi-video'),
    targetSourceId: Value<int?>(sourceId),
    createdAt: _nowAt,
    updatedAt: _nowAt,
    nextCheckAt: const Value<int?>(_nowAt),
  ),
);

Future<String> _persistFakeJob(
  FushiDatabase database,
  VideoDownloadEnqueueRequest request,
  String jobId,
) async {
  await database.upsertVideoDownloadJob(
    VideoDownloadJobsCompanion.insert(
      jobId: jobId,
      resourceProvider: persistedVideoResourceProviderId(request.resource),
      selectedResourceId: request.resource.remoteId,
      resourceTitle: Value<String?>(request.resource.title),
      torrentHash: Value<String?>(request.resource.infoHash),
      metadataProvider: Value<String?>(request.media.providerId),
      externalId: Value<String?>(request.media.mediaId),
      mediaKind: request.media.mediaKind.name,
      discoveryCategory: Value<String?>(request.media.discoveryCategory.name),
      title: request.media.title,
      season: Value<int?>(request.media.season),
      backendKind: request.backendTarget.kind,
      backendProfileId: Value<String?>(request.backendTarget.profileId),
      fingerprint: request.backendTarget.fingerprint,
      category: Value<String?>(request.backendTarget.category),
      targetSourceId: Value<int?>(request.targetSourceId),
      subtitlePolicy: Value<String>(request.subtitlePolicy.name),
      createdAt: _nowAt,
      updatedAt: _nowAt,
    ),
  );
  return jobId;
}

VideoDownloadSubscriptionService _service({
  required FushiDatabase database,
  required VideoResourceProvider provider,
  required VideoDownloadSubscriptionEnqueue enqueue,
  Duration checkInterval = const Duration(minutes: 15),
  Duration leaseDuration = const Duration(minutes: 2),
  int autoRetryBudget = kVideoDownloadSubscriptionAutoRetryBudget,
  DateTime Function()? now,
}) {
  final VideoDownloadSubscriptionService service =
      VideoDownloadSubscriptionService(
        database: database,
        resourceRegistry: VideoResourceRegistry(<VideoResourceProvider>[
          provider,
        ]),
        enqueue: enqueue,
        workerId: 'subscription-test-worker',
        checkInterval: checkInterval,
        leaseDuration: leaseDuration,
        autoRetryBudget: autoRetryBudget,
        now: now ?? () => DateTime.fromMillisecondsSinceEpoch(_nowAt),
      );
  addTearDown(service.dispose);
  return service;
}

/// 等订阅行到达 [predicate]。轮询只是「等事件」，正确性不依赖等待时长；
/// 截止时间只是失败时的活性上限。
Future<VideoDownloadSubscriptionRow> _waitForSubscription(
  FushiDatabase database,
  String subscriptionId,
  bool Function(VideoDownloadSubscriptionRow row) predicate,
) async {
  VideoDownloadSubscriptionRow? found;
  await untilRealAsync(
    () async {
      final VideoDownloadSubscriptionRow? row = await database
          .getVideoDownloadSubscription(subscriptionId);
      if (row != null && predicate(row)) found = row;
      return found != null;
    },
    what: '订阅 $subscriptionId 到达预期状态',
    interval: const Duration(milliseconds: 10),
  );
  return found!;
}

void main() {
  // pr5092-sub-episode-space：发布组从 [00] 起编，库内 [00]..[10] 已对齐成规范
  // E01..E11。订阅只用规范编号一个空间：新发布 [11] 是 E12（要下），[10] 是 E11
  // （已在库，不重下）；按旧发布编号存的存量条目迁到规范编号后判断照旧一致。
  group('订阅条目与存在判据共用规范集号（零起编号发布组）', () {
    Future<void> seedLegacyItems(FushiDatabase database, String id) async {
      // 旧版按发布编号成键：[01]..[10] → S01E01..S01E10（[00] 在旧版被丢弃）。
      for (int release = 1; release <= 10; release++) {
        await database.upsertVideoDownloadSubscriptionItem(
          VideoDownloadSubscriptionItemsCompanion.insert(
            subscriptionId: id,
            logicalItemKey: 'S01E${release.toString().padLeft(2, '0')}',
            resourceProvider: _nyaaProviderId,
            selectedResourceId: 'legacy-$release',
            title: _zeroBasedReleaseTitle(release),
            season: const Value<int?>(1),
            episode: Value<int?>(release),
            status: const Value<String>(
              VideoDownloadSubscriptionItemStatus.processed,
            ),
            discoveredAt: _nowAt,
            updatedAt: _nowAt,
          ),
        );
      }
    }

    Future<
      ({
        List<VideoDownloadEnqueueRequest> enqueued,
        List<VideoDownloadSubscriptionItemRow> items,
      })
    >
    runCheck({required bool legacyItems}) async {
      const String id = 'zero-based';
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: id,
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        filters: <String, Object?>{
          'strict': true,
          'releaseGroup': 'SubsPlease',
          'resolution': '1080p',
          'trustedOnly': true,
        },
      );
      await _insertZeroBasedAlignedWork(
        database,
        sourceId: sourceId,
        externalId: 'media-$id',
      );
      if (legacyItems) await seedLegacyItems(database, id);
      final List<VideoDownloadEnqueueRequest> enqueued =
          <VideoDownloadEnqueueRequest>[];
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: _FakeResourceProvider(
          id: _nyaaProviderId,
          candidates: <VideoResourceCandidate>[
            for (final int release in <int>[9, 10, 11])
              _candidate(
                remoteId: 'release-$release',
                mediaTitle: _zeroBasedReleaseTitle(release),
              ),
          ],
        ),
        enqueue: (VideoDownloadEnqueueRequest request) async {
          enqueued.add(request);
          return _persistFakeJob(
            database,
            request,
            'job-${request.resource.remoteId}',
          );
        },
      );

      await service.checkNow();

      return (
        enqueued: enqueued,
        items: await database.getVideoDownloadSubscriptionItems(id),
      );
    }

    test('新发布 [11] 识别为 E12 并下载，[10] 不重下', () async {
      final ({
        List<VideoDownloadEnqueueRequest> enqueued,
        List<VideoDownloadSubscriptionItemRow> items,
      })
      result = await runCheck(legacyItems: false);

      expect(
        result.enqueued.map((VideoDownloadEnqueueRequest r) {
          return (r.resource.remoteId, r.media.episode);
        }),
        <(String, int?)>[('release-11', 12)],
      );
      final Map<String, VideoDownloadSubscriptionItemRow> byKey =
          <String, VideoDownloadSubscriptionItemRow>{
            for (final VideoDownloadSubscriptionItemRow item in result.items)
              item.logicalItemKey: item,
          };
      expect(byKey.keys.toSet(), <String>{'S01E10', 'S01E11', 'S01E12'});
      expect(byKey['S01E10']!.title, _zeroBasedReleaseTitle(9));
      expect(
        byKey['S01E10']!.status,
        VideoDownloadSubscriptionItemStatus.skipped,
      );
      expect(byKey['S01E11']!.title, _zeroBasedReleaseTitle(10));
      expect(
        byKey['S01E11']!.status,
        VideoDownloadSubscriptionItemStatus.skipped,
      );
      expect(byKey['S01E12']!.title, _zeroBasedReleaseTitle(11));
      expect(byKey['S01E12']!.episode, 12);
      expect(byKey['S01E12']!.jobId, 'job-release-11');
    });

    test('按发布编号存的存量条目迁到规范编号，判断与新条目一致', () async {
      final ({
        List<VideoDownloadEnqueueRequest> enqueued,
        List<VideoDownloadSubscriptionItemRow> items,
      })
      result = await runCheck(legacyItems: true);

      expect(
        result.enqueued.map(
          (VideoDownloadEnqueueRequest r) => r.resource.remoteId,
        ),
        <String>['release-11'],
      );
      final Map<String, VideoDownloadSubscriptionItemRow> byKey =
          <String, VideoDownloadSubscriptionItemRow>{
            for (final VideoDownloadSubscriptionItemRow item in result.items)
              item.logicalItemKey: item,
          };
      // [01]..[10] 迁到 E02..E11，[11] 新建在 E12；E01 归 [00]，没有条目。
      expect(byKey.keys.toSet(), <String>{
        for (int e = 2; e <= 12; e++) 'S01E${e.toString().padLeft(2, '0')}',
      });
      for (int release = 1; release <= 10; release++) {
        final VideoDownloadSubscriptionItemRow item =
            byKey['S01E${(release + 1).toString().padLeft(2, '0')}']!;
        expect(item.title, _zeroBasedReleaseTitle(release));
        expect(item.selectedResourceId, 'legacy-$release');
        expect(item.season, 1);
        expect(item.episode, release + 1);
        expect(item.status, VideoDownloadSubscriptionItemStatus.processed);
      }
      expect(byKey['S01E12']!.jobId, 'job-release-11');
    });
  });
  // BUG-6822：发布标题里作品名末尾的裸数字可能是季号，也可能是作品名。换读法不能让已有的
  // 集再下一遍。
  group('标题末尾的裸数字', () {
    String releaseTitle(String name, int episode) =>
        '[SubsPlease] $name - ${episode.toString().padLeft(2, '0')} [1080p]';

    /// 订阅作品 [title]，站上有 `[name] - 01..03`，跑一次检查。返回派发的集号与条目键。
    Future<({List<String> enqueued, Set<String> keys, List<int?> seasons})>
    check({
      required String title,
      required String name,
      String? rival,
      int? season,
      String metadataProvider = 'anilist',
      Future<void> Function(FushiDatabase database, int sourceId)? arrange,
    }) async {
      const String id = 'numbered';
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: id,
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        season: season,
        filters: <String, Object?>{
          'strict': true,
          'releaseGroup': 'SubsPlease',
          'resolution': '1080p',
          'trustedOnly': true,
        },
      );
      await (database.update(
        database.videoDownloadSubscriptions,
      )..where((tbl) => tbl.subscriptionId.equals(id))).write(
        VideoDownloadSubscriptionsCompanion(
          title: Value<String>(title),
          metadataProvider: Value<String?>(metadataProvider),
        ),
      );
      await arrange?.call(database, sourceId);
      final List<VideoDownloadEnqueueRequest> enqueued =
          <VideoDownloadEnqueueRequest>[];
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: _FakeResourceProvider(
          id: _nyaaProviderId,
          candidates: <VideoResourceCandidate>[
            for (int e = 1; e <= 3; e++)
              _candidate(
                remoteId: 'release-$e',
                mediaTitle: releaseTitle(name, e),
              ),
            // 同一批结果里的另一种写法，做种少一些。
            if (rival != null)
              for (int e = 1; e <= 3; e++)
                _candidate(
                  remoteId: 'rival-$e',
                  mediaTitle: releaseTitle(rival, e),
                  seeders: 5,
                ),
          ],
        ),
        enqueue: (VideoDownloadEnqueueRequest request) async {
          enqueued.add(request);
          return _persistFakeJob(
            database,
            request,
            'job-${request.resource.remoteId}',
          );
        },
      );
      await service.checkNow();
      return (
        enqueued: <String>[
          for (final VideoDownloadEnqueueRequest r in enqueued)
            r.resource.remoteId,
        ],
        keys: <String>{
          for (final VideoDownloadSubscriptionItemRow item
              in await database.getVideoDownloadSubscriptionItems(id))
            item.logicalItemKey,
        },
        seasons: <int?>[
          for (final VideoDownloadEnqueueRequest r in enqueued) r.media.season,
        ],
      );
    }

    /// 旧版本下好的第 1、2 集：数字当季号，整理进 `Season 0N/`。
    Future<void> legacyJobs(
      FushiDatabase database,
      int sourceId, {
      required String title,
      required String name,
      required int number,
      String metadataProvider = 'anilist',
      String externalId = 'media-numbered',
    }) async {
      for (int e = 1; e <= 2; e++) {
        await database.upsertVideoDownloadJob(
          VideoDownloadJobsCompanion.insert(
            jobId: 'legacy-$e',
            resourceProvider: 'other-indexer',
            selectedResourceId: 'legacy-$e',
            metadataProvider: Value<String?>(metadataProvider),
            externalId: Value<String?>(externalId),
            mediaKind: 'tv',
            title: title,
            season: Value<int?>(number),
            backendKind: 'embedded',
            fingerprint: 'backend-fingerprint',
            targetSourceId: Value<int?>(sourceId),
            lifecycle: const Value<String>('completed'),
            createdAt: _nowAt,
            updatedAt: _nowAt,
          ),
        );
        await database.upsertVideoDownloadJobFile(
          VideoDownloadJobFilesCompanion.insert(
            jobId: 'legacy-$e',
            originalRelativePath: '${releaseTitle(name, e)}.mkv',
            currentRelativePath:
                '$title/Season 0$number/$title - S0${number}E0$e.mkv',
            season: Value<int?>(number),
            episode: Value<int?>(e),
            status: const Value<String>(VideoDownloadJobFileStatus.organized),
            createdAt: _nowAt,
            updatedAt: _nowAt,
          ),
        );
      }
    }

    /// 另一条旧订阅派过的 [episodes]：任务记录已删，条目还在。
    Future<void> oldItems(
      FushiDatabase database,
      int sourceId,
      String title,
      int number,
      List<int> episodes,
    ) async {
      await _insertSubscription(
        database,
        id: 'old',
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        filters: const <String, Object?>{},
      );
      await (database.update(
        database.videoDownloadSubscriptions,
      )..where((tbl) => tbl.subscriptionId.equals('old'))).write(
        const VideoDownloadSubscriptionsCompanion(
          externalId: Value<String?>('media-numbered'),
          enabled: Value<bool>(false),
        ),
      );
      for (final int e in episodes) {
        await database.upsertVideoDownloadSubscriptionItem(
          VideoDownloadSubscriptionItemsCompanion.insert(
            subscriptionId: 'old',
            logicalItemKey: 'S0${number}E0$e',
            resourceProvider: _nyaaProviderId,
            selectedResourceId: 'old-$e',
            title: releaseTitle(title == 'Show' ? 'Show 2' : title, e),
            season: Value<int?>(number),
            episode: Value<int?>(e),
            status: const Value<String>(
              VideoDownloadSubscriptionItemStatus.queued,
            ),
            discoveredAt: _nowAt,
            updatedAt: _nowAt,
          ),
        );
      }
    }

    /// 库里已刮好的作品：[files] 是文件路径 → 绑定的 (季, 集)。默认主源是 AniList（一季一个条目，
    /// 季行没记条目 id，[entrySeason] 除外），[supplementId] 是补充资料带来的整部剧 TMDB id；[standalone] 时只有一个文件、没建合集；[seriesCard] 时主源是 TMDB，一张卡片装下各季。
    Future<void> scrapedWork(
      FushiDatabase database,
      int sourceId, {
      required String title,
      required Map<String, (int, int)> files,
      bool seriesCard = false,
      int? entrySeason,
      String? supplementId,
      bool standalone = false,
    }) async {
      for (final String file in files.keys) {
        await database.upsertVideoBook(
          VideoBooksCompanion(
            bookUid: Value<String>(file),
            title: Value<String>(file),
            videoPath: Value<StoredPath?>(
              rootRegistry.toStored('D:\\Videos\\$file'),
            ),
            sourceId: Value<int?>(sourceId),
          ),
        );
      }
      final int? collectionId = standalone
          ? null
          : await database.createMediaCollection(
              title,
              collectionType: 'playlist',
            );
      final int workId = await database.upsertVideoMetadataWork(
        VideoMetadataWorksCompanion.insert(
          collectionId: Value<int?>(collectionId),
          bookUid: Value<String?>(standalone ? files.keys.single : null),
          mediaType: 'tv',
          title: title,
          updatedAt: _nowAt,
        ),
      );
      await database.replaceVideoMetadataProviderIdentities(
        workId: workId,
        identities: <VideoMetadataProviderIdentitiesCompanion>[
          VideoMetadataProviderIdentitiesCompanion.insert(
            identityKey: 'work:$workId:anilist',
            provider: 'anilist',
            externalId: 'media-numbered',
            isPrimary: Value<bool>(!seriesCard),
            updatedAt: _nowAt,
          ),
          if (seriesCard || supplementId != null)
            VideoMetadataProviderIdentitiesCompanion.insert(
              identityKey: 'work:$workId:tmdb',
              provider: 'tmdb',
              externalId: supplementId ?? 'series-numbered',
              isPrimary: Value<bool>(seriesCard),
              updatedAt: _nowAt,
            ),
        ],
      );
      final Set<int> seasons = <int>{
        for (final (int season, _) in files.values) season,
      };
      await database
          .replaceVideoMetadataSeasons(workId, <VideoMetadataSeasonsCompanion>[
            for (final int season in seasons)
              VideoMetadataSeasonsCompanion.insert(
                workId: workId,
                seasonNumber: season,
                updatedAt: _nowAt,
              ),
          ]);
      if (collectionId != null) {
        for (final String file in files.keys) {
          await database.addToCollection(collectionId, MediaKind.video, file);
        }
      }
      for (final VideoMetadataSeasonRow season
          in await database.getVideoMetadataSeasons(workId)) {
        if (season.seasonNumber == entrySeason) {
          await database.replaceVideoMetadataProviderIdentities(
            seasonId: season.id,
            identities: <VideoMetadataProviderIdentitiesCompanion>[
              VideoMetadataProviderIdentitiesCompanion.insert(
                identityKey: 'season:${season.id}:anilist',
                seasonId: Value<int?>(season.id),
                provider: 'anilist',
                externalId: 'media-numbered',
                updatedAt: _nowAt,
              ),
            ],
          );
        }
        await database.replaceVideoMetadataEpisodes(
          season.id,
          <VideoMetadataEpisodesCompanion>[
            for (final MapEntry<String, (int, int)> file in files.entries)
              if (file.value.$1 == season.seasonNumber)
                VideoMetadataEpisodesCompanion.insert(
                  seasonId: season.id,
                  bookUid: Value<String?>(file.key),
                  episodeNumber: file.value.$2,
                  updatedAt: _nowAt,
                ),
          ],
        );
      }
    }

    test('作品就叫「Babylon 5」：按第 1 季下载', () async {
      final result = await check(title: 'Babylon 5', name: 'Babylon 5');
      expect(result.keys, <String>{'S01E01', 'S01E02', 'S01E03'});
      expect(result.seasons, <int?>[1, 1, 1]);
    });

    test('作品叫「Show」：Show 2 是第 2 季，只订第 1 季的不下它', () async {
      expect((await check(title: 'Show', name: 'Show 2')).keys, <String>{
        'S02E01',
        'S02E02',
        'S02E03',
      });
      expect(
        (await check(title: 'Show', name: 'Show 2', season: 1)).enqueued,
        isEmpty,
      );
      expect(
        (await check(title: 'Show', name: 'Show 2', season: 2)).enqueued,
        hasLength(3),
      );
    });

    for (final (String title, int number) in <(String, int)>[
      ('Show 2', 2),
      ('Babylon 5', 5),
      ('Show', 2),
    ]) {
      for (final int? season in <int?>[null, number]) {
        final String name = title == 'Show' ? 'Show 2' : title;
        // 数字是作品名的，没指定季就按第 1 季放新集；指定了第 [number] 季的照指定的。
        final int next = title == name && season == null ? 1 : number;
        test(
          '$title（订阅季 $season）旧版本当第 $number 季下过的集不重下，新集在第 $next 季',
          () async {
            final result = await check(
              title: title,
              name: name,
              season: season,
              arrange: (FushiDatabase database, int sourceId) => legacyJobs(
                database,
                sourceId,
                title: title,
                name: name,
                number: number,
              ),
            );
            expect(result.enqueued, <String>['release-3']);
            expect(result.seasons, <int?>[next]);
          },
        );
      }

      test('$title：任务记录已删，订阅条目还记着下的是哪条：不重下', () async {
        final result = await check(
          title: title,
          name: title == 'Show' ? 'Show 2' : title,
          arrange: (FushiDatabase database, int sourceId) async {
            await scrapedWork(
              database,
              sourceId,
              title: title,
              files: <String, (int, int)>{
                for (int e = 1; e <= 2; e++)
                  '$title S0${number}E0$e.mkv': (number, e),
              },
            );
            await oldItems(database, sourceId, title, number, <int>[1, 2]);
          },
        );
        expect(result.enqueued, <String>['release-3']);
        // 一季一个条目的卡片上只有这一季，它就是作品自己；新集接着放这一季。
        expect(result.seasons, <int?>[number]);
      });
    }

    for (final int? season in <int?>[null, 1]) {
      test('库里有真的第 5 季 22 集（订阅季 $season）：Babylon 5 - 01 照下，放第 1 季', () async {
        final result = await check(
          title: 'Babylon 5',
          name: 'Babylon 5',
          season: season,
          arrange: (FushiDatabase database, int sourceId) => scrapedWork(
            database,
            sourceId,
            title: 'Babylon 5',
            seriesCard: true,
            files: <String, (int, int)>{
              for (int e = 1; e <= 22; e++)
                'Babylon 5 S05E${'$e'.padLeft(2, '0')}.mkv': (5, e),
            },
          ),
        );
        expect(result.enqueued, <String>[
          'release-1',
          'release-2',
          'release-3',
        ]);
        expect(result.seasons, <int?>[1, 1, 1]);
      });

      // 一季一个条目的资料源没有「第 5 季」：卡片上只有第 5 季、条目又叫 Babylon 5，它就是作品自己。
      // 真是另一个条目的 22 集时会漏下，季行没记条目 id 就分不出来。
      test('同上，主源是 AniList、季行没记条目（订阅季 $season）：当成已有，不下', () async {
        final result = await check(
          title: 'Babylon 5',
          name: 'Babylon 5',
          season: season,
          arrange: (FushiDatabase database, int sourceId) => scrapedWork(
            database,
            sourceId,
            title: 'Babylon 5',
            files: <String, (int, int)>{
              for (int e = 1; e <= 22; e++)
                'Babylon 5 S05E${'$e'.padLeft(2, '0')}.mkv': (5, e),
            },
          ),
        );
        expect(result.enqueued, isEmpty);
      });
    }

    // 名字就是条目名、条目又就是这一季的（有同名文件绑在第 2 季作证），和写明季号的一样可靠，照旧比做种数。
    for (final int? season in <int?>[null, 2]) {
      test('Show Second Arc - 03 不输给 Show S2 - 03（订阅季 $season）', () async {
        final result = await check(
          title: 'Show Second Arc',
          name: 'Show Second Arc',
          rival: 'Show S2',
          season: season,
          arrange: (FushiDatabase database, int sourceId) => scrapedWork(
            database,
            sourceId,
            title: 'Show Second Arc',
            entrySeason: 2,
            files: const <String, (int, int)>{
              'Show Second Arc - 01.mkv': (2, 1),
              'Show S02E02.mkv': (2, 2),
            },
          ),
        );
        expect(result.enqueued, <String>['release-3']);
        expect(result.seasons, <int?>[2]);
      });
    }

    // 刮削时季号照文件名编、条目 id 跟着写上去：季行记着条目，也说明不了条目 Show 就是第 2 季。
    for (final int? season in <int?>[null, 1]) {
      for (final String file in <String>['Show S02E', r'Show\Season 02\']) {
        test('条目 Show，库里只有 $file..，季行记着它（订阅季 $season）：Show - 01 照下', () async {
          final result = await check(
            title: 'Show',
            name: 'Show',
            season: season,
            arrange: (FushiDatabase database, int sourceId) => scrapedWork(
              database,
              sourceId,
              title: 'Show',
              entrySeason: 2,
              files: <String, (int, int)>{
                for (int e = 1; e <= 4; e++) '${file}0$e.mkv': (2, e),
              },
            ),
          );
          expect(result.enqueued, <String>[
            'release-1',
            'release-2',
            'release-3',
          ]);
          expect(result.seasons, <int?>[1, 1, 1]);
        });
      }
    }

    for (final int? season in <int?>[null, 1]) {
      test(
        '条目 Kyojin，文件用别名 Titan S02E01（订阅季 $season）：Kyojin - 01 照下',
        () async {
          final result = await check(
            title: 'Kyojin',
            name: 'Kyojin',
            season: season,
            arrange: (FushiDatabase database, int sourceId) => scrapedWork(
              database,
              sourceId,
              title: 'Kyojin',
              entrySeason: 2,
              files: const <String, (int, int)>{
                'Titan S02E01.mkv': (2, 1),
                'Titan S02E02.mkv': (2, 2),
              },
            ),
          );
          expect(result.enqueued, <String>[
            'release-1',
            'release-2',
            'release-3',
          ]);
          expect(result.seasons, <int?>[1, 1, 1]);
        },
      );

      test('条目 Show，只有一个文件 Show S02E01、没建合集（订阅季 $season）：放第 1 季', () async {
        final result = await check(
          title: 'Show',
          name: 'Show',
          season: season,
          arrange: (FushiDatabase database, int sourceId) => scrapedWork(
            database,
            sourceId,
            title: 'Show',
            entrySeason: 2,
            standalone: true,
            files: const <String, (int, int)>{'Show S02E01.mkv': (2, 1)},
          ),
        );
        expect(result.enqueued, <String>[
          'release-1',
          'release-2',
          'release-3',
        ]);
        expect(result.seasons, <int?>[1, 1, 1]);
      });
    }

    for (final int? season in <int?>[null, 2]) {
      test(
        '条目 Show，库里只有 Show S02E01、02，站上还有 Show S2 - 03（订阅季 $season）：第 2 季第 3 集不漏',
        () async {
          final result = await check(
            title: 'Show',
            name: 'Show',
            rival: 'Show S2',
            season: season,
            arrange: (FushiDatabase database, int sourceId) => scrapedWork(
              database,
              sourceId,
              title: 'Show',
              entrySeason: 2,
              files: const <String, (int, int)>{
                'Show S02E01.mkv': (2, 1),
                'Show S02E02.mkv': (2, 2),
              },
            ),
          );
          expect(result.enqueued, <String>[
            if (season == null) ...<String>[
              'release-1',
              'release-2',
              'release-3',
            ],
            'rival-3',
          ]);
          expect(result.seasons.last, 2);
        },
      );
    }

    for (final (String file, bool recorded) in <(String, bool)>[
      ('Show Second Arc', true),
      ('Show Second Arc', false),
      ('Show', false),
    ]) {
      test(
        '条目 Show Second Arc，文件叫 $file S02E01：下载记录${recorded ? '在，不重下' : '没了，分不开，重下'}',
        () async {
          final result = await check(
            title: 'Show Second Arc',
            name: 'Show Second Arc',
            arrange: (FushiDatabase database, int sourceId) async {
              await scrapedWork(
                database,
                sourceId,
                title: 'Show Second Arc',
                entrySeason: 2,
                files: <String, (int, int)>{
                  '$file S02E01.mkv': (2, 1),
                  '$file S02E02.mkv': (2, 2),
                },
              );
              if (recorded) {
                await legacyJobs(
                  database,
                  sourceId,
                  title: 'Show Second Arc',
                  name: 'Show Second Arc',
                  number: 2,
                );
              }
            },
          );
          expect(result.enqueued, <String>[
            if (!recorded) ...<String>['release-1', 'release-2'],
            'release-3',
          ]);
        },
      );
    }

    for (final int? season in <int?>[null, 1]) {
      test('整部剧下过第 3 季、文件名没写季号：再订第 1 季（订阅季 $season）照下，不判成已有', () async {
        final result = await check(
          title: 'Show',
          name: 'Show',
          season: season,
          metadataProvider: 'tmdb',
          arrange: (FushiDatabase database, int sourceId) => legacyJobs(
            database,
            sourceId,
            title: 'Show',
            name: 'Show Third Arc',
            number: 3,
            metadataProvider: 'tmdb',
          ),
        );
        expect(result.enqueued, <String>[
          'release-1',
          'release-2',
          'release-3',
        ]);
        expect(result.seasons, <int?>[1, 1, 1]);
      });
    }

    test('续作条目入库后带上整部剧的 id：整部剧第 1 季的下载不算续作的集', () async {
      final result = await check(
        title: 'Show Second Arc',
        name: 'Show Second Arc',
        arrange: (FushiDatabase database, int sourceId) async {
          await scrapedWork(
            database,
            sourceId,
            title: 'Show Second Arc',
            supplementId: 'series-numbered',
            files: <String, (int, int)>{
              '${releaseTitle('Show Second Arc', 1)}.mkv': (1, 1),
            },
          );
          await legacyJobs(
            database,
            sourceId,
            title: 'Show',
            name: 'Show',
            number: 1,
            metadataProvider: 'tmdb',
            externalId: 'series-numbered',
          );
        },
      );
      expect(result.enqueued, <String>['release-2', 'release-3']);
    });

    test('整部剧叫 Show、要第 2 季：Show - 03 仍输给 Show S2 - 03', () async {
      final result = await check(
        title: 'Show',
        name: 'Show',
        rival: 'Show S2',
        season: 2,
        arrange: (FushiDatabase database, int sourceId) => scrapedWork(
          database,
          sourceId,
          title: 'Show',
          seriesCard: true,
          files: const <String, (int, int)>{
            'Show S02E01.mkv': (2, 1),
            'Show S02E02.mkv': (2, 2),
          },
        ),
      );
      expect(result.enqueued, <String>['rival-3']);
    });

    test('旧目录里有一集已重刮到第 1 季：只说明它自己，同目录没有依据的 01、02 按真的第 5 季算', () async {
      final result = await check(
        title: 'Babylon 5',
        name: 'Babylon 5',
        arrange: (FushiDatabase database, int sourceId) => scrapedWork(
          database,
          sourceId,
          title: 'Babylon 5',
          files: const <String, (int, int)>{
            r'Babylon 5\Season 05\Babylon 5 - S05E01.mkv': (5, 1),
            r'Babylon 5\Season 05\Babylon 5 - S05E02.mkv': (5, 2),
            r'Babylon 5\Season 05\Babylon 5 - S05E04.mkv': (1, 4),
          },
        ),
      );
      expect(result.enqueued, <String>['release-1', 'release-2', 'release-3']);
      expect(result.seasons, <int?>[1, 1, 1]);
    });

    test('资料把两季并成一季：Show 2 - 03 是 S01E15，不当成已有的 S01E03', () async {
      final result = await check(
        title: 'Show',
        name: 'Show 2',
        arrange: (FushiDatabase database, int sourceId) => scrapedWork(
          database,
          sourceId,
          title: 'Show',
          files: <String, (int, int)>{
            for (int e = 1; e <= 12; e++)
              '${releaseTitle('Show', e)}.mkv': (1, e),
            for (int e = 1; e <= 2; e++)
              '${releaseTitle('Show 2', e)}.mkv': (1, 12 + e),
          },
        ),
      );
      expect(result.enqueued, <String>['release-3']);
      expect(result.keys, contains('S01E15'));
    });

    test('旧版本按换算前的编号误跳过的集：换算变了就重新看有没有', () async {
      final result = await check(
        title: 'Babylon 5',
        name: 'Babylon 5',
        arrange: (FushiDatabase database, int sourceId) async {
          await scrapedWork(
            database,
            sourceId,
            title: 'Babylon 5',
            seriesCard: true,
            files: const <String, (int, int)>{'Babylon 5 S05E01.mkv': (5, 1)},
          );
          await database.upsertVideoDownloadSubscriptionItem(
            VideoDownloadSubscriptionItemsCompanion.insert(
              subscriptionId: 'numbered',
              logicalItemKey: 'S05E01',
              resourceProvider: _nyaaProviderId,
              selectedResourceId: 'release-1',
              title: releaseTitle('Babylon 5', 1),
              season: const Value<int?>(5),
              episode: const Value<int?>(1),
              status: const Value<String>(
                VideoDownloadSubscriptionItemStatus.skipped,
              ),
              discoveredAt: _nowAt,
              updatedAt: _nowAt,
            ),
          );
        },
      );
      expect(result.enqueued, <String>['release-1', 'release-2', 'release-3']);
    });

    for (final int? season in <int?>[null, 2]) {
      test('原名入库的「Show 2」重刮后在第 1 季（订阅季 $season）：不重下，新集按第 1 季', () async {
        final result = await check(
          title: 'Show 2',
          name: 'Show 2',
          season: season,
          arrange: (FushiDatabase database, int sourceId) => scrapedWork(
            database,
            sourceId,
            title: 'Show 2',
            files: <String, (int, int)>{
              for (int e = 1; e <= 2; e++)
                '${releaseTitle('Show 2', e)}.mkv': (1, e),
            },
          ),
        );
        expect(result.enqueued, <String>['release-3']);
        expect(result.seasons, <int?>[1]);
      });
    }

    test('入库了还没绑上分集的「Show 2 - 01」：同名发布不重下', () async {
      final result = await check(
        title: 'Show',
        name: 'Show 2',
        arrange: (FushiDatabase database, int sourceId) async {
          await scrapedWork(
            database,
            sourceId,
            title: 'Show',
            files: const <String, (int, int)>{'Show S01E01.mkv': (1, 1)},
          );
          final String uid = '${releaseTitle('Show 2', 1)}.mkv';
          await database.upsertVideoBook(
            VideoBooksCompanion(
              bookUid: Value<String>(uid),
              title: Value<String>(uid),
              videoPath: Value<StoredPath?>(
                rootRegistry.toStored('D:\\Videos\\$uid'),
              ),
              sourceId: Value<int?>(sourceId),
            ),
          );
          await database.addToCollection(
            (await database.getAllMediaCollections()).single.id,
            MediaKind.video,
            uid,
          );
        },
      );
      expect(result.enqueued, <String>['release-2', 'release-3']);
    });
  });
  // BUG-4270：同一 infohash 已被别的 provider / remoteId（AI 下视频、发现页、
  // 另一个索引器）建的任务管着。订阅认既有任务只有一套判据：预扫描按 infohash
  // 也能认出它，且 AlreadyQueued 只是并发竞态的兜底；两条路都走同一段生命周期
  // 处理——仍算数才挂上去，failed 按预算恢复，绝不无条件标 queued 挂在死任务上。
  group('same-infohash job from another provider', () {
    Future<(FushiDatabase, int)> seedDup() async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'dup',
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        season: 1,
        startAfterEpisode: 1,
        filters: <String, Object?>{
          'strict': true,
          'releaseGroup': 'SubsPlease',
          'resolution': '1080p',
          'trustedOnly': true,
          'nyaaCategory': '1_2',
        },
      );
      return (database, sourceId);
    }

    Future<void> insertForeignJob(
      FushiDatabase database, {
      required int sourceId,
      required String? infoHash,
      required String lifecycle,
    }) => database.upsertVideoDownloadJob(
      VideoDownloadJobsCompanion.insert(
        jobId: 'foreign-job',
        resourceProvider: 'other-indexer',
        selectedResourceId: 'elsewhere-1',
        torrentHash: Value<String?>(infoHash),
        mediaKind: 'tv',
        title: 'Example Show',
        backendKind: 'embedded',
        fingerprint: 'backend-fingerprint',
        targetSourceId: Value<int?>(sourceId),
        lifecycle: Value<String>(lifecycle),
        createdAt: _nowAt,
        updatedAt: _nowAt,
      ),
    );

    final VideoResourceCandidate candidate = _candidate(
      remoteId: 'episode-1',
      episode: 1,
    );

    test('active job is recognised by infohash without enqueueing', () async {
      final (FushiDatabase database, int sourceId) = await seedDup();
      await insertForeignJob(
        database,
        sourceId: sourceId,
        infoHash: candidate.infoHash,
        lifecycle: VideoDownloadJobLifecycle.active,
      );
      int enqueueCalls = 0;
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: _FakeResourceProvider(
          id: _nyaaProviderId,
          candidates: <VideoResourceCandidate>[candidate],
        ),
        enqueue: (VideoDownloadEnqueueRequest request) async {
          enqueueCalls++;
          return 'unexpected';
        },
      );

      await service.checkNow();

      expect(enqueueCalls, 0);
      final VideoDownloadSubscriptionItemRow item =
          (await database.getVideoDownloadSubscriptionItems('dup')).single;
      expect(item.status, VideoDownloadSubscriptionItemStatus.queued);
      expect(item.jobId, 'foreign-job');
      expect(item.error, isNull);
      expect(await database.getVideoDownloadJobs(), hasLength(1));
    });

    test(
      'failed job with a usable source is revived, not attached as queued',
      () async {
        final (FushiDatabase database, int sourceId) = await seedDup();
        await insertForeignJob(
          database,
          sourceId: sourceId,
          infoHash: candidate.infoHash,
          lifecycle: VideoDownloadJobLifecycle.failed,
        );
        int enqueueCalls = 0;
        final VideoDownloadSubscriptionService service = _service(
          database: database,
          provider: _FakeResourceProvider(
            id: _nyaaProviderId,
            candidates: <VideoResourceCandidate>[candidate],
          ),
          enqueue: (VideoDownloadEnqueueRequest request) async {
            enqueueCalls++;
            throw const VideoDownloadAlreadyQueued(
              'This torrent is already queued by job foreign-job (failed)',
              existingJobId: 'foreign-job',
              existingLifecycle: VideoDownloadJobLifecycle.failed,
            );
          },
        );

        await service.checkNow();

        expect(enqueueCalls, 0, reason: '预扫描按 infohash 认出既有任务');
        final VideoDownloadJobRow job = (await database.getVideoDownloadJob(
          'foreign-job',
        ))!;
        expect(job.lifecycle, VideoDownloadJobLifecycle.active);
        final VideoDownloadSubscriptionItemRow item =
            (await database.getVideoDownloadSubscriptionItems('dup')).single;
        expect(item.status, VideoDownloadSubscriptionItemStatus.queued);
        expect(item.jobId, 'foreign-job');
      },
    );

    test(
      'AlreadyQueued race fallback runs the same lifecycle handling',
      () async {
        final (FushiDatabase database, int sourceId) = await seedDup();
        int enqueueCalls = 0;
        final VideoDownloadSubscriptionService service = _service(
          database: database,
          provider: _FakeResourceProvider(
            id: _nyaaProviderId,
            candidates: <VideoResourceCandidate>[candidate],
          ),
          enqueue: (VideoDownloadEnqueueRequest request) async {
            enqueueCalls++;
            // 预扫描之后别处刚建了同种任务，且它已停在 failed。
            await insertForeignJob(
              database,
              sourceId: sourceId,
              infoHash: null,
              lifecycle: VideoDownloadJobLifecycle.failed,
            );
            throw const VideoDownloadAlreadyQueued(
              'This torrent is already queued by job foreign-job (failed)',
              existingJobId: 'foreign-job',
              existingLifecycle: VideoDownloadJobLifecycle.failed,
            );
          },
        );

        await service.checkNow();

        expect(enqueueCalls, 1);
        final VideoDownloadJobRow job = (await database.getVideoDownloadJob(
          'foreign-job',
        ))!;
        expect(
          job.lifecycle,
          VideoDownloadJobLifecycle.active,
          reason: 'failed 任务走恢复，不是无条件标 queued 挂在死任务上',
        );
        final VideoDownloadSubscriptionItemRow item =
            (await database.getVideoDownloadSubscriptionItems('dup')).single;
        expect(item.status, VideoDownloadSubscriptionItemStatus.queued);
        expect(item.jobId, 'foreign-job');
        expect(await database.getVideoDownloadJobs(), hasLength(1));
      },
    );
  });

  test(
    'Nyaa strict rules include the selected first episode and persist outbox',
    () async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'anime',
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        season: 1,
        startAfterEpisode: 1,
        filters: <String, Object?>{
          'strict': true,
          'releaseGroup': 'SubsPlease',
          'resolution': '1080p',
          'trustedOnly': true,
          'nyaaCategory': '1_2',
        },
      );
      final _FakeResourceProvider provider = _FakeResourceProvider(
        id: _nyaaProviderId,
        candidates: <VideoResourceCandidate>[
          _candidate(remoteId: 'old', episode: 1),
          _candidate(remoteId: 'wrong-group', episode: 2, group: 'Other'),
          _candidate(
            remoteId: 'wrong-resolution',
            episode: 2,
            resolution: '720p',
          ),
          _candidate(remoteId: 'untrusted', episode: 2, trusted: false),
          _candidate(remoteId: 'episode-2-low', episode: 2, seeders: 2),
          _candidate(remoteId: 'episode-2-best', episode: 2, seeders: 20),
          _candidate(remoteId: 'episode-3', episode: 3, seeders: 5),
        ],
      );
      final List<VideoDownloadEnqueueRequest> enqueued =
          <VideoDownloadEnqueueRequest>[];
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: provider,
        enqueue: (VideoDownloadEnqueueRequest request) async {
          final List<VideoDownloadSubscriptionItemRow> outbox = await database
              .getVideoDownloadSubscriptionItems('anime');
          expect(
            outbox.any(
              (VideoDownloadSubscriptionItemRow item) =>
                  item.selectedResourceId == request.resource.remoteId &&
                  item.status == VideoDownloadSubscriptionItemStatus.discovered,
            ),
            isTrue,
            reason: 'enqueue 外部动作前必须先持久化逻辑集选择',
          );
          enqueued.add(request);
          return _persistFakeJob(database, request, 'job-${enqueued.length}');
        },
      );

      await service.checkNow();

      expect(service.checkInterval, const Duration(minutes: 15));
      expect(
        enqueued.map(
          (VideoDownloadEnqueueRequest value) => value.resource.remoteId,
        ),
        <String>['old', 'episode-2-best', 'episode-3'],
      );
      final List<VideoDownloadSubscriptionItemRow> items = await database
          .getVideoDownloadSubscriptionItems('anime');
      expect(
        items.map(
          (VideoDownloadSubscriptionItemRow value) => value.logicalItemKey,
        ),
        <String>['S01E01', 'S01E02', 'S01E03'],
      );
      expect(
        items.every(
          (VideoDownloadSubscriptionItemRow item) =>
              item.status == VideoDownloadSubscriptionItemStatus.queued &&
              item.jobId != null,
        ),
        isTrue,
      );
      final VideoDownloadSubscriptionRow row = (await database
          .getVideoDownloadSubscription('anime'))!;
      expect(
        row.nextCheckAt,
        _nowAt + const Duration(minutes: 15).inMilliseconds,
      );
      expect(row.retryCount, 0);
      expect(row.lastError, isNull);
    },
  );

  /// BUG-1746：订阅曾把「派过任务」（jobId != null）当成「这一集搞定了」。
  /// 任务被取消或失败之后 jobId 依然挂在条目上，旧判据每轮都 continue，那一集
  /// 就再也不会被下——用户看到的是「订阅只下了中间几集」，而面板上毫无异常。
  /// 实测现场：某条订阅 13 集里 ep01/02 卡在「内置下载引擎运行时缺失」、
  /// ep03-08 被取消，全部再没重试过。
  ///
  /// 分界线按「是谁决定不下的」划：系统故障该重试，用户取消该尊重。
  group('BUG-1746 订阅重试判据', () {
    /// 跑一轮订阅检查，返回本轮入队的 remoteId。
    ///
    /// [atMs] 必须随轮次前进：`_drain()` 只认领**已到期**的订阅
    /// （`claimNextVideoDownloadSubscription(nowAt:)`），第一轮跑完
    /// `nextCheckAt = 当前 + checkInterval`。若两轮用同一个时刻，第二轮根本
    /// 认领不到订阅、整轮空转——那样「没有重复入队」的断言会变成假绿，
    /// 测的是「压根没跑」而不是「跑了但正确地没派」。
    Future<List<String>> runRound(
      FushiDatabase database, {
      required List<String> alreadyEnqueued,
      required int atMs,
    }) async {
      final List<String> enqueued = <String>[];
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        now: () => DateTime.fromMillisecondsSinceEpoch(atMs),
        provider: _FakeResourceProvider(
          id: _nyaaProviderId,
          candidates: <VideoResourceCandidate>[
            _candidate(remoteId: 'ep-1', episode: 1),
          ],
        ),
        enqueue: (VideoDownloadEnqueueRequest request) async {
          enqueued.add(request.resource.remoteId);
          return _persistFakeJob(
            database,
            request,
            'job-${alreadyEnqueued.length + enqueued.length}',
          );
        },
      );
      await service.checkNow();
      return enqueued;
    }

    /// 第二轮的时刻：第一轮的 nextCheckAt 之后。
    const int secondRoundAt = _nowAt + 3600 * 1000;

    Future<FushiDatabase> seed() async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'anime',
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        season: 1,
        startAfterEpisode: 1,
        filters: <String, Object?>{
          'strict': true,
          'releaseGroup': 'SubsPlease',
          'resolution': '1080p',
          'trustedOnly': true,
          'nyaaCategory': '1_2',
        },
      );
      return database;
    }

    /// 直接改 lifecycle：生产里由流水线/用户操作写，这里只关心订阅怎么读它。
    Future<void> setLifecycle(
      FushiDatabase database,
      String jobId,
      String lifecycle,
    ) => database.customStatement(
      'UPDATE video_download_jobs SET lifecycle = ? WHERE job_id = ?',
      <Object?>[lifecycle, jobId],
    );

    /// 「重新派」的落地形式是**恢复既有任务**，不是再造一份：任务表对
    /// (fingerprint, resourceProvider, selectedResourceId) 没有唯一约束，克隆
    /// 会在持续性故障下每轮堆一条死任务行。
    Future<void> expectRevivedInPlace(FushiDatabase database) async {
      final List<VideoDownloadJobRow> jobs = await database
          .getVideoDownloadJobs();
      expect(jobs, hasLength(1), reason: '恢复既有任务，不能克隆出第二条任务行');
      expect(jobs.single.jobId, 'job-1');
      expect(
        jobs.single.lifecycle,
        VideoDownloadJobLifecycle.active,
        reason: '故障态的既有任务必须被放回 active，这一集才会真的继续下',
      );
      final VideoDownloadSubscriptionItemRow item =
          (await database.getVideoDownloadSubscriptionItems('anime')).single;
      expect(item.jobId, 'job-1', reason: '条目仍绑在同一条任务上');
      expect(item.status, VideoDownloadSubscriptionItemStatus.queued);
    }

    test('needsAttention（系统故障）的一集会在下一轮被恢复', () async {
      final FushiDatabase database = await seed();
      final List<String> first = await runRound(
        database,
        alreadyEnqueued: <String>[],
        atMs: _nowAt,
      );
      expect(first, <String>['ep-1'], reason: '第一轮应正常入队');

      await setLifecycle(
        database,
        'job-1',
        VideoDownloadJobLifecycle.needsAttention,
      );

      final List<String> second = await runRound(
        database,
        alreadyEnqueued: first,
        atMs: secondRoundAt,
      );
      expect(
        second,
        isEmpty,
        reason:
            'needsAttention 的后端 torrent 可能还在跑，再派一份同 magnet 的'
            '任务会让两条工作流指向同一个 infohash',
      );
      await expectRevivedInPlace(database);
    });

    test('failed 的一集同样会被恢复', () async {
      final FushiDatabase database = await seed();
      final List<String> first = await runRound(
        database,
        alreadyEnqueued: <String>[],
        atMs: _nowAt,
      );
      expect(first, <String>['ep-1']);

      await setLifecycle(database, 'job-1', VideoDownloadJobLifecycle.failed);

      expect(
        await runRound(database, alreadyEnqueued: first, atMs: secondRoundAt),
        isEmpty,
        reason:
            'failed 是系统侧的失败，不是用户意图；但恢复既有任务即可，'
            '不需要克隆',
      );
      await expectRevivedInPlace(database);
    });

    test('用户取消（cancelled）的一集不会被订阅自动补回来', () async {
      final FushiDatabase database = await seed();
      final List<String> first = await runRound(
        database,
        alreadyEnqueued: <String>[],
        atMs: _nowAt,
      );
      expect(first, <String>['ep-1']);

      await setLifecycle(
        database,
        'job-1',
        VideoDownloadJobLifecycle.cancelled,
      );

      expect(
        await runRound(database, alreadyEnqueued: first, atMs: secondRoundAt),
        isEmpty,
        reason: 'cancelled 是用户明确说不要这一集；自动补回来的话用户永远取消不掉',
      );
    });

    test('active / completed 的一集不重复入队（原行为不变）', () async {
      for (final String lifecycle in <String>[
        VideoDownloadJobLifecycle.active,
        VideoDownloadJobLifecycle.completed,
      ]) {
        final FushiDatabase database = await seed();
        final List<String> first = await runRound(
          database,
          alreadyEnqueued: <String>[],
          atMs: _nowAt,
        );
        expect(first, <String>['ep-1']);

        await setLifecycle(database, 'job-1', lifecycle);

        expect(
          await runRound(database, alreadyEnqueued: first, atMs: secondRoundAt),
          isEmpty,
          reason: '$lifecycle 的任务仍算数，重复入队会造重复下载',
        );
      }
    });
  });

  /// PR#915 修 BUG-1746 时拆掉了 `if (item.jobId != null) return true;`，但没有
  /// 补上替代闸门，于是留下两个新缺陷：
  ///
  /// - **克隆风暴**：复用循环对 failed / needsAttention 的旧任务 `continue`，
  ///   落到 `pipeline.enqueue` —— 而 enqueue 每次调用都
  ///   `generateInstallationUuid()` 生成全新 jobId，`VideoDownloadJobs`
  ///   对 (fingerprint, resourceProvider, selectedResourceId) / torrentHash 没有
  ///   任何唯一约束。生产 checkInterval 是 15 分钟，一个持续性故障（实测例：
  ///   内置下载引擎运行时缺失）≈ 每集每天 96 条死任务行，面板永不收敛。
  /// - **同 torrent 双任务**：needsAttention 是「需要用户处理的可恢复状态」，
  ///   backendTaskId 还在、后端 torrent 可能仍在跑，再派一份同 magnet 的任务会
  ///   让两条持久工作流指向同一个 infohash，各自 organize/import。
  ///
  /// 修法是「恢复既有任务 + 持久上限」，上限的账本落在任务自己的 attemptCount
  /// 上（内存计数进程重启就归零，等于没有上限）。
  group('订阅自动重派恢复既有任务并受持久上限约束', () {
    /// 压到 2 只是为了少跑两轮；生产真值是
    /// [kVideoDownloadSubscriptionAutoRetryBudget]。
    const int autoRetryBudget = 2;

    /// 每轮之间要真的前进时钟：`_drain()` 只认领已到期的订阅，同一时刻跑第二轮
    /// 会整轮空转，「没有克隆」的断言就变成假绿（测的是「压根没跑」）。
    int roundAt(int round) => _nowAt + round * 3600 * 1000;

    Future<FushiDatabase> seed() async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'anime',
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        season: 1,
        startAfterEpisode: 1,
        filters: <String, Object?>{
          'strict': true,
          'releaseGroup': 'SubsPlease',
          'resolution': '1080p',
          'trustedOnly': true,
          'nyaaCategory': '1_2',
        },
      );
      return database;
    }

    /// 模拟「故障没排除」：把这一集当前的任务打回故障态。生产里由流水线写，
    /// 这里只关心订阅怎么读它。
    Future<void> breakJob(
      FushiDatabase database,
      String jobId,
      String lifecycle,
    ) => database.customStatement(
      'UPDATE video_download_jobs SET lifecycle = ? WHERE job_id = ?',
      <Object?>[lifecycle, jobId],
    );

    /// 跑一轮检查。[enqueuedJobIds] 累积**真的新建了任务**的 jobId —— 判克隆看
    /// 它，不要只看任务总数：两者只有在缺陷存在时才会分叉。
    Future<void> runRound(
      FushiDatabase database, {
      required int round,
      required List<String> enqueuedJobIds,
    }) async {
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        autoRetryBudget: autoRetryBudget,
        now: () => DateTime.fromMillisecondsSinceEpoch(roundAt(round)),
        provider: _FakeResourceProvider(
          id: _nyaaProviderId,
          candidates: <VideoResourceCandidate>[
            _candidate(remoteId: 'ep-1', episode: 1),
          ],
        ),
        enqueue: (VideoDownloadEnqueueRequest request) async {
          final String jobId = 'job-${enqueuedJobIds.length + 1}';
          enqueuedJobIds.add(jobId);
          return _persistFakeJob(database, request, jobId);
        },
      );
      await service.checkNow();
    }

    test('持续故障下任务行数不随轮次增长', () async {
      final FushiDatabase database = await seed();
      final List<String> enqueuedJobIds = <String>[];
      await runRound(database, round: 0, enqueuedJobIds: enqueuedJobIds);
      expect(enqueuedJobIds, <String>['job-1'], reason: '第一轮应正常入队');

      for (int round = 1; round <= 5; round++) {
        await breakJob(
          database,
          'job-1',
          VideoDownloadJobLifecycle.needsAttention,
        );
        await runRound(database, round: round, enqueuedJobIds: enqueuedJobIds);
      }

      expect(enqueuedJobIds, <String>[
        'job-1',
      ], reason: '后续每一轮都必须走「恢复既有任务」，不能再 enqueue 一份克隆');
      expect(
        await database.getVideoDownloadJobs(),
        hasLength(1),
        reason: '15 分钟一轮的持续故障不能每轮往面板堆一条死任务行',
      );
    });

    // BUG-2755：旧任务的目标来源被删（FK 清空）后，订阅改到了新来源；恢复时
    // 若不先改绑，任务回到 active 也只会在整理阶段再撞「受管来源不存在」。
    test('目标来源失效的旧任务恢复前改绑到订阅的当前来源', () async {
      final FushiDatabase database = await seed();
      final List<String> enqueuedJobIds = <String>[];
      await runRound(database, round: 0, enqueuedJobIds: enqueuedJobIds);
      final int oldSource = (await database.getVideoDownloadJob(
        'job-1',
      ))!.targetSourceId!;
      final Directory newRoot = await Directory.systemTemp.createTemp(
        'fushi-sub-rebind-',
      );
      addTearDown(() => newRoot.delete(recursive: true));
      final int newSource = await database.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'New videos',
          mediaKind: 'video',
          rootPath: newRoot.path,
          createdAt: _nowAt,
        ),
      );
      await database.updateVideoDownloadSubscription(
        'anime',
        VideoDownloadSubscriptionsCompanion(
          targetSourceId: Value<int?>(newSource),
        ),
      );
      await database.deleteMediaSource(oldSource);
      await breakJob(
        database,
        'job-1',
        VideoDownloadJobLifecycle.needsAttention,
      );
      expect(
        (await database.getVideoDownloadJob('job-1'))!.targetSourceId,
        isNull,
      );

      await runRound(database, round: 1, enqueuedJobIds: enqueuedJobIds);

      final VideoDownloadJobRow job = (await database.getVideoDownloadJob(
        'job-1',
      ))!;
      expect(enqueuedJobIds, <String>['job-1']);
      expect(job.lifecycle, VideoDownloadJobLifecycle.active);
      expect(job.targetSourceId, newSource);
    });

    test('恢复的是既有任务：jobId 不变、生命周期回到 active', () async {
      final FushiDatabase database = await seed();
      final List<String> enqueuedJobIds = <String>[];
      await runRound(database, round: 0, enqueuedJobIds: enqueuedJobIds);
      await breakJob(database, 'job-1', VideoDownloadJobLifecycle.failed);
      final VideoDownloadJobRow before =
          (await database.getVideoDownloadJobs()).single;

      await runRound(database, round: 1, enqueuedJobIds: enqueuedJobIds);

      final VideoDownloadJobRow after =
          (await database.getVideoDownloadJobs()).single;
      expect(after.jobId, before.jobId, reason: '恢复的必须是同一条任务，不是新任务');
      expect(after.lifecycle, VideoDownloadJobLifecycle.active);
      expect(
        after.attemptCount,
        greaterThan(before.attemptCount),
        reason: '自动重派要消耗持久预算，否则上限无从计数',
      );
      expect(
        after.stage,
        before.stage,
        reason: '不倒回 enqueue：后端任务可能还在跑，别把同一个种子推第二遍',
      );
      final VideoDownloadSubscriptionItemRow item =
          (await database.getVideoDownloadSubscriptionItems('anime')).single;
      expect(item.jobId, before.jobId);
      expect(item.status, VideoDownloadSubscriptionItemStatus.queued);
    });

    test('needsAttention 期间不会造出指向同一个 torrent 的第二条任务', () async {
      final FushiDatabase database = await seed();
      final List<String> enqueuedJobIds = <String>[];
      await runRound(database, round: 0, enqueuedJobIds: enqueuedJobIds);
      await breakJob(
        database,
        'job-1',
        VideoDownloadJobLifecycle.needsAttention,
      );

      await runRound(database, round: 1, enqueuedJobIds: enqueuedJobIds);

      final List<VideoDownloadJobRow> jobs = await database
          .getVideoDownloadJobs();
      final String? torrentHash = jobs.single.torrentHash;
      expect(torrentHash, isNotNull, reason: '这条用例要真的有 infohash 才有意义');
      expect(
        jobs.where((VideoDownloadJobRow job) => job.torrentHash == torrentHash),
        hasLength(1),
        reason:
            'qBittorrent 按 infohash 去重，两条任务会各自 organize/import '
            '同一份文件',
      );
    });

    test('借满自动重派预算后停在 needsAttention 等用户处理', () async {
      final FushiDatabase database = await seed();
      final List<String> enqueuedJobIds = <String>[];
      await runRound(database, round: 0, enqueuedJobIds: enqueuedJobIds);

      for (int round = 1; round <= autoRetryBudget; round++) {
        await breakJob(
          database,
          'job-1',
          VideoDownloadJobLifecycle.needsAttention,
        );
        await runRound(database, round: round, enqueuedJobIds: enqueuedJobIds);
        expect(
          (await database.getVideoDownloadJobs()).single.lifecycle,
          VideoDownloadJobLifecycle.active,
          reason: '预算内的第 $round 次自动重派应当成功',
        );
      }

      await breakJob(
        database,
        'job-1',
        VideoDownloadJobLifecycle.needsAttention,
      );
      await runRound(
        database,
        round: autoRetryBudget + 1,
        enqueuedJobIds: enqueuedJobIds,
      );

      final VideoDownloadJobRow job =
          (await database.getVideoDownloadJobs()).single;
      expect(
        job.lifecycle,
        VideoDownloadJobLifecycle.needsAttention,
        reason: '预算借满后必须停下等人处理，不能无限自动重试',
      );
      expect(enqueuedJobIds, <String>[
        'job-1',
      ], reason: '停下不等于换个方式重来：也不许改走 enqueue 造克隆');
    });

    /// [附] `_managedEpisodeKeys` 原本只排除 cancelled/failed，**保留了
    /// needsAttention**。于是一条卡在 needsAttention、但文件已经下好的任务，会在
    /// 文件级把自己的订阅条目判成「已经有人管」而走 `_markItemSkipped` —— 那是个
    /// 终态写入，此后 `subscriptionItemStillClaimed` 永远返回 true，这一集被静默
    /// 判了永久跳过（needsAttention 这一半在这条路径上根本没人再管）。
    test('needsAttention 任务已下好的文件不会把这一集静默判成永久跳过', () async {
      final FushiDatabase database = await seed();
      final List<String> enqueuedJobIds = <String>[];
      await runRound(database, round: 0, enqueuedJobIds: enqueuedJobIds);

      // 这条任务已经把 S01E01 下好了，但整条任务卡在「需要用户处理」。
      await database.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: 'job-1',
          originalRelativePath: 'Example.S01E01.mkv',
          currentRelativePath: 'Example.S01E01.mkv',
          kind: const Value<String>('video'),
          season: const Value<int?>(1),
          episode: const Value<int?>(1),
          status: const Value<String>(VideoDownloadJobFileStatus.downloaded),
          createdAt: _nowAt,
          updatedAt: _nowAt,
        ),
      );
      await breakJob(
        database,
        'job-1',
        VideoDownloadJobLifecycle.needsAttention,
      );

      await runRound(database, round: 1, enqueuedJobIds: enqueuedJobIds);

      final VideoDownloadSubscriptionItemRow item =
          (await database.getVideoDownloadSubscriptionItems('anime')).single;
      expect(
        item.status,
        isNot(VideoDownloadSubscriptionItemStatus.skipped),
        reason:
            'skipped 是终态写入，这一集会被永久判跳过，'
            '而它其实只是卡在需要用户处理的任务上',
      );
      expect(item.status, VideoDownloadSubscriptionItemStatus.queued);
      expect(
        (await database.getVideoDownloadJobs()).single.lifecycle,
        VideoDownloadJobLifecycle.active,
        reason: '正确的处理是恢复这条卡住的任务，让它把文件走完 import',
      );
    });

    test('用户在面板重试后自动预算恢复（人工干预是唯一的复位入口）', () async {
      final FushiDatabase database = await seed();
      final List<String> enqueuedJobIds = <String>[];
      await runRound(database, round: 0, enqueuedJobIds: enqueuedJobIds);
      for (int round = 1; round <= autoRetryBudget + 1; round++) {
        await breakJob(
          database,
          'job-1',
          VideoDownloadJobLifecycle.needsAttention,
        );
        await runRound(database, round: round, enqueuedJobIds: enqueuedJobIds);
      }
      expect(
        (await database.getVideoDownloadJobs()).single.lifecycle,
        VideoDownloadJobLifecycle.needsAttention,
      );

      // 面板的重试按钮（`_canRetry` 正是针对 needsAttention / failed）。
      expect(
        await database.retryVideoDownloadJobByUser(
          jobId: 'job-1',
          nowAt: roundAt(autoRetryBudget + 2),
        ),
        isTrue,
      );
      await breakJob(
        database,
        'job-1',
        VideoDownloadJobLifecycle.needsAttention,
      );
      await runRound(
        database,
        round: autoRetryBudget + 3,
        enqueuedJobIds: enqueuedJobIds,
      );

      expect(
        (await database.getVideoDownloadJobs()).single.lifecycle,
        VideoDownloadJobLifecycle.active,
        reason:
            'retryVideoDownloadJobByUser 把 attemptCount 清零，'
            '自动预算随之复位——不需要第二处状态',
      );
    });
  });

  test(
    'anime roman numeral title uses the canonical third-season key',
    () async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'mushoku-iii',
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        startAfterEpisode: 1,
        filters: <String, Object?>{
          'strict': true,
          'releaseGroup': 'Erai-raws',
          'resolution': '1080p',
          'trustedOnly': true,
        },
      );
      final List<VideoDownloadEnqueueRequest> enqueued =
          <VideoDownloadEnqueueRequest>[];
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: _FakeResourceProvider(
          id: _nyaaProviderId,
          candidates: <VideoResourceCandidate>[
            _candidate(
              remoteId: 'mushoku-iii-02',
              mediaTitle:
                  '[Erai-raws] Mushoku Tensei III: '
                  'Isekai Ittara Honki Dasu - 02 [1080p]',
              group: 'Erai-raws',
            ),
          ],
        ),
        enqueue: (VideoDownloadEnqueueRequest request) async {
          enqueued.add(request);
          return _persistFakeJob(database, request, 'mushoku-iii-job');
        },
      );

      await service.checkNow();

      expect(enqueued, hasLength(1));
      expect(enqueued.single.media.season, 3);
      expect(enqueued.single.media.episode, 2);
      final VideoDownloadSubscriptionItemRow item =
          (await database.getVideoDownloadSubscriptionItems(
            'mushoku-iii',
          )).single;
      expect(item.logicalItemKey, 'S03E02');
      expect(item.season, 3);
      expect(item.episode, 2);
    },
  );

  test(
    'confirmed local episode is skipped before another release is enqueued',
    () async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'local-episode',
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        startAfterEpisode: 1,
        filters: <String, Object?>{
          'strict': true,
          'releaseGroup': 'Erai-raws',
          'resolution': '1080p',
          'trustedOnly': true,
        },
      );
      final int collectionId = await database.createMediaCollection(
        'Mushoku Tensei III',
        collectionType: 'playlist',
      );
      await database.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: const Value<String>('video/mushoku-iii-s03e02'),
          title: const Value<String>('Mushoku Tensei III - S03E02'),
          videoPath: Value<StoredPath?>(
            rootRegistry.toStored(r'D:\Videos\Mushoku.S03E02.mkv'),
          ),
          sourceId: Value<int?>(sourceId),
        ),
      );
      await database.addToCollection(
        collectionId,
        MediaKind.video,
        'video/mushoku-iii-s03e02',
      );
      final int workId = await database.upsertVideoMetadataWork(
        VideoMetadataWorksCompanion.insert(
          collectionId: Value<int?>(collectionId),
          mediaType: 'tv',
          title: 'Mushoku Tensei III',
          updatedAt: _nowAt,
        ),
      );
      await database.replaceVideoMetadataProviderIdentities(
        workId: workId,
        identities: <VideoMetadataProviderIdentitiesCompanion>[
          VideoMetadataProviderIdentitiesCompanion.insert(
            identityKey: 'work:$workId:anilist',
            provider: 'anilist',
            externalId: 'media-local-episode',
            isPrimary: const Value<bool>(true),
            updatedAt: _nowAt,
          ),
        ],
      );
      int enqueueCount = 0;
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: _FakeResourceProvider(
          id: _nyaaProviderId,
          candidates: <VideoResourceCandidate>[
            _candidate(
              remoteId: 'duplicate-s03e02',
              mediaTitle:
                  '[Erai-raws] Mushoku Tensei III: '
                  'Isekai Ittara Honki Dasu - 02 [1080p]',
              group: 'Erai-raws',
            ),
          ],
        ),
        enqueue: (VideoDownloadEnqueueRequest _) async {
          enqueueCount++;
          return 'unexpected-job';
        },
      );

      await service.checkNow();

      expect(enqueueCount, 0);
      final VideoDownloadSubscriptionItemRow item =
          (await database.getVideoDownloadSubscriptionItems(
            'local-episode',
          )).single;
      expect(item.logicalItemKey, 'S03E02');
      expect(item.status, VideoDownloadSubscriptionItemStatus.skipped);
      expect(item.jobId, isNull);
    },
  );

  test(
    'explicit Nyaa backfill traverses beyond 100 releases continuously',
    () async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'anime-backfill',
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        season: 1,
        startAfterEpisode: 70,
        filters: <String, Object?>{
          'strict': true,
          'releaseGroup': 'SubsPlease',
          'resolution': '1080p',
          'trustedOnly': true,
        },
      );
      final List<VideoResourceCandidate> firstPage = <VideoResourceCandidate>[
        _candidate(remoteId: 'p1-100-low', episode: 100, seeders: 1),
        ...List<VideoResourceCandidate>.generate(74, (int index) {
          final int episode = 127 + index;
          return _candidate(
            remoteId: 'p1-$episode',
            episode: episode,
            seeders: episode,
          );
        }),
      ];
      final List<VideoResourceCandidate> secondPage = <VideoResourceCandidate>[
        ...List<VideoResourceCandidate>.generate(56, (int index) {
          final int episode = 71 + index;
          return _candidate(
            remoteId: 'p2-$episode',
            episode: episode,
            seeders: episode == 100 ? 500 : episode,
          );
        }),
        _candidate(
          remoteId: 'p2-101-wrong-group',
          episode: 101,
          group: 'Other',
          seeders: 9999,
        ),
      ];
      final _FakeResourceProvider provider = _FakeResourceProvider(
        id: _nyaaProviderId,
        resultsByPage: <int, ProviderBatchResult<VideoResourceCandidate>>{
          1: ProviderBatchResult<VideoResourceCandidate>.success(firstPage),
          2: ProviderBatchResult<VideoResourceCandidate>.success(secondPage),
        },
      );
      final List<VideoDownloadEnqueueRequest> enqueued =
          <VideoDownloadEnqueueRequest>[];
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: provider,
        enqueue: (VideoDownloadEnqueueRequest request) async {
          enqueued.add(request);
          return _persistFakeJob(
            database,
            request,
            'backfill-job-${enqueued.length}',
          );
        },
      );

      await service.checkNow();

      expect(provider.requestedPages, <int>[1, 2]);
      expect(provider.requestedLimits, everyElement(75));
      expect(enqueued, hasLength(130));
      final List<int> episodes =
          enqueued
              .map(
                (VideoDownloadEnqueueRequest request) => request.media.episode!,
              )
              .toList()
            ..sort();
      expect(episodes, List<int>.generate(130, (int index) => index + 71));
      expect(
        enqueued
            .singleWhere(
              (VideoDownloadEnqueueRequest request) =>
                  request.media.episode == 100,
            )
            .resource
            .remoteId,
        'p2-100',
        reason: '同一 SxxExx 必须跨页选严格规则内的最佳版本且只入队一次',
      );
      expect(
        enqueued
            .singleWhere(
              (VideoDownloadEnqueueRequest request) =>
                  request.media.episode == 101,
            )
            .resource
            .remoteId,
        'p2-101',
        reason: '后续页的高做种错误发布组不能绕过严格版本锁定',
      );
      final List<VideoDownloadSubscriptionItemRow> items = await database
          .getVideoDownloadSubscriptionItems('anime-backfill');
      expect(items, hasLength(130));
      expect(
        items
            .map((VideoDownloadSubscriptionItemRow item) => item.logicalItemKey)
            .toSet(),
        hasLength(130),
      );
    },
  );

  test(
    'a repeated full provider page stops pagination without duplicate jobs',
    () async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'anime-repeat-page',
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        season: 1,
        filters: <String, Object?>{
          'strict': true,
          'releaseGroup': 'SubsPlease',
          'resolution': '1080p',
          'trustedOnly': true,
        },
      );
      final List<VideoResourceCandidate> repeated =
          List<VideoResourceCandidate>.generate(
            75,
            (int index) =>
                _candidate(remoteId: 'repeat-${index + 1}', episode: index + 1),
          );
      final _FakeResourceProvider provider = _FakeResourceProvider(
        id: _nyaaProviderId,
        resultsByPage: <int, ProviderBatchResult<VideoResourceCandidate>>{
          1: ProviderBatchResult<VideoResourceCandidate>.success(repeated),
          2: ProviderBatchResult<VideoResourceCandidate>.success(repeated),
        },
      );
      int enqueueCount = 0;
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: provider,
        enqueue: (VideoDownloadEnqueueRequest request) async {
          enqueueCount++;
          return _persistFakeJob(database, request, 'repeat-job-$enqueueCount');
        },
      );

      await service.checkNow();

      expect(provider.requestedPages, <int>[1, 2]);
      expect(enqueueCount, 75);
      expect(
        await database.getVideoDownloadSubscriptionItems('anime-repeat-page'),
        hasLength(75),
      );
    },
  );

  test(
    'full changing pages stop at the bounded per-check safety limit',
    () async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'anime-page-cap',
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        season: 1,
        filters: <String, Object?>{
          'strict': true,
          'releaseGroup': 'SubsPlease',
          'resolution': '1080p',
          'trustedOnly': true,
        },
      );
      final Map<int, ProviderBatchResult<VideoResourceCandidate>> pages =
          <int, ProviderBatchResult<VideoResourceCandidate>>{};
      for (int page = 1; page <= 20; page++) {
        pages[page] = ProviderBatchResult<VideoResourceCandidate>.success(
          List<VideoResourceCandidate>.generate(75, (int index) {
            final int release = page * 100 + index;
            return _FakeResourceCandidate(
              providerId: 'nyaa',
              instanceId: _nyaaSiteId,
              remoteId: 'page-$page-release-$index',
              title: '[SubsPlease] Example Show - 1 [1080p]',
              infoHash: release.toRadixString(16).padLeft(40, '0'),
              releaseGroup: 'SubsPlease',
              resolution: '1080p',
              trusted: true,
              seeders: release,
              category: '1_2',
            );
          }),
        );
      }
      final _FakeResourceProvider provider = _FakeResourceProvider(
        id: _nyaaProviderId,
        resultsByPage: pages,
      );
      int enqueueCount = 0;
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: provider,
        enqueue: (VideoDownloadEnqueueRequest request) async {
          enqueueCount++;
          return _persistFakeJob(database, request, 'page-cap-job');
        },
      );

      await service.checkNow();

      expect(provider.requestedPages, List<int>.generate(20, (int i) => i + 1));
      expect(enqueueCount, 1, reason: '1,500 个版本仍只能生成一个 S01E01 逻辑项');
    },
  );

  test(
    'oneShot reconciles a persisted job after crash and never enqueues twice',
    () async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'movie',
        sourceId: sourceId,
        resourceProvider: 'torznab:indexer-a',
        mediaKind: 'movie',
        discoveryCategory: 'movie',
        mode: 'oneShot',
        filters: <String, Object?>{
          'strict': true,
          'quality': '1080p',
          'source': 'WEB-DL',
          'codec': 'HEVC',
          'language': 'Dual Audio',
        },
      );
      final VideoResourceCandidate candidate = _candidate(
        providerId: 'torznab',
        instanceId: 'indexer-a',
        remoteId: 'movie-release',
        mediaTitle: 'Example Movie 1080p WEB-DL x265 Dual-Audio',
        episode: null,
        group: null,
        resolution: null,
        category: 'movies',
      );
      await database.upsertVideoDownloadSubscriptionItem(
        VideoDownloadSubscriptionItemsCompanion.insert(
          subscriptionId: 'movie',
          logicalItemKey: 'movie',
          resourceProvider: 'torznab:indexer-a',
          selectedResourceId: candidate.remoteId,
          torrentHash: Value<String?>(candidate.infoHash),
          title: candidate.title,
          discoveredAt: _nowAt,
          updatedAt: _nowAt,
        ),
      );
      await database.upsertVideoDownloadJob(
        VideoDownloadJobsCompanion.insert(
          jobId: 'persisted-job',
          resourceProvider: 'torznab:indexer-a',
          selectedResourceId: candidate.remoteId,
          torrentHash: Value<String?>(candidate.infoHash),
          metadataProvider: const Value<String?>('anilist'),
          externalId: const Value<String?>('media-movie'),
          mediaKind: 'movie',
          discoveryCategory: const Value<String?>('movie'),
          title: 'Example Movie',
          backendKind: 'embedded',
          backendProfileId: const Value<String?>('embedded'),
          fingerprint: 'backend-fingerprint',
          category: const Value<String?>('fushi-video'),
          targetSourceId: Value<int?>(sourceId),
          createdAt: _nowAt,
          updatedAt: _nowAt,
        ),
      );
      int enqueueCount = 0;
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: _FakeResourceProvider(
          id: 'torznab',
          candidates: <VideoResourceCandidate>[candidate],
        ),
        enqueue: (VideoDownloadEnqueueRequest _) async {
          enqueueCount++;
          return 'unexpected-job';
        },
      );

      await service.checkNow();

      expect(enqueueCount, 0);
      final VideoDownloadSubscriptionItemRow item =
          (await database.getVideoDownloadSubscriptionItems('movie')).single;
      expect(item.jobId, 'persisted-job');
      expect(item.status, VideoDownloadSubscriptionItemStatus.queued);
      final VideoDownloadSubscriptionRow subscription = (await database
          .getVideoDownloadSubscription('movie'))!;
      expect(subscription.enabled, isFalse);
      expect(subscription.fulfilledAt, _nowAt);
    },
  );

  test(
    'Torznab selected codec and language never silently downgrade',
    () async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'strict-tv',
        sourceId: sourceId,
        resourceProvider: 'torznab:indexer-a',
        mediaKind: 'tv',
        discoveryCategory: 'tv',
        season: 1,
        filters: <String, Object?>{
          'strict': true,
          'quality': '1080p',
          'source': 'WEB-DL',
          'codec': 'HEVC',
          'language': 'Dual Audio',
        },
      );
      int enqueueCount = 0;
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: _FakeResourceProvider(
          id: 'torznab',
          candidates: <VideoResourceCandidate>[
            _candidate(
              providerId: 'torznab',
              instanceId: 'indexer-a',
              remoteId: 'downgraded',
              mediaTitle: 'Example Show S01E02 1080p WEB-DL AVC Japanese',
              episode: null,
              group: null,
              resolution: null,
            ),
          ],
        ),
        enqueue: (VideoDownloadEnqueueRequest _) async {
          enqueueCount++;
          return 'unexpected-job';
        },
      );

      await service.checkNow();

      expect(enqueueCount, 0);
      expect(
        await database.getVideoDownloadSubscriptionItems('strict-tv'),
        isEmpty,
      );
    },
  );

  // 「编辑订阅」写入的标题关键词（包含全部 / 一个都不含），与版本规则叠加过滤。
  test(
    'title include / exclude keywords from subscription edit narrow releases',
    () async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'keywords',
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        season: 1,
        filters: <String, Object?>{
          'strict': true,
          'releaseGroup': 'SubsPlease',
          'resolution': '1080p',
          'trustedOnly': true,
          kVideoSubscriptionTitleIncludeKey: <String>['example show'],
          kVideoSubscriptionTitleExcludeKey: <String>['HEVC'],
        },
      );
      final List<String> enqueued = <String>[];
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: _FakeResourceProvider(
          id: _nyaaProviderId,
          candidates: <VideoResourceCandidate>[
            _candidate(
              remoteId: 'hevc',
              episode: 1,
              mediaTitle: '[SubsPlease] Example Show - 1 (HEVC) [1080p]',
              seeders: 50,
            ),
            _candidate(remoteId: 'plain', episode: 1),
            _candidate(
              remoteId: 'other-show',
              episode: 2,
              mediaTitle: '[SubsPlease] Another Show - 2 [1080p]',
            ),
          ],
        ),
        enqueue: (VideoDownloadEnqueueRequest request) async {
          enqueued.add(request.resource.remoteId);
          return _persistFakeJob(database, request, 'job-${enqueued.length}');
        },
      );

      await service.checkNow();

      expect(enqueued, <String>['plain']);
    },
  );

  test(
    'provider errors use exponential retry and redact credential URLs',
    () async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'retry',
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        filters: <String, Object?>{
          'strict': true,
          'releaseGroup': 'SubsPlease',
          'resolution': '1080p',
          'trustedOnly': true,
        },
      );
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: _FakeResourceProvider(
          id: _nyaaProviderId,
          result: ProviderBatchResult<VideoResourceCandidate>.failure(
            const ExternalProviderFailure(
              providerId: 'nyaa',
              operation: 'search',
              kind: ExternalProviderFailureKind.network,
              message: 'request failed https://example.test/?apikey=top-secret',
              retryable: true,
            ),
          ),
        ),
        enqueue: (VideoDownloadEnqueueRequest _) async => 'unused',
      );

      await service.checkNow();

      final VideoDownloadSubscriptionRow first = (await database
          .getVideoDownloadSubscription('retry'))!;
      expect(first.retryCount, 1);
      expect(
        first.nextCheckAt,
        _nowAt + const Duration(minutes: 15).inMilliseconds,
      );
      expect(first.lastError, contains('<redacted>'));
      expect(first.lastError, isNot(contains('top-secret')));
      expect(first.claimedBy, isNull);
    },
  );

  // BUG-2619：用户从一条 BD 全集包建订阅。整包没有逐集身份，按追更建出来的规则
  // 结构上永不命中；一次性订阅的目标恰恰就是这一整包，必须能认领它。
  test(
    'oneShot subscription claims a batch release as one logical item',
    () async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'batch-oneshot',
        sourceId: sourceId,
        resourceProvider: 'nyaa',
        mediaKind: 'tv',
        discoveryCategory: 'anime',
        mode: 'oneShot',
        filters: <String, Object?>{
          'strict': true,
          'releaseGroup': 'VCB-Studio',
          'resolution': '1080p',
          'trustedOnly': false,
          'trusted': true,
          'nyaaCategory': '1_3',
        },
      );
      final List<VideoDownloadEnqueueRequest> enqueued =
          <VideoDownloadEnqueueRequest>[];
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: _FakeResourceProvider(
          id: _nyaaProviderId,
          candidates: <VideoResourceCandidate>[
            _candidate(
              remoteId: 'revue-starlight-bd',
              mediaTitle:
                  '[DMG&MakariHoshiyume&VCB-Studio] Shoujo Kageki Revue '
                  'Starlight 10-bit 1080p HEVC BDRip [Fin]',
              episode: null,
              group: 'VCB-Studio',
              category: '1_3',
            ),
          ],
        ),
        enqueue: (VideoDownloadEnqueueRequest request) async {
          enqueued.add(request);
          return _persistFakeJob(database, request, 'batch-job');
        },
      );

      await service.checkNow();

      expect(
        enqueued.map(
          (VideoDownloadEnqueueRequest value) => value.resource.remoteId,
        ),
        <String>['revue-starlight-bd'],
        reason: '一次性订阅必须把整包入队，否则这条订阅永远不可能命中',
      );
      final List<VideoDownloadSubscriptionItemRow> items = await database
          .getVideoDownloadSubscriptionItems('batch-oneshot');
      expect(items.single.logicalItemKey, 'batch');
      expect(items.single.episode, isNull);
      final VideoDownloadSubscriptionRow row = (await database
          .getVideoDownloadSubscription('batch-oneshot'))!;
      expect(row.fulfilledAt, _nowAt, reason: '整包下完即结束，不再周期性检查');
      expect(row.enabled, isFalse);
    },
  );

  // 反向护栏：追更订阅绝不能把整包当成「新的一集」下下来，否则每出一版合集就
  // 会把整季重下一遍。
  test('ongoing subscription still ignores batch releases', () async {
    final FushiDatabase database = await _openDatabase();
    final int sourceId = await _insertVideoSource(database);
    await _insertSubscription(
      database,
      id: 'batch-ongoing',
      sourceId: sourceId,
      resourceProvider: 'nyaa',
      mediaKind: 'tv',
      discoveryCategory: 'anime',
      season: 1,
      startAfterEpisode: 1,
      filters: <String, Object?>{
        'strict': true,
        'releaseGroup': 'VCB-Studio',
        'resolution': '1080p',
        'trustedOnly': false,
        'trusted': true,
        'nyaaCategory': '1_3',
      },
    );
    final List<VideoDownloadEnqueueRequest> enqueued =
        <VideoDownloadEnqueueRequest>[];
    final VideoDownloadSubscriptionService service = _service(
      database: database,
      provider: _FakeResourceProvider(
        id: _nyaaProviderId,
        candidates: <VideoResourceCandidate>[
          _candidate(
            remoteId: 'revue-starlight-bd',
            mediaTitle:
                '[VCB-Studio] Example Show 10-bit 1080p HEVC BDRip '
                '[Fin]',
            episode: null,
            group: 'VCB-Studio',
            category: '1_3',
          ),
          _candidate(
            remoteId: 'batch-range',
            mediaTitle: '[VCB-Studio] Example Show [01-12] [1080p]',
            episode: null,
            group: 'VCB-Studio',
            category: '1_3',
          ),
        ],
      ),
      enqueue: (VideoDownloadEnqueueRequest request) async {
        enqueued.add(request);
        return _persistFakeJob(database, request, 'unexpected-job');
      },
    );

    await service.checkNow();

    expect(enqueued, isEmpty);
    expect(
      await database.getVideoDownloadSubscriptionItems('batch-ongoing'),
      isEmpty,
    );
  });

  test('start triggers an immediate due check', () async {
    final FushiDatabase database = await _openDatabase();
    final int sourceId = await _insertVideoSource(database);
    await _insertSubscription(
      database,
      id: 'startup',
      sourceId: sourceId,
      resourceProvider: 'torznab:indexer-a',
      mediaKind: 'movie',
      discoveryCategory: 'movie',
      mode: 'oneShot',
      filters: <String, Object?>{'strict': true, 'quality': '1080p'},
    );
    final VideoResourceCandidate candidate = _candidate(
      providerId: 'torznab',
      instanceId: 'indexer-a',
      remoteId: 'startup-release',
      mediaTitle: 'Example Movie 1080p',
      episode: null,
      group: null,
      resolution: null,
    );
    final VideoDownloadSubscriptionService service = _service(
      database: database,
      provider: _FakeResourceProvider(
        id: 'torznab',
        candidates: <VideoResourceCandidate>[candidate],
      ),
      enqueue: (VideoDownloadEnqueueRequest request) =>
          _persistFakeJob(database, request, 'startup-job'),
    );

    service.start();
    await untilRealAsync(
      () async =>
          (await database.getVideoDownloadSubscription(
            'startup',
          ))!.fulfilledAt !=
          null,
      what: '启动后的订阅被兑现（fulfilledAt 落库）',
    );

    final VideoDownloadSubscriptionRow row = (await database
        .getVideoDownloadSubscription('startup'))!;
    expect(row.fulfilledAt, _nowAt);
    expect(row.enabled, isFalse);
  });

  test('long provider search renews the subscription lease', () async {
    final FushiDatabase database = await _openDatabase();
    final int sourceId = await _insertVideoSource(database);
    await _insertSubscription(
      database,
      id: 'lease-heartbeat',
      sourceId: sourceId,
      resourceProvider: 'torznab:indexer-a',
      mediaKind: 'movie',
      discoveryCategory: 'movie',
      mode: 'oneShot',
      filters: <String, Object?>{'strict': true, 'quality': '1080p'},
    );
    final _FakeResourceProvider provider = _FakeResourceProvider(
      id: 'torznab',
      pauseSearch: true,
      candidates: <VideoResourceCandidate>[
        _candidate(
          providerId: 'torznab',
          instanceId: 'indexer-a',
          remoteId: 'lease-release',
          mediaTitle: 'Example Movie 1080p',
          episode: null,
          group: null,
          resolution: null,
        ),
      ],
    );
    // 租约到期是注入时钟上的算术：时钟只在测试显式推进时走，心跳计时器晚到
    // 多久（CI 满载）都跨不过租约边界——断言的是「续期发生了」，不是「调度
    // 够快」。
    const int leaseMs = 90;
    int clockAt = _nowAt;
    final VideoDownloadSubscriptionService service = _service(
      database: database,
      provider: provider,
      enqueue: (VideoDownloadEnqueueRequest request) =>
          _persistFakeJob(database, request, 'lease-job'),
      leaseDuration: const Duration(milliseconds: leaseMs),
      now: () => DateTime.fromMillisecondsSinceEpoch(clockAt),
    );
    // tearDown 后进先出：必须登记在 _service（其 dispose 会等在途的 check）
    // 之后，断言失败时才先放行被挂起的搜索，而不是让 dispose 卡到测试超时。
    addTearDown(provider.releaseSearch);

    final Future<void> check = service.checkNow();
    await provider.searchEntered.future.timeout(const Duration(seconds: 2));
    final VideoDownloadSubscriptionRow claimed = (await database
        .getVideoDownloadSubscription('lease-heartbeat'))!;
    expect(claimed.claimedBy, 'subscription-test-worker');
    expect(claimed.claimExpiresAt, _nowAt + leaseMs);

    // 两次推进，第二次越过最初的到期点 _nowAt + leaseMs：只有心跳把租约
    // 续到新时刻之后，worker 才仍持有它。
    clockAt = _nowAt + 60;
    await _waitForSubscription(
      database,
      'lease-heartbeat',
      (VideoDownloadSubscriptionRow row) =>
          row.claimExpiresAt == clockAt + leaseMs,
    );
    clockAt = _nowAt + 120;
    final VideoDownloadSubscriptionRow held = await _waitForSubscription(
      database,
      'lease-heartbeat',
      (VideoDownloadSubscriptionRow row) =>
          row.claimExpiresAt == clockAt + leaseMs,
    );
    expect(held.claimedBy, 'subscription-test-worker');
    expect(held.claimExpiresAt, greaterThan(_nowAt + leaseMs));
    final VideoDownloadSubscriptionRow? stolen = await database
        .claimNextVideoDownloadSubscription(
          workerId: 'competing-subscription-worker',
          nowAt: clockAt,
          leaseDurationMs: 1000,
        );
    expect(stolen, isNull);

    provider.releaseSearch();
    await check;
    final VideoDownloadSubscriptionRow completed = (await database
        .getVideoDownloadSubscription('lease-heartbeat'))!;
    expect(completed.claimedBy, isNull);
    expect(completed.enabled, isFalse);
    expect(completed.fulfilledAt, isNotNull);
  });

  test(
    'a failed completion CAS does not overwrite the new lease owner',
    () async {
      final FushiDatabase database = await _openDatabase();
      final int sourceId = await _insertVideoSource(database);
      await _insertSubscription(
        database,
        id: 'lost-subscription-lease',
        sourceId: sourceId,
        resourceProvider: 'torznab:indexer-a',
        mediaKind: 'movie',
        discoveryCategory: 'movie',
        mode: 'oneShot',
        filters: <String, Object?>{'strict': true, 'quality': '1080p'},
      );
      final _FakeResourceProvider provider = _FakeResourceProvider(
        id: 'torznab',
        pauseSearch: true,
        candidates: <VideoResourceCandidate>[
          _candidate(
            providerId: 'torznab',
            instanceId: 'indexer-a',
            remoteId: 'lost-lease-release',
            mediaTitle: 'Example Movie 1080p',
            episode: null,
            group: null,
            resolution: null,
          ),
        ],
      );
      addTearDown(provider.releaseSearch);
      final VideoDownloadSubscriptionService service = _service(
        database: database,
        provider: provider,
        enqueue: (VideoDownloadEnqueueRequest request) =>
            _persistFakeJob(database, request, 'lost-lease-job'),
      );

      final Future<void> check = service.checkNow();
      await provider.searchEntered.future.timeout(const Duration(seconds: 2));
      await database.updateVideoDownloadSubscription(
        'lost-subscription-lease',
        const VideoDownloadSubscriptionsCompanion(
          claimedBy: Value<String?>('competing-subscription-worker'),
          claimExpiresAt: Value<int?>(_nowAt + 60000),
          updatedAt: Value<int>(_nowAt),
        ),
      );
      provider.releaseSearch();
      await check;

      final VideoDownloadSubscriptionRow row = (await database
          .getVideoDownloadSubscription('lost-subscription-lease'))!;
      expect(row.claimedBy, 'competing-subscription-worker');
      expect(row.enabled, isTrue);
      expect(row.retryCount, 0);
      expect(row.lastError, isNull);
    },
  );

  test('BT 站来源找不到：订阅暂停在固定间隔，不指数退避、不发请求', () async {
    final FushiDatabase database = await _openDatabase();
    final int sourceId = await _insertVideoSource(database);
    await _insertSubscription(
      database,
      id: 'no-site',
      sourceId: sourceId,
      // 旧内置源的持久化写法；当前没有任何 Nyaa 式用户站点。
      resourceProvider: 'nyaa:nyaa.si',
      mediaKind: 'tv',
      discoveryCategory: 'anime',
      filters: const <String, Object?>{},
    );
    // 注册表里只有别的格式的站点：不能被拿来顶 Nyaa 订阅。
    final _FakeResourceProvider other = _FakeResourceProvider(
      id: 'apibay:site-apibay',
      candidates: <VideoResourceCandidate>[
        _candidate(
          providerId: 'apibay',
          instanceId: 'site-apibay',
          remoteId: 'x',
          episode: 1,
        ),
      ],
    );
    int enqueued = 0;
    int atMs = _nowAt;
    final VideoDownloadSubscriptionService service = _service(
      database: database,
      provider: other,
      now: () => DateTime.fromMillisecondsSinceEpoch(atMs),
      enqueue: (VideoDownloadEnqueueRequest _) async {
        enqueued++;
        return 'unused';
      },
    );

    for (int round = 0; round < 3; round++) {
      await service.checkNow();
      final VideoDownloadSubscriptionRow row = (await database
          .getVideoDownloadSubscription('no-site'))!;
      expect(row.lastError, kVideoSubscriptionBtSiteMissingError);
      expect(isVideoSubscriptionBtSiteMissingError(row.lastError), isTrue);
      expect(
        row.nextCheckAt,
        atMs + const Duration(minutes: 15).inMilliseconds,
        reason: '第 $round 轮：等用户加站点不是故障，间隔固定为基准间隔',
      );
      atMs = row.nextCheckAt! + 1;
    }
    expect(other.requestedPages, isEmpty, reason: '别的格式的站点不该被搜');
    expect(enqueued, 0);
  });
}

/// 从 `[00]` 起编的在播剧：库里 `[00]..[10]` 已入库，并经零起对齐绑到规范
/// `S01E01..S01E11`（绑定是刮削协调器落库的结果，这里直接写）。
Future<void> _insertZeroBasedAlignedWork(
  FushiDatabase database, {
  required int sourceId,
  required String externalId,
}) async {
  final int collectionId = await database.createMediaCollection(
    'Example Show',
    collectionType: 'playlist',
  );
  final List<String> bookUids = <String>[];
  for (int i = 0; i <= 10; i++) {
    final String fileName =
        '[SubsPlease] Example Show - ${i.toString().padLeft(2, '0')} [1080p].mkv';
    final String bookUid = 'video/zero-based-$i';
    bookUids.add(bookUid);
    await database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value<String>(bookUid),
        title: Value<String>(fileName),
        videoPath: Value<StoredPath?>(
          rootRegistry.toStored('D:\\Videos\\Example Show\\$fileName'),
        ),
        sourceId: Value<int?>(sourceId),
      ),
    );
    await database.addToCollection(collectionId, MediaKind.video, bookUid);
  }
  final int workId = await database.upsertVideoMetadataWork(
    VideoMetadataWorksCompanion.insert(
      collectionId: Value<int?>(collectionId),
      mediaType: 'tv',
      title: 'Example Show',
      updatedAt: _nowAt,
    ),
  );
  await database.replaceVideoMetadataProviderIdentities(
    workId: workId,
    identities: <VideoMetadataProviderIdentitiesCompanion>[
      VideoMetadataProviderIdentitiesCompanion.insert(
        identityKey: 'work:$workId:anilist',
        provider: 'anilist',
        externalId: externalId,
        isPrimary: const Value<bool>(true),
        updatedAt: _nowAt,
      ),
    ],
  );
  await database
      .replaceVideoMetadataSeasons(workId, <VideoMetadataSeasonsCompanion>[
        VideoMetadataSeasonsCompanion.insert(
          workId: workId,
          seasonNumber: 1,
          title: const Value<String?>('Season 1'),
          updatedAt: _nowAt,
        ),
      ]);
  final int seasonId = (await database.getVideoMetadataSeasons(
    workId,
  )).single.id;
  await database
      .replaceVideoMetadataEpisodes(seasonId, <VideoMetadataEpisodesCompanion>[
        for (int i = 0; i < 12; i++)
          VideoMetadataEpisodesCompanion.insert(
            seasonId: seasonId,
            bookUid: Value<String?>(i <= 10 ? bookUids[i] : null),
            episodeNumber: i + 1,
            title: Value<String?>('Episode ${i + 1}'),
            updatedAt: _nowAt,
          ),
      ]);
}

String _zeroBasedReleaseTitle(int episode) =>
    '[SubsPlease] Example Show - ${episode.toString().padLeft(2, '0')} [1080p]';

VideoResourceCandidate _candidate({
  String providerId = 'nyaa',
  String instanceId = _nyaaSiteId,
  required String remoteId,
  int? episode,
  String? mediaTitle,
  String? group = 'SubsPlease',
  String? resolution = '1080p',
  bool trusted = true,
  int seeders = 10,
  String category = '1_2',
}) => _FakeResourceCandidate(
  providerId: providerId,
  instanceId: instanceId,
  remoteId: remoteId,
  title: mediaTitle ?? '[SubsPlease] Example Show - $episode [1080p]',
  infoHash: remoteId.hashCode
      .abs()
      .toRadixString(16)
      .padLeft(40, '0')
      .substring(0, 40),
  releaseGroup: group,
  resolution: resolution,
  trusted: trusted,
  seeders: seeders,
  category: category,
);

class _FakeResourceCandidate extends VideoResourceCandidate {
  _FakeResourceCandidate({
    required String providerId,
    required String instanceId,
    required String remoteId,
    required String title,
    required String infoHash,
    required String? releaseGroup,
    required String? resolution,
    required bool trusted,
    required int seeders,
    required String category,
  }) : super(
         providerId: providerId,
         providerInstanceId: instanceId,
         remoteId: remoteId,
         title: title,
         providerPriority: 10,
         infoHash: infoHash,
         releaseGroup: releaseGroup,
         resolution: resolution,
         trusted: trusted,
         seeders: seeders,
         category: category,
       );
}

class _FakeResourceProvider implements VideoResourceProvider {
  _FakeResourceProvider({
    required this.id,
    List<VideoResourceCandidate> candidates = const <VideoResourceCandidate>[],
    ProviderBatchResult<VideoResourceCandidate>? result,
    Map<int, ProviderBatchResult<VideoResourceCandidate>> resultsByPage =
        const <int, ProviderBatchResult<VideoResourceCandidate>>{},
    bool pauseSearch = false,
  }) : _result =
           result ??
           ProviderBatchResult<VideoResourceCandidate>.success(candidates),
       _resultsByPage = resultsByPage,
       _searchGate = pauseSearch ? Completer<void>() : null;

  @override
  final String id;

  /// 测试替身不限域：本套件断言的是订阅调度，不该再依赖「id 恰好叫 torznab」
  /// 这种间接门控。
  @override
  Set<VideoDiscoveryCategory> get categories =>
      const <VideoDiscoveryCategory>{};

  final ProviderBatchResult<VideoResourceCandidate> _result;
  final Map<int, ProviderBatchResult<VideoResourceCandidate>> _resultsByPage;
  final Completer<void>? _searchGate;
  final Completer<void> searchEntered = Completer<void>();
  final List<int> requestedPages = <int>[];
  final List<int> requestedLimits = <int>[];

  void releaseSearch() {
    final Completer<void>? gate = _searchGate;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  @override
  int get priority => 10;

  @override
  Future<ProviderBatchResult<VideoResourceCandidate>> search(
    VideoResourceSearchRequest request,
  ) async {
    requestedPages.add(request.page);
    requestedLimits.add(request.limit);
    if (!searchEntered.isCompleted) searchEntered.complete();
    await _searchGate?.future;
    return _resultsByPage[request.page] ?? _result;
  }

  @override
  Future<TorrentAddPayload> resolve(VideoResourceCandidate candidate) async =>
      TorrentMagnetPayload(
        magnetUri: 'magnet:?xt=urn:btih:${candidate.infoHash}',
        torrentId: candidate.infoHash,
      );

  @override
  void close() {}
}
