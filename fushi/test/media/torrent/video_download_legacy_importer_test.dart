import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/torrent/legacy_download_records.dart';
import 'package:fushi/src/media/torrent/video_download_legacy_importer.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

/// v182 落盘的旧计划 JSON 形状（写它的代码已删除；字段名按旧版逐字冻结，作为
/// 宿主步骤 `n1/legacy_plans_final` 的输入 fixture）。
Map<String, Object?> _v182PlanJson(LegacyDownloadPlan plan) =>
    <String, Object?>{
      'id': plan.id,
      'createdAtMs': plan.createdAtMs,
      'anilistId': plan.anilistId,
      'seriesTitle': plan.seriesTitle,
      'coverUrl': plan.coverUrl,
      'torrentTitle': plan.torrentTitle,
      'magnet': plan.magnet,
      'qbCategory': plan.qbCategory,
      'subtitles': <Map<String, Object?>>[
        for (final LegacyPlanSubtitle s in plan.subtitles)
          <String, Object?>{
            'episode': s.episode,
            'fileName': s.fileName,
            'stagedPath': s.stagedPath,
            'language': s.language,
          },
      ],
      'status': plan.status,
      'failReason': null,
      'collectionId': plan.collectionId,
      'importedEarly': false,
      'importInProgress': false,
      'contentKind': plan.contentKind,
      'jimakuEntryId': plan.jimakuEntryId,
      'jimakuEntryName': null,
      'jimakuLanguage': null,
      'subtitleStatus': plan.subtitleStatus,
      'subtitleNote': null,
      'subtitleAttempts': 0,
      'subtitleLastAttemptAtMs': null,
      'subtitleAlignPending': false,
    };

/// v182 落盘的旧订阅 JSON 形状（同上，逐字冻结）。
Map<String, Object?> _v182SubscriptionJson(
  LegacyDownloadSubscription subscription,
) => <String, Object?>{
  'id': subscription.id,
  'createdAtMs': subscription.createdAtMs,
  'anilistId': subscription.anilistId,
  'seriesTitle': subscription.seriesTitle,
  'coverUrl': subscription.coverUrl,
  'nyaaQuery': subscription.nyaaQuery,
  'category': subscription.category,
  'trustedOnly': subscription.trustedOnly,
  'releaseGroup': subscription.releaseGroup,
  'resolution': subscription.resolution,
  'jimakuEntryId': subscription.jimakuEntryId,
  'jimakuEntryName': subscription.jimakuEntryName,
  'jimakuLanguage': subscription.jimakuLanguage,
  'startAfterEpisode': subscription.startAfterEpisode,
  'processedEpisodes': subscription.processedEpisodes.toList()..sort(),
  'enabled': subscription.enabled,
  'lastCheckedAtMs': subscription.lastCheckedAtMs,
  'lastMatchedAtMs': subscription.lastMatchedAtMs,
  'lastError': subscription.lastError,
};

