import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/torrent/legacy_download_records.dart';
import 'package:fushi/src/media/torrent/video_download_legacy_importer.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart'
    show pruneResumeFiles;
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show loadEmbeddedTorrentResumeIds;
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

/// 外接 qBittorrent 后端（身份固定，便于断言）。
const VideoDownloadBackendIdentity _qbIdentity = VideoDownloadBackendIdentity(
  kind: 'qbittorrent',
  profileId: 'default',
  fingerprint: 'qb:local-instance',
);

const QbConnectionConfig _qbConfig = QbConnectionConfig(
  backend: QbConnectionConfig.backendQbittorrent,
  baseUrl: 'http://127.0.0.1:8080',
  category: 'hibiki',
);

/// 宿主步骤 `n1/legacy_plans_final`（设计 batch3 §2.5 H4 / §3.11）：经 app 宿主步骤
/// 执行器跑，导入与账本同一事务，完成后只补归档。
void main() {
  late Directory root;
  late FushiDatabase database;
  late List<LegacyImportIssue> issues;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('fushi-legacy-v78-');
    database = FushiDatabase.forTesting(NativeDatabase.memory());
    issues = <LegacyImportIssue>[];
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
        backendKind: _qbIdentity.kind,
        backendTaskId: value.id,
        backendProfileId: _qbIdentity.profileId,
        fingerprint: _qbIdentity.fingerprint,
        observedSavePath: r'Z:\downloads\Example Show',
      );

  LegacyDownloadBackend qbBackend(LegacyTorrentMatcher matcher) =>
      LegacyExternalDownloadBackend(
        config: _qbConfig,
        identity: _qbIdentity,
        matcher: matcher,
      );

  /// app 宿主步骤执行器（D2-app / M2b 仍是占位），只跑本步骤。
  Future<HostStepReport> runStep(
    LegacyDownloadBackend backend, {
    MigrationFaultInjector? faults,
  }) => HostStepRunner(
    db: database,
    side: HostStepSide.app,
    faults: faults,
    steps: <HostStep>[
      const PendingHostStep(V183HostStepId.d2LayoutApp, owner: 'D2-app'),
      const PendingHostStep(V183HostStepId.m2LnreaderImport, owner: 'M2b'),
      VideoDownloadLegacyImportStep(
        baseDirectory: root,
        resolveBackend: () async => backend,
        onIssue: issues.add,
        now: () => DateTime.fromMillisecondsSinceEpoch(3000),
      ),
    ],
  ).run();

  Future<String?> ledgerKind() async =>
      (await database
              .customSelect(
                'SELECT kind FROM schema_migration_segments WHERE segment_id = ?',
                variables: <Variable<Object>>[
                  Variable<String>(V183HostStepId.n1LegacyPlansFinal.id),
                ],
              )
              .getSingleOrNull())
          ?.read<String>('kind');

  File archived(String kind, String name) =>
      File(p.join(root.path, 'legacy_import_archive', kind, name));

  test('imports a confirmed plan in the ledger transaction, archives JSON, and '
      'leaves subtitle staging untouched', () async {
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

    final HostStepReport report = await runStep(
      qbBackend((LegacyTorrentProbe _) async => matchingBinding(legacy)),
    );

    expect(report.applied, <V183HostStepId>[V183HostStepId.n1LegacyPlansFinal]);
    expect(await ledgerKind(), 'host');
    expect(issues, isEmpty);
    expect(source.existsSync(), isFalse);
    expect(archived('plans', p.basename(source.path)).existsSync(), isTrue);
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
  });

  for (final (String, String) kinds in <(String, String)>[
    (LegacyDownloadPlan.kindBook, 'novel'),
    (LegacyDownloadPlan.kindAudiobook, 'audiobook'),
    (LegacyDownloadPlan.kindGame, 'game'),
    (LegacyDownloadPlan.kindAuto, 'tv'),
  ]) {
    test('preserves the domain and backend of legacy ${kinds.$1}', () async {
      final LegacyDownloadPlan legacy = plan(contentKind: kinds.$1);
      await writePlan(legacy);
      await runStep(
        qbBackend((LegacyTorrentProbe _) async => matchingBinding(legacy)),
      );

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
    'external backend: requires hash, title, and category before binding',
    () async {
      final LegacyDownloadPlan legacy = plan();
      await writePlan(legacy);
      await runStep(
        qbBackend(
          (LegacyTorrentProbe _) async => LegacyTorrentBinding(
            torrentHash: legacy.id,
            title: '${legacy.torrentTitle} mismatch',
            category: legacy.qbCategory,
            backendKind: 'qbittorrent',
            fingerprint: 'qb:must-not-bind',
          ),
        ),
      );
      final VideoDownloadJobRow job =
          (await database.getVideoDownloadJobs()).single;

      expect(job.lifecycle, VideoDownloadJobLifecycle.needsAttention);
      expect(job.backendKind, 'legacy');
      expect(job.fingerprint, startsWith('legacy-unbound:'));
      expect(job.lastError, contains('hash, title, and category'));
      expect(
        issues.map((LegacyImportIssue issue) => issue.kind),
        contains(LegacyImportIssueKind.backendUnconfirmed),
      );
    },
  );

  test('external backend unreachable: plan is kept and actionable', () async {
    final LegacyDownloadPlan legacy = plan();
    await writePlan(legacy);
    await runStep(
      qbBackend(
        (LegacyTorrentProbe _) async =>
            throw const SocketException('connection refused'),
      ),
    );
    final VideoDownloadJobRow job =
        (await database.getVideoDownloadJobs()).single;
    expect(job.lifecycle, VideoDownloadJobLifecycle.needsAttention);
    expect(job.backendKind, 'legacy');
    expect(await ledgerKind(), 'host');
  });

  test('missing legacy collection is nulled and made actionable', () async {
    final LegacyDownloadPlan legacy = plan(collectionId: 999);
    await writePlan(legacy);
    await runStep(
      qbBackend((LegacyTorrentProbe _) async => matchingBinding(legacy)),
    );
    final VideoDownloadJobRow job =
        (await database.getVideoDownloadJobs()).single;

    expect(job.collectionId, isNull);
    expect(job.lifecycle, VideoDownloadJobLifecycle.needsAttention);
    expect(job.lastError, contains('collection is unavailable'));
    expect(
      issues.map((LegacyImportIssue issue) => issue.kind),
      contains(LegacyImportIssueKind.missingReference),
    );
  });

  test(
    'embedded engine: binds by installation identity + infohash without '
    'contacting the engine, and the .resume survives the next prune',
    () async {
      final LegacyDownloadPlan legacy = plan();
      await writePlan(legacy);
      final Directory resumeDir = Directory(p.join(root.path, 'resume'));
      await resumeDir.create(recursive: true);
      final File resume = File(p.join(resumeDir.path, '${legacy.id}.resume'));
      await resume.writeAsString('resume bytes');

      // 导入前（宿主步骤还没提交）：plans/ 里的计划仍拥有它的种子。
      expect(await pendingLegacyPlanTorrentIds(root), <String>{legacy.id});

      await runStep(
        const LegacyEmbeddedDownloadBackend(config: QbConnectionConfig()),
      );

      final String installationId = PrefCodec.decode<String>(
        (await database.getPref(kVideoDownloadEmbeddedInstallationIdPrefKey))!,
        '',
      );
      expect(installationId, isNotEmpty);
      final VideoDownloadBackendIdentity identity =
          buildVideoDownloadBackendIdentity(
            config: const QbConnectionConfig(),
            resolvedBackend: QbConnectionConfig.backendEmbedded,
            embeddedInstallationId: installationId,
          );
      final VideoDownloadJobRow job =
          (await database.getVideoDownloadJobs()).single;
      expect(job.backendKind, 'embedded');
      expect(job.fingerprint, identity.fingerprint);
      expect(job.backendProfileId, identity.profileId);
      expect(job.backendTaskId, legacy.id);
      expect(job.torrentHash, legacy.id);
      expect(job.lifecycle, VideoDownloadJobLifecycle.active);
      expect(issues, isEmpty);

      // 导入后：JSON 已归档，保留集合改由任务行给出，resume 不被剪。
      expect(await pendingLegacyPlanTorrentIds(root), isEmpty);
      final Set<String> keepIds = await loadEmbeddedTorrentResumeIds(database);
      expect(keepIds, contains(legacy.id));
      expect(pruneResumeFiles(resumeDir: resumeDir.path, keepIds: keepIds), 0);
      expect(resume.readAsStringSync(), 'resume bytes');
    },
  );

  test(
    'embedded engine: reuses an existing installation id instead of minting one',
    () async {
      await database.setPref(
        kVideoDownloadEmbeddedInstallationIdPrefKey,
        PrefCodec.encode('install-1'),
      );
      await writePlan(plan());
      await runStep(
        const LegacyEmbeddedDownloadBackend(config: QbConnectionConfig()),
      );
      final VideoDownloadJobRow job =
          (await database.getVideoDownloadJobs()).single;
      expect(
        job.fingerprint,
        buildVideoDownloadBackendIdentity(
          config: const QbConnectionConfig(),
          resolvedBackend: QbConnectionConfig.backendEmbedded,
          embeddedInstallationId: 'install-1',
        ).fingerprint,
      );
    },
  );

  test('crash before the ledger transaction: nothing recorded, JSON stays and '
      'still owns its torrent; the next launch imports it', () async {
    final LegacyDownloadPlan legacy = plan();
    final File source = await writePlan(legacy);
    await expectLater(
      runStep(
        const LegacyEmbeddedDownloadBackend(config: QbConnectionConfig()),
        faults: _CrashAt(MigrationFaultPoint.hostStepAfterPrepare),
      ),
      throwsStateError,
    );
    expect(await ledgerKind(), isNull);
    expect(await database.getVideoDownloadJobs(), isEmpty);
    expect(source.existsSync(), isTrue);
    expect(await pendingLegacyPlanTorrentIds(root), <String>{legacy.id});

    await runStep(
      const LegacyEmbeddedDownloadBackend(config: QbConnectionConfig()),
    );
    expect(await ledgerKind(), 'host');
    expect(await database.getVideoDownloadJobs(), hasLength(1));
    expect(source.existsSync(), isFalse);
  });

  test(
    'crash after commit, before archive: the next launch only archives',
    () async {
      final LegacyDownloadPlan legacy = plan();
      final File source = await writePlan(legacy);
      await expectLater(
        runStep(
          const LegacyEmbeddedDownloadBackend(config: QbConnectionConfig()),
          faults: _CrashAt(MigrationFaultPoint.hostStepAfterCommit),
        ),
        throwsStateError,
      );
      expect(await ledgerKind(), 'host');
      expect(source.existsSync(), isTrue);

      final HostStepReport second = await runStep(
        const LegacyUnavailableDownloadBackend(),
      );
      expect(second.alreadyDone, <V183HostStepId>[
        V183HostStepId.n1LegacyPlansFinal,
      ]);
      expect(source.existsSync(), isFalse);
      expect(archived('plans', p.basename(source.path)).existsSync(), isTrue);
      final VideoDownloadJobRow job =
          (await database.getVideoDownloadJobs()).single;
      expect(job.backendKind, 'embedded', reason: '已完成的步骤不再改库');
    },
  );

  test('binds subscriptions to the configured backend and quarantines corrupt '
      'neighbours with a visible report row', () async {
    final LegacyDownloadSubscription subscription = LegacyDownloadSubscription(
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
    final File corrupt = File(p.join(root.path, 'subscriptions', 'bad.json'));
    await corrupt.writeAsString('{not-json');

    final HostStepReport report = await runStep(
      qbBackend((LegacyTorrentProbe _) async => null),
    );

    expect(report.applied, <V183HostStepId>[V183HostStepId.n1LegacyPlansFinal]);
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
    expect(corrupt.existsSync(), isFalse);
    expect(
      issues.map((LegacyImportIssue issue) => issue.kind),
      contains(LegacyImportIssueKind.corruptFile),
    );
    final VideoDownloadJobRow reportRow =
        (await database.getVideoDownloadJobs()).single;
    expect(reportRow.resourceProvider, 'legacy-import-report');
    expect(reportRow.lifecycle, VideoDownloadJobLifecycle.needsAttention);

    final VideoDownloadSubscriptionRow row =
        (await database.getVideoDownloadSubscriptions()).single;
    expect(row.enabled, isTrue);
    expect(row.backendKind, _qbIdentity.kind);
    expect(row.fingerprint, _qbIdentity.fingerprint);
    expect(row.category, _qbConfig.category);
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
      items.map((VideoDownloadSubscriptionItemRow item) => item.logicalItemKey),
      <String>['S01E02', 'S01E04'],
    );
    expect(
      items.every(
        (VideoDownloadSubscriptionItemRow item) =>
            item.status == VideoDownloadSubscriptionItemStatus.processed,
      ),
      isTrue,
    );
  });

  test(
    'without a usable backend a subscription stays visible but disabled',
    () async {
      await writeSubscription(
        LegacyDownloadSubscription(
          id: 'unbound',
          createdAtMs: 100,
          anilistId: 12,
          seriesTitle: 'Unbound Show',
          nyaaQuery: 'Unbound Show',
          category: '1_0',
          releaseGroup: 'Group',
          startAfterEpisode: 0,
        ),
      );

      await runStep(const LegacyUnavailableDownloadBackend());
      final VideoDownloadSubscriptionRow row =
          (await database.getVideoDownloadSubscriptions()).single;

      expect(row.enabled, isFalse);
      expect(row.backendKind, 'legacy');
      expect(row.lastError, startsWith('needsAttention:'));
      expect(
        issues.map((LegacyImportIssue issue) => issue.kind),
        contains(LegacyImportIssueKind.backendUnconfirmed),
      );
    },
  );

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

      await runStep(
        const LegacyEmbeddedDownloadBackend(config: QbConnectionConfig()),
      );

      final Map<String, VideoDownloadJobRow> jobs =
          <String, VideoDownloadJobRow>{
            for (final VideoDownloadJobRow job
                in await database.getVideoDownloadJobs())
              job.torrentHash!: job,
          };
      expect(jobs, hasLength(2));
      final VideoDownloadJobRow video = jobs[videoHash]!;
      expect(video.mediaKind, 'tv');
      expect(video.subtitlePolicy, 'bestEffort');
      expect(video.externalId, '7');
      expect(video.backendKind, 'embedded');
      final VideoDownloadJobRow audiobook = jobs[audiobookHash]!;
      expect(audiobook.mediaKind, 'audiobook');
      expect(audiobook.organizationPolicy, 'discovery-audiobook');
      expect(audiobook.subtitlePolicy, 'none');
    },
  );
}

/// 到达 [point] 时抛 [StateError]（模拟进程在该处崩溃）。
final class _CrashAt implements MigrationFaultInjector {
  _CrashAt(this.point);

  final MigrationFaultPoint point;

  @override
  void reached(MigrationFaultPoint reached, String stepId, {String? label}) {
    if (reached == point) throw StateError('crash at ${point.name}');
  }
}