void main() {
  late Directory root;
  late FushiDatabase database;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('fushi-legacy-v78-');
    database = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await database.close();
    if (root.existsSync()) await root.delete(recursive: true);
  });

  Future<File> writePlan(LegacyDownloadPlan plan) async {
    final Directory directory = Directory(p.join(root.path, 'plans'));
    await directory.create(recursive: true);
    final File file = File(p.join(directory.path, '${plan.id}.json'));
    await file.writeAsString(jsonEncode(_v182PlanJson(plan)));
    return file;
  }

  Future<File> writeSubscription(
    LegacyDownloadSubscription subscription,
  ) async {
    final Directory directory = Directory(p.join(root.path, 'subscriptions'));
    await directory.create(recursive: true);
    final File file = File(p.join(directory.path, '${subscription.id}.json'));
    await file.writeAsString(jsonEncode(_v182SubscriptionJson(subscription)));
    return file;
  }

  LegacyDownloadPlan plan({
    String status = LegacyDownloadPlan.statusDownloading,
    String contentKind = LegacyDownloadPlan.kindVideo,
    int? collectionId,
    List<LegacyPlanSubtitle> subtitles = const <LegacyPlanSubtitle>[],
  }) => LegacyDownloadPlan(
    id: '0123456789abcdef0123456789abcdef01234567',
    createdAtMs: 1234,
    anilistId: 42,
    seriesTitle: 'Example Show',
    coverUrl: 'https://example.test/cover.jpg',
    torrentTitle: '[Group] Example Show - 02 [1080p]',
    magnet: 'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567',
    qbCategory: 'hibiki',
    subtitles: subtitles,
    status: status,
    contentKind: contentKind,
    collectionId: collectionId,
    jimakuEntryId: 77,
    subtitleStatus: subtitles.isEmpty
        ? LegacyDownloadPlan.subtitleNone
        : LegacyDownloadPlan.subtitleResolved,
  );

  LegacyTorrentBinding matchingBinding(LegacyDownloadPlan value) =>
      LegacyTorrentBinding(
        torrentHash: value.id.toUpperCase(),
        title: value.torrentTitle,
        category: value.qbCategory,
        backendKind: 'qbittorrent',
        backendTaskId: value.id,
        backendProfileId: 'default',
        fingerprint: 'qb:local-instance',
        observedSavePath: r'Z:\downloads\Example Show',
      );

  test(
    'imports a confirmed plan atomically, archives JSON, and leaves subtitle '
    'staging untouched',
    () async {
      final Directory staging = Directory(p.join(root.path, 'subs', 'plan'));
      await staging.create(recursive: true);
      final File subtitleFile = File(p.join(staging.path, 'episode-02.zh.ass'));
      await subtitleFile.writeAsString('subtitle bytes');
      final LegacyDownloadPlan legacy = plan(
        subtitles: <LegacyPlanSubtitle>[
          LegacyPlanSubtitle(
            episode: 2,
            fileName: 'episode-02.zh.ass',
            stagedPath: subtitleFile.path,
            language: 'zh',
          ),
        ],
      );
      final File source = await writePlan(legacy);
      final VideoDownloadLegacyImporter importer = VideoDownloadLegacyImporter(
        database: database,
        baseDirectory: root,
        torrentMatcher: (LegacyTorrentProbe _) async => matchingBinding(legacy),
      );

      final LegacyVideoDownloadImportReport report = await importer.importAll();

      expect(report.importedPlans, 1);
      expect(report.quarantinedFiles, isEmpty);
      expect(source.existsSync(), isFalse);
      expect(
        File(
          p.join(
            root.path,
            'legacy_import_archive',
            'plans',
            p.basename(source.path),
          ),
        ).existsSync(),
        isTrue,
      );
      expect(subtitleFile.readAsStringSync(), 'subtitle bytes');

      final VideoDownloadJobRow job =
          (await database.getVideoDownloadJobs()).single;
      expect(job.lifecycle, VideoDownloadJobLifecycle.active);
      expect(job.stage, VideoDownloadJobStage.download);
      expect(job.organizationPolicy, 'legacy');
      expect(job.backendKind, 'qbittorrent');
      expect(job.backendProfileId, 'default');
      expect(job.fingerprint, 'qb:local-instance');
      expect(job.torrentHash, legacy.id);
      expect(job.observedSavePath, r'Z:\downloads\Example Show');

      final VideoDownloadJobSubtitleRow subtitle =
          (await database.getVideoDownloadJobSubtitles(job.jobId)).single;
      expect(subtitle.status, VideoDownloadJobSubtitleStatus.staged);
      expect(subtitle.stagedPath, subtitleFile.path);
      expect(subtitle.finalPath, isNull);
    },
  );

  for (final (String, String) kinds in <(String, String)>[
    (LegacyDownloadPlan.kindBook, 'novel'),
    (LegacyDownloadPlan.kindAudiobook, 'audiobook'),
    (LegacyDownloadPlan.kindGame, 'game'),
    (LegacyDownloadPlan.kindAuto, 'tv'),
  ]) {
    test('preserves the domain and backend of legacy ${kinds.$1}', () async {
      final LegacyDownloadPlan legacy = plan(contentKind: kinds.$1);
      await writePlan(legacy);
      final LegacyVideoDownloadImportReport report =
          await VideoDownloadLegacyImporter(
            database: database,
            baseDirectory: root,
            torrentMatcher: (LegacyTorrentProbe _) async =>
                matchingBinding(legacy),
          ).importAll();

      expect(report.importedPlans, 1);
      final VideoDownloadJobRow job =
          (await database.getVideoDownloadJobs()).single;
      final bool isAuto = kinds.$1 == LegacyDownloadPlan.kindAuto;
      expect(job.mediaKind, kinds.$2);
      expect(job.discoveryCategory, isAuto ? 'anime' : null);
      expect(job.resourceProvider, isAuto ? 'nyaa' : 'legacy');
      expect(
        job.organizationPolicy,
        isAuto ? 'legacy' : 'discovery-${kinds.$2}',
      );
      expect(job.subtitlePolicy, 'none');
      expect(job.jobId, 'legacy-plan:${legacy.id}');
      expect(job.torrentHash, legacy.id);
      expect(job.backendTaskId, legacy.id);
      expect(job.category, legacy.qbCategory);
      expect(job.fingerprint, 'qb:local-instance');
      expect(job.stage, VideoDownloadJobStage.download);
      expect(job.lifecycle, VideoDownloadJobLifecycle.active);
    });
  }

  test(
    'requires hash, title, and category before binding a legacy backend',
    () async {
      final LegacyDownloadPlan legacy = plan();
      await writePlan(legacy);
      final VideoDownloadLegacyImporter importer = VideoDownloadLegacyImporter(
        database: database,
        baseDirectory: root,
        torrentMatcher: (LegacyTorrentProbe _) async => LegacyTorrentBinding(
          torrentHash: legacy.id,
          title: '${legacy.torrentTitle} mismatch',
          category: legacy.qbCategory,
          backendKind: 'qbittorrent',
          fingerprint: 'qb:must-not-bind',
        ),
      );

      final LegacyVideoDownloadImportReport report = await importer.importAll();
      final VideoDownloadJobRow job =
          (await database.getVideoDownloadJobs()).single;

      expect(job.lifecycle, VideoDownloadJobLifecycle.needsAttention);
      expect(job.backendKind, 'legacy');
      expect(job.fingerprint, startsWith('legacy-unbound:'));
      expect(job.lastError, contains('hash, title, and category'));
      expect(
        report.issues.map((LegacyImportIssue issue) => issue.kind),
        contains(LegacyImportIssueKind.backendUnconfirmed),
      );
    },
  );

  test('missing legacy collection is nulled and made actionable', () async {
    final LegacyDownloadPlan legacy = plan(collectionId: 999);
    await writePlan(legacy);
    final VideoDownloadLegacyImporter importer = VideoDownloadLegacyImporter(
      database: database,
      baseDirectory: root,
      torrentMatcher: (LegacyTorrentProbe _) async => matchingBinding(legacy),
    );

    final LegacyVideoDownloadImportReport report = await importer.importAll();
    final VideoDownloadJobRow job =
        (await database.getVideoDownloadJobs()).single;

    expect(job.collectionId, isNull);
    expect(job.lifecycle, VideoDownloadJobLifecycle.needsAttention);
    expect(job.lastError, contains('collection is unavailable'));
    expect(
      report.issues.map((LegacyImportIssue issue) => issue.kind),
      contains(LegacyImportIssueKind.missingReference),
    );
  });

  test(
    'replaying a committed file is idempotent and only finishes archive',
    () async {
      final LegacyDownloadPlan legacy = plan();
      final File original = await writePlan(legacy);
      final VideoDownloadLegacyImporter importer = VideoDownloadLegacyImporter(
        database: database,
        baseDirectory: root,
        torrentMatcher: (LegacyTorrentProbe _) async => matchingBinding(legacy),
      );
      await importer.importAll();

      final File archived = File(
        p.join(
          root.path,
          'legacy_import_archive',
          'plans',
          p.basename(original.path),
        ),
      );
      await Directory(p.dirname(original.path)).create(recursive: true);
      await original.writeAsBytes(await archived.readAsBytes());

      final LegacyVideoDownloadImportReport second = await importer.importAll();

      expect(second.importedPlans, 0);
      expect(second.alreadyImportedFiles, 1);
      expect(await database.getVideoDownloadJobs(), hasLength(1));
      expect(original.existsSync(), isFalse);
    },
  );

  test(
    'imports processed episodes and quarantines corrupt neighbours',
    () async {
      final LegacyDownloadSubscription subscription =
          LegacyDownloadSubscription(
            id: 'legacy-subscription-id',
            createdAtMs: 2000,
            anilistId: 84,
            seriesTitle: 'Subscribed Show',
            nyaaQuery: 'Subscribed Show',
            category: '1_2',
            trustedOnly: true,
            releaseGroup: 'Group',
            resolution: '1080p',
            jimakuEntryId: 99,
            jimakuEntryName: 'Subscribed Show',
            jimakuLanguage: 'ja',
            startAfterEpisode: 1,
            processedEpisodes: const <int>{2, 4},
            lastCheckedAtMs: 2100,
            lastMatchedAtMs: 2200,
          );
      await writeSubscription(subscription);
      final Directory subscriptionDirectory = Directory(
        p.join(root.path, 'subscriptions'),
      );
      final File corrupt = File(p.join(subscriptionDirectory.path, 'bad.json'));
      await corrupt.writeAsString('{not-json');
      final VideoDownloadLegacyImporter importer = VideoDownloadLegacyImporter(
        database: database,
        baseDirectory: root,
        subscriptionBackendResolver: (LegacyDownloadSubscription _) async =>
            const LegacySubscriptionBackendBinding(
              backendKind: 'embedded',
              fingerprint: 'embedded:install-id',
              category: 'hibiki',
            ),
        now: () => DateTime.fromMillisecondsSinceEpoch(3000),
      );

      final LegacyVideoDownloadImportReport report = await importer.importAll();

      expect(report.importedSubscriptions, 1);
      expect(report.importedSubscriptionItems, 2);
      expect(report.quarantinedFiles, <String>['bad.json']);
      expect(
        File(
          p.join(
            root.path,
            'legacy_import_quarantine',
            'subscriptions',
            'bad.json',
          ),
        ).existsSync(),
        isTrue,
      );
      final VideoDownloadSubscriptionRow row =
          (await database.getVideoDownloadSubscriptions()).single;
      expect(row.enabled, isTrue);
      expect(row.organizationPolicy, 'legacy');
      expect(row.subtitlePolicy, 'required');
      expect(row.nextCheckAt, 3000);
      final Map<String, dynamic> filters =
          jsonDecode(row.filterJson) as Map<String, dynamic>;
      expect(filters['strict'], isTrue);
      expect(filters['releaseGroup'], 'Group');
      expect(filters['resolution'], '1080p');
      expect(filters['trustedOnly'], isTrue);

      final List<VideoDownloadSubscriptionItemRow> items = await database
          .getVideoDownloadSubscriptionItems(row.subscriptionId);
      expect(
        items.map(
          (VideoDownloadSubscriptionItemRow item) => item.logicalItemKey,
        ),
        <String>['S01E02', 'S01E04'],
      );
      expect(
        items.every(
          (VideoDownloadSubscriptionItemRow item) =>
              item.status == VideoDownloadSubscriptionItemStatus.processed,
        ),
        isTrue,
      );
    },
  );

  test('keeps an unbound legacy subscription visible but disabled', () async {
    final LegacyDownloadSubscription subscription = LegacyDownloadSubscription(
      id: 'unbound',
      createdAtMs: 100,
      anilistId: 12,
      seriesTitle: 'Unbound Show',
      nyaaQuery: 'Unbound Show',
      category: '1_0',
      releaseGroup: 'Group',
      startAfterEpisode: 0,
    );
    await writeSubscription(subscription);

    final LegacyVideoDownloadImportReport report =
        await VideoDownloadLegacyImporter(
          database: database,
          baseDirectory: root,
        ).importAll();
    final VideoDownloadSubscriptionRow row =
        (await database.getVideoDownloadSubscriptions()).single;

    expect(row.enabled, isFalse);
    expect(row.backendKind, 'legacy');
    expect(row.lastError, startsWith('needsAttention:'));
    expect(
      report.issues.map((LegacyImportIssue issue) => issue.kind),
      contains(LegacyImportIssueKind.backendUnconfirmed),
    );
  });

  // 设计 batch3 §3.11：Jimaku 意图（字幕待反查 / 待对时间轴）与非视频内容种类
  // 已能映射进任务表，不需要加列。这里用 v182 真实落盘的原样 JSON（含旧版才有的
  // `subtitleAlignPending` 等字段）钉住这条映射。
  test(
    'v182 raw plan JSON: pending Jimaku intent, align-pending stage and non-video kind',
    () async {
      final Directory plans = Directory(p.join(root.path, 'plans'));
      await plans.create(recursive: true);
      const String videoHash = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      const String audiobookHash = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      await File(p.join(plans.path, '$videoHash.json')).writeAsString(
        jsonEncode(<String, Object?>{
          'id': videoHash,
          'createdAtMs': 10,
          'anilistId': 7,
          'seriesTitle': 'Pending Show',
          'torrentTitle': '[G] Pending Show - 01',
          'magnet': 'magnet:?xt=urn:btih:$videoHash',
          'qbCategory': 'fushi',
          'subtitles': <Object?>[],
          'status': 'downloading',
          'contentKind': 'video',
          'jimakuEntryId': 5,
          'jimakuEntryName': 'Pending Show',
          'jimakuLanguage': 'ja',
          'subtitleStatus': 'pending',
          'subtitleAttempts': 1,
          'subtitleAlignPending': true,
        }),
      );
      await File(p.join(plans.path, '$audiobookHash.json')).writeAsString(
        jsonEncode(<String, Object?>{
          'id': audiobookHash,
          'createdAtMs': 20,
          'seriesTitle': 'Some Audiobook',
          'torrentTitle': 'Some Audiobook [m4b]',
          'magnet': 'magnet:?xt=urn:btih:$audiobookHash',
          'qbCategory': 'fushi',
          'status': 'downloading',
          'contentKind': 'audiobook',
        }),
      );

      final LegacyVideoDownloadImportReport report =
          await VideoDownloadLegacyImporter(
            database: database,
            baseDirectory: root,
          ).importAll();

      expect(report.importedPlans, 2);
      expect(report.quarantinedFiles, isEmpty);
      final Map<String, VideoDownloadJobRow> jobs =
          <String, VideoDownloadJobRow>{
            for (final VideoDownloadJobRow job
                in await database.getVideoDownloadJobs())
              job.torrentHash!: job,
          };
      final VideoDownloadJobRow video = jobs[videoHash]!;
      expect(video.mediaKind, 'tv');
      expect(video.subtitlePolicy, 'bestEffort');
      expect(video.externalId, '7');
      final VideoDownloadJobRow audiobook = jobs[audiobookHash]!;
      expect(audiobook.mediaKind, 'audiobook');
      expect(audiobook.organizationPolicy, 'discovery-audiobook');
      expect(audiobook.subtitlePolicy, 'none');
    },
  );
}
