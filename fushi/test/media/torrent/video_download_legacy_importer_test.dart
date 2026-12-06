import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/torrent/legacy_download_records.dart';
import 'package:fushi/src/media/torrent/video_download_legacy_importer.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart'
    show pruneResumeFiles;
import 'package:fushi_engine/media/torrent/qb_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/qbittorrent_client.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_retention.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show VideoDownloadEnqueueRequest, loadEmbeddedTorrentResumeIds;
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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
  int? targetSourceId;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('fushi-legacy-v78-');
    database = FushiDatabase.forTesting(NativeDatabase.memory());
    issues = <LegacyImportIssue>[];
    targetSourceId = null;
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

  /// 后端上这颗旧计划的种子（hash 大小写与旧记录不同也认）。
  LegacyBackendTorrent seededTorrent(LegacyDownloadPlan value) =>
      LegacyBackendTorrent(
        hash: value.id.toUpperCase(),
        name: value.torrentTitle,
        savePath: r'Z:\downloads\Example Show',
      );

  /// 外接后端：快照按分类给出 [torrents]。
  LegacyDownloadBackend qbBackend(LegacyBackendTorrentLister listTorrents) =>
      LegacyExternalDownloadBackend(
        config: _qbConfig,
        identity: _qbIdentity,
        snapshotCategories: listTorrents,
      );

  LegacyBackendTorrentLister snapshot(List<LegacyBackendTorrent> torrents) =>
      (Set<String> categories) async => <String, List<LegacyBackendTorrent>>{
        for (final String category in categories) category: torrents,
      };

  Future<int> insertVideoSource() => database.insertMediaSource(
    MediaSourcesCompanion.insert(
      label: 'Managed videos',
      mediaKind: 'video',
      rootPath: p.join(root.path, 'videos'),
      createdAt: 1,
    ),
  );

  /// app 宿主步骤执行器（D2-app / M2b 仍是占位），只跑本步骤。
  Future<HostStepReport> runStep(
    LegacyDownloadBackend backend, {
    MigrationFaultInjector? faults,
    Duration externalSnapshotTimeout = kLegacyExternalSnapshotTimeout,
    Future<List<int>> Function(File file)? readLegacyFile,
  }) => HostStepRunner(
    db: database,
    side: HostStepSide.app,
    faults: faults,
    steps: <HostStep>[
      const PendingHostStep(V183HostStepId.d2LayoutApp),
      const PendingHostStep(V183HostStepId.m2LnreaderImport),
      VideoDownloadLegacyImportStep(
        baseDirectory: root,
        resolveBackend: () async => backend,
        resolveSubscriptionTargetSourceId: (FushiDatabase _) async =>
            targetSourceId,
        onIssue: issues.add,
        externalSnapshotTimeout: externalSnapshotTimeout,
        now: () => DateTime.fromMillisecondsSinceEpoch(3000),
        readLegacyFile: readLegacyFile,
      ),
    ],
  ).run();

  Future<Map<String, dynamic>> ledgerDetail() async =>
      jsonDecode(
            (await database
                    .customSelect(
                      'SELECT detail_json FROM schema_migration_segments '
                      'WHERE segment_id = ?',
                      variables: <Variable<Object>>[
                        Variable<String>(V183HostStepId.n1LegacyPlansFinal.id),
                      ],
                    )
                    .getSingle())
                .read<String>('detail_json'),
          )
          as Map<String, dynamic>;

  Iterable<LegacyImportIssueKind> issueKinds() =>
      issues.map((LegacyImportIssue issue) => issue.kind);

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
      qbBackend(snapshot(<LegacyBackendTorrent>[seededTorrent(legacy)])),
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
    expect(
      rootRegistry.resolveNullable(job.observedSavePath),
      r'Z:\downloads\Example Show',
    );

    final VideoDownloadJobSubtitleRow subtitle =
        (await database.getVideoDownloadJobSubtitles(job.jobId)).single;
    expect(subtitle.status, VideoDownloadJobSubtitleStatus.staged);
    expect(
      rootRegistry.resolveNullable(subtitle.stagedPath),
      subtitleFile.path,
    );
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
        qbBackend(snapshot(<LegacyBackendTorrent>[seededTorrent(legacy)])),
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

  test('external backend: requires hash and title before binding', () async {
    final LegacyDownloadPlan legacy = plan();
    await writePlan(legacy);
    await runStep(
      qbBackend(
        snapshot(<LegacyBackendTorrent>[
          LegacyBackendTorrent(
            hash: legacy.id,
            name: '${legacy.torrentTitle} mismatch',
            savePath: r'Z:\other',
          ),
        ]),
      ),
    );
    final VideoDownloadJobRow job =
        (await database.getVideoDownloadJobs()).single;

    expect(job.lifecycle, VideoDownloadJobLifecycle.needsAttention);
    expect(job.backendKind, 'legacy');
    expect(job.fingerprint, startsWith('legacy-unbound:'));
    expect(job.lastError, contains('hash, title, and category'));
    expect(issueKinds(), <LegacyImportIssueKind>[
      LegacyImportIssueKind.backendUnconfirmed,
    ]);
  });

  test('external backend: one snapshot per category for all plans, no matter '
      'how many plans there are', () async {
    final List<LegacyDownloadPlan> plans = <LegacyDownloadPlan>[
      for (int index = 0; index < 5; index++)
        LegacyDownloadPlan(
          id: index.toRadixString(16).padLeft(40, 'a'),
          createdAtMs: 1,
          seriesTitle: 'Show $index',
          torrentTitle: '[G] Show $index',
          magnet: '',
          qbCategory: index.isEven ? 'even' : 'odd',
        ),
    ];
    for (final LegacyDownloadPlan value in plans) {
      await writePlan(value);
    }
    final List<Set<String>> calls = <Set<String>>[];
    await runStep(
      qbBackend((Set<String> categories) async {
        calls.add(categories);
        return <String, List<LegacyBackendTorrent>>{
          for (final String category in categories)
            category: <LegacyBackendTorrent>[
              for (final LegacyDownloadPlan value in plans)
                if (value.qbCategory == category) seededTorrent(value),
            ],
        };
      }),
    );

    expect(calls, <Set<String>>[
      <String>{'even', 'odd'},
    ]);
    expect(
      (await database.getVideoDownloadJobs()).map(
        (VideoDownloadJobRow job) => job.backendKind,
      ),
      everyElement('qbittorrent'),
    );
    expect(issues, isEmpty);
  });

  test('external backend unreachable: every plan is kept, actionable, and the '
      'issue says why (type + redacted message)', () async {
    final LegacyDownloadPlan legacy = plan();
    await writePlan(legacy);
    await runStep(
      qbBackend(
        (Set<String> _) async => throw const HttpException(
          'login failed for http://admin:hunter2@qb.local/api?password=hunter2',
        ),
      ),
    );
    final VideoDownloadJobRow job =
        (await database.getVideoDownloadJobs()).single;
    expect(job.lifecycle, VideoDownloadJobLifecycle.needsAttention);
    expect(job.backendKind, 'legacy');
    expect(job.lastError, contains('unreachable'));
    expect(await ledgerKind(), 'host');
    final LegacyImportIssue issue = issues.single;
    expect(issue.kind, LegacyImportIssueKind.backendUnreachable);
    expect(issue.message, contains('HttpException'));
    expect(issue.message, contains('login failed'));
    expect(issue.message, isNot(contains('hunter2')));
  });

  test(
    'a real qBittorrent backend that cannot be reached is reported as '
    'unreachable with its reason, not as "connected but no such torrent"',
    () async {
      final LegacyDownloadPlan legacy = plan();
      await writePlan(legacy);
      await runStep(
        qbBackend(
          legacyBackendTorrentLister(
            () => QbTorrentBackend(
              QBittorrentClient(
                baseUrl: _qbConfig.baseUrl,
                username: 'admin',
                password: 'hunter2',
                client: MockClient(
                  (http.Request _) async =>
                      throw http.ClientException('connection refused'),
                ),
              ),
            ),
          ),
        ),
      );
      final VideoDownloadJobRow job =
          (await database.getVideoDownloadJobs()).single;
      expect(job.lifecycle, VideoDownloadJobLifecycle.needsAttention);
      expect(job.lastError, contains('unreachable'));
      final LegacyImportIssue issue = issues.single;
      expect(issue.kind, LegacyImportIssueKind.backendUnreachable);
      expect(issue.message, contains('TorrentBackendUnreachable'));
      expect(issue.message, contains('connection refused'));
      expect(issue.message, isNot(contains('hunter2')));
    },
  );

  test(
    'a real qBittorrent backend that answers with an empty list is '
    '"connected but no such torrent" (unconfirmed), not unreachable',
    () async {
      await writePlan(plan());
      await runStep(
        qbBackend(
          legacyBackendTorrentLister(
            () => QbTorrentBackend(
              QBittorrentClient(
                baseUrl: _qbConfig.baseUrl,
                username: 'admin',
                password: 'secret',
                client: MockClient((http.Request request) async {
                  if (request.url.path == '/api/v2/auth/login') {
                    return http.Response(
                      'Ok.',
                      200,
                      headers: <String, String>{
                        'set-cookie': 'SID=abc; path=/',
                      },
                    );
                  }
                  return http.Response('[]', 200);
                }),
              ),
            ),
          ),
        ),
      );
      expect(issueKinds(), <LegacyImportIssueKind>[
        LegacyImportIssueKind.backendUnconfirmed,
      ]);
    },
  );

  test(
    'a programming error while listing the external backend is not '
    'mistaken for "unreachable": it propagates and the step stays undone',
    () async {
      final LegacyDownloadPlan legacy = plan();
      final File source = await writePlan(legacy);
      await expectLater(
        runStep(
          qbBackend((Set<String> _) async => throw StateError('lister bug')),
        ),
        throwsStateError,
      );
      expect(await ledgerKind(), isNull);
      expect(await database.getVideoDownloadJobs(), isEmpty);
      expect(source.existsSync(), isTrue);
      expect(issues, isEmpty);

      await runStep(
        qbBackend(snapshot(<LegacyBackendTorrent>[seededTorrent(legacy)])),
      );
      expect(
        (await database.getVideoDownloadJobs()).single.backendKind,
        'qbittorrent',
      );
    },
  );

  test('external backend that never answers is capped by the snapshot timeout '
      'instead of holding startup', () async {
    await writePlan(plan());
    final Completer<Map<String, List<LegacyBackendTorrent>>> never =
        Completer<Map<String, List<LegacyBackendTorrent>>>();
    await runStep(
      qbBackend((Set<String> _) => never.future),
      externalSnapshotTimeout: const Duration(milliseconds: 50),
    );
    expect(
      (await database.getVideoDownloadJobs()).single.lifecycle,
      VideoDownloadJobLifecycle.needsAttention,
    );
    expect(issues.single.kind, LegacyImportIssueKind.backendUnreachable);
    expect(issues.single.message, contains('TimeoutException'));
  });

  test('missing legacy collection is nulled and made actionable', () async {
    final LegacyDownloadPlan legacy = plan(collectionId: 999);
    await writePlan(legacy);
    await runStep(
      qbBackend(snapshot(<LegacyBackendTorrent>[seededTorrent(legacy)])),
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
      expect(
        pruneResumeFiles(
          resumeDir: resumeDir.path,
          retention: TorrentRetention.of(keepIds),
        ),
        0,
      );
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

  test('the step aborts startup on failure (default policy): no consumer can '
      'retry it in place, the next launch redoes it whole', () {
    final VideoDownloadLegacyImportStep step = VideoDownloadLegacyImportStep(
      baseDirectory: root,
      resolveBackend: () async => const LegacyUnavailableDownloadBackend(),
      resolveSubscriptionTargetSourceId: (FushiDatabase _) async => null,
    );
    expect(step.failurePolicy, HostStepFailurePolicy.abortStartup);
  });

  test('a plan that cannot be read on the first launch (IO, e.g. a scanner '
      'holding it) is not mistaken for a corrupt one: the step stays undone, '
      'and the next launch imports it into the job table', () async {
    final LegacyDownloadPlan legacy = plan();
    final File source = await writePlan(legacy);
    await expectLater(
      runStep(
        const LegacyEmbeddedDownloadBackend(config: QbConnectionConfig()),
        readLegacyFile: (File file) async => throw FileSystemException(
          'The process cannot access the file',
          file.path,
          const OSError('sharing violation', 32),
        ),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(await ledgerKind(), isNull);
    expect(await database.getVideoDownloadJobs(), isEmpty);
    expect(source.existsSync(), isTrue);
    expect(await pendingLegacyPlanTorrentIds(root), <String>{legacy.id});

    final HostStepReport second = await runStep(
      const LegacyEmbeddedDownloadBackend(config: QbConnectionConfig()),
    );
    expect(second.applied, <V183HostStepId>[V183HostStepId.n1LegacyPlansFinal]);
    final VideoDownloadJobRow job =
        (await database.getVideoDownloadJobs()).single;
    expect(job.jobId, 'legacy-plan:${legacy.id}');
    expect(job.resourceProvider, isNot('legacy-import-report'));
    expect(source.existsSync(), isFalse);
    expect(archived('plans', p.basename(source.path)).existsSync(), isTrue);
    expect(
      File(
        p.join(
          root.path,
          'legacy_import_quarantine',
          'plans',
          p.basename(source.path),
        ),
      ).existsSync(),
      isFalse,
    );
  });

  test('a plan whose bytes are not valid UTF-8 (re-saved by an ANSI / Shift-JIS '
      'editor) is corrupt content, not an IO failure: the real file read path '
      'completes the step, quarantines it with a report row, and its torrent '
      'stays protected from resume pruning', () async {
    final LegacyDownloadPlan legacy = plan();
    final Directory plans = Directory(p.join(root.path, 'plans'));
    await plans.create(recursive: true);
    final File source = File(p.join(plans.path, '${legacy.id}.json'));
    // `{"id":"` + Shift-JIS「日本」（0x93 0xFA 0x96 0x7B：0x93 不是合法 UTF-8 起始字节）+ `"}`。
    await source.writeAsBytes(<int>[
      ...utf8.encode('{"id":"'),
      0x93,
      0xFA,
      0x96,
      0x7B,
      ...utf8.encode('"}'),
    ]);
    // 先证明这正是 dart:io readAsString 会包成 FileSystemException 的那种文件。
    await expectLater(
      source.readAsString(),
      throwsA(isA<FileSystemException>()),
    );

    final HostStepReport report = await runStep(
      const LegacyEmbeddedDownloadBackend(config: QbConnectionConfig()),
    );

    expect(report.applied, <V183HostStepId>[V183HostStepId.n1LegacyPlansFinal]);
    expect(await ledgerKind(), 'host');
    expect(source.existsSync(), isFalse);
    expect(
      File(
        p.join(
          root.path,
          'legacy_import_quarantine',
          'plans',
          '${legacy.id}.json',
        ),
      ).existsSync(),
      isTrue,
    );
    final VideoDownloadJobRow reportRow =
        (await database.getVideoDownloadJobs()).single;
    expect(reportRow.resourceProvider, 'legacy-import-report');
    expect(reportRow.lifecycle, VideoDownloadJobLifecycle.needsAttention);
    expect(issueKinds(), contains(LegacyImportIssueKind.corruptFile));
    expect(await pendingLegacyPlanTorrentIds(root), <String>{
      legacy.id.toLowerCase(),
    });
  });

  test('pendingLegacyPlanTorrentIds keeps unreadable, corrupt, and quarantined '
      'plans too (by the v182 file name `<infohash>.json`)', () async {
    final Directory plans = Directory(p.join(root.path, 'plans'));
    await plans.create(recursive: true);
    const String corruptHash = 'CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC';
    await File(
      p.join(plans.path, '$corruptHash.json'),
    ).writeAsString('{not-json');
    // 隔离区里内容坏的计划（撞名时带时间戳后缀）没有任务行认领，种子同样保留。
    final Directory quarantined = Directory(
      p.join(root.path, 'legacy_import_quarantine', 'plans'),
    );
    await quarantined.create(recursive: true);
    const String quarantinedHash = 'DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD';
    await File(
      p.join(quarantined.path, '$quarantinedHash.1700000000000000.json'),
    ).writeAsString('{not-json');
    expect(await pendingLegacyPlanTorrentIds(root), <String>{
      corruptHash.toLowerCase(),
      quarantinedHash.toLowerCase(),
    });
  });

  test(
    'archival follows the committed manifest, not a fresh decode: files '
    'that showed up after the import are left in place and reported',
    () async {
      final LegacyDownloadPlan legacy = plan();
      final File source = await writePlan(legacy);
      final File corrupt = File(p.join(root.path, 'plans', 'broken.json'));
      await corrupt.writeAsString('{not-json');
      await expectLater(
        runStep(
          const LegacyEmbeddedDownloadBackend(config: QbConnectionConfig()),
          faults: _CrashAt(MigrationFaultPoint.hostStepAfterCommit),
        ),
        throwsStateError,
      );
      final Map<String, dynamic> detail = await ledgerDetail();
      expect(detail['archiveFiles'], <String>['plans/${legacy.id}.json']);
      expect(detail['quarantineFiles'], <String>['plans/broken.json']);
      // 提交之后才出现的文件：不在已提交导入的清单里。
      final File straggler = File(p.join(root.path, 'plans', 'late.json'));
      await straggler.writeAsString(jsonEncode(_v182PlanJson(legacy)));
      issues.clear();

      await runStep(const LegacyUnavailableDownloadBackend());

      expect(source.existsSync(), isFalse);
      expect(archived('plans', p.basename(source.path)).existsSync(), isTrue);
      expect(corrupt.existsSync(), isFalse);
      expect(
        File(
          p.join(root.path, 'legacy_import_quarantine', 'plans', 'broken.json'),
        ).existsSync(),
        isTrue,
      );
      expect(straggler.existsSync(), isTrue, reason: '清单外的文件原地不动');
      expect(issueKinds(), <LegacyImportIssueKind>[
        LegacyImportIssueKind.unlistedFile,
      ]);
      expect(
        File(p.join(root.path, 'legacy_import_manifest.json')).existsSync(),
        isTrue,
        reason: '没挪完就留着清单，下次启动接着挪',
      );
    },
  );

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
      expect(
        File(p.join(root.path, 'legacy_import_manifest.json')).existsSync(),
        isFalse,
        reason: '全挪完删清单',
      );
    },
  );

  LegacyDownloadSubscription legacySubscription({
    String? resolution = '1080p',
    int? jimakuEntryId = 99,
  }) => LegacyDownloadSubscription(
    id: 'legacy-subscription-id',
    createdAtMs: 2000,
    anilistId: 84,
    seriesTitle: 'Subscribed Show',
    nyaaQuery: 'Subscribed Show',
    category: '1_2',
    trustedOnly: true,
    releaseGroup: 'Group',
    resolution: resolution,
    jimakuEntryId: jimakuEntryId,
    jimakuEntryName: 'Subscribed Show',
    jimakuLanguage: 'ja',
    startAfterEpisode: 1,
    processedEpisodes: const <int>{2, 4},
    lastCheckedAtMs: 2100,
    lastMatchedAtMs: 2200,
  );

  /// 订阅服务（真实实现）跑一次检查：Nyaa 站给出 [episodes] 这几集的发布。
  Future<List<VideoDownloadEnqueueRequest>> checkOnce(
    List<int> episodes,
  ) async {
    final List<VideoDownloadEnqueueRequest> enqueued =
        <VideoDownloadEnqueueRequest>[];
    final VideoDownloadSubscriptionService service =
        VideoDownloadSubscriptionService(
          database: database,
          resourceRegistry: VideoResourceRegistry(<VideoResourceProvider>[
            _NyaaSite(<VideoResourceCandidate>[
              for (final int episode in episodes) _NyaaRelease(episode),
            ]),
          ]),
          enqueue: (VideoDownloadEnqueueRequest request) async {
            enqueued.add(request);
            final String jobId = 'job-${request.resource.remoteId}';
            await database.upsertVideoDownloadJob(
              VideoDownloadJobsCompanion.insert(
                jobId: jobId,
                resourceProvider: request.resource.providerId,
                selectedResourceId: request.resource.remoteId,
                torrentHash: Value<String?>(request.resource.infoHash),
                mediaKind: 'tv',
                title: request.media.title,
                backendKind: request.backendTarget.kind,
                fingerprint: request.backendTarget.fingerprint,
                targetSourceId: Value<int?>(request.targetSourceId),
                createdAt: 3000,
                updatedAt: 3000,
              ),
            );
            return jobId;
          },
          workerId: 'legacy-import-test',
          now: () => DateTime.fromMillisecondsSinceEpoch(3000),
        );
    addTearDown(service.dispose);
    await service.checkNow();
    return enqueued;
  }

  test(
    'a legacy subscription is merged into the subscription service and '
    'actually runs: new episodes after the old anchor are enqueued',
    () async {
      targetSourceId = await insertVideoSource();
      await writeSubscription(legacySubscription());
      final File corrupt = File(p.join(root.path, 'subscriptions', 'bad.json'));
      await corrupt.writeAsString('{not-json');

      final HostStepReport report = await runStep(
        qbBackend(snapshot(const <LegacyBackendTorrent>[])),
      );

      expect(report.applied, <V183HostStepId>[
        V183HostStepId.n1LegacyPlansFinal,
      ]);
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
      final VideoDownloadJobRow reportRow =
          (await database.getVideoDownloadJobs()).single;
      expect(reportRow.resourceProvider, 'legacy-import-report');
      expect(reportRow.lifecycle, VideoDownloadJobLifecycle.needsAttention);

      final VideoDownloadSubscriptionRow row =
          (await database.getVideoDownloadSubscriptions()).single;
      expect(videoDownloadSubscriptionConfigIssue(row), isNull);
      expect(row.enabled, isTrue);
      expect(row.lastError, isNull);
      expect(row.organizationPolicy, 'library');
      expect(row.targetSourceId, targetSourceId);
      expect(row.backendKind, _qbIdentity.kind);
      expect(row.fingerprint, _qbIdentity.fingerprint);
      expect(row.category, _qbConfig.category);
      expect(row.startAfterEpisode, 2, reason: '旧版「第 1 集之后」= 新版「从第 2 集起」');
      expect(row.subtitlePolicy, 'bestEffort');
      expect(row.nextCheckAt, 3000);
      final Map<String, dynamic> filters =
          jsonDecode(row.filterJson) as Map<String, dynamic>;
      expect(filters, <String, Object>{
        'strict': true,
        'releaseGroup': 'Group',
        'resolution': '1080p',
        'trustedOnly': true,
        'category': '1_2',
      });
      expect(
        (await database.getVideoDownloadSubscriptionItems(
          row.subscriptionId,
        )).map((VideoDownloadSubscriptionItemRow item) => item.logicalItemKey),
        <String>['S01E02', 'S01E04'],
      );

      // 订阅服务真的检查一次：第 1 集在起点之前、第 2 / 4 集已处理，只派第 3 / 5 集。
      final List<VideoDownloadEnqueueRequest> enqueued = await checkOnce(<int>[
        1,
        2,
        3,
        4,
        5,
      ]);
      expect(
        enqueued.map((VideoDownloadEnqueueRequest r) => r.resource.remoteId),
        unorderedEquals(<String>['ep-3', 'ep-5']),
      );
      expect(
        enqueued.every(
          (VideoDownloadEnqueueRequest r) => r.targetSourceId == targetSourceId,
        ),
        isTrue,
      );
      final VideoDownloadSubscriptionRow after = (await database
          .getVideoDownloadSubscription(row.subscriptionId))!;
      expect(after.lastError, isNull);
      expect(after.retryCount, 0);

      // 旧订阅钉的 Jimaku 条目 + 语言原样成为新订阅的钉选，派生的每一集都带上它
      // （拍板台 design-b3-n1-jimaku-pin）；不再记成「带不过来」。
      final VideoDownloadSubtitlePin pin = VideoDownloadSubtitlePin(
        provider: VideoSubtitlePinProvider.jimaku,
        entryId: '99',
        language: 'ja',
      );
      expect(after.subtitlePin, pin);
      expect(
        enqueued.map((VideoDownloadEnqueueRequest r) => r.subtitlePin),
        everyElement(pin),
      );
      expect((await ledgerDetail())['droppedJimakuPins'], 0);
      expect(
        issueKinds(),
        isNot(contains(LegacyImportIssueKind.subtitlePinDropped)),
      );
    },
  );

  test(
    "old 'any resolution' cannot be expressed as a strict Nyaa rule: the "
    'subscription is imported disabled with the service\'s own reason',
    () async {
      targetSourceId = await insertVideoSource();
      await writeSubscription(
        legacySubscription(resolution: null, jimakuEntryId: null),
      );

      await runStep(qbBackend(snapshot(const <LegacyBackendTorrent>[])));
      final VideoDownloadSubscriptionRow row =
          (await database.getVideoDownloadSubscriptions()).single;

      expect(row.enabled, isFalse);
      expect(row.nextCheckAt, isNull);
      expect(
        row.lastError,
        VideoDownloadSubscriptionConfigIssue.nyaaRulesIncomplete.message,
      );
      expect(
        videoDownloadSubscriptionConfigIssue(row),
        VideoDownloadSubscriptionConfigIssue.nyaaRulesIncomplete,
      );
      expect(row.subtitlePolicy, 'none');
      expect(issueKinds(), <LegacyImportIssueKind>[
        LegacyImportIssueKind.subscriptionDisabled,
      ]);
      // 停用的订阅不被检查。
      expect(await checkOnce(<int>[3]), isEmpty);
      expect((await ledgerDetail())['disabledSubscriptions'], 1);
    },
  );

  test('without a usable backend a subscription stays visible but disabled, '
      'with the reason the subscription service would report', () async {
    targetSourceId = await insertVideoSource();
    await writeSubscription(legacySubscription(jimakuEntryId: null));

    await runStep(const LegacyUnavailableDownloadBackend());
    final VideoDownloadSubscriptionRow row =
        (await database.getVideoDownloadSubscriptions()).single;

    expect(row.enabled, isFalse);
    expect(row.backendKind, 'legacy');
    expect(
      row.lastError,
      VideoDownloadSubscriptionConfigIssue.backendBindingIncomplete.message,
    );
  });

  test('without a managed video source a subscription is disabled with the '
      'target-source reason', () async {
    await writeSubscription(legacySubscription(jimakuEntryId: null));

    await runStep(qbBackend(snapshot(const <LegacyBackendTorrent>[])));
    final VideoDownloadSubscriptionRow row =
        (await database.getVideoDownloadSubscriptions()).single;

    expect(row.enabled, isFalse);
    expect(
      row.lastError,
      VideoDownloadSubscriptionConfigIssue.targetSourceUnavailable.message,
    );
  });

  test(
    'legacy-organization rows left by the v182 importer are converted in '
    'place (kept disabled) so the subscription service can run them',
    () async {
      targetSourceId = await insertVideoSource();
      // v182 导入器写的形状：organizationPolicy = legacy、停用、后端没绑、旧版字段原样
      // 进 filterJson、起点是旧语义。JSON 早已归档，本步骤看不到文件。
      await database.upsertVideoDownloadSubscription(
        VideoDownloadSubscriptionsCompanion.insert(
          subscriptionId: 'legacy-sub:old',
          resourceProvider: 'nyaa',
          metadataProvider: const Value<String?>('anilist'),
          externalId: const Value<String?>('84'),
          mediaKind: 'tv',
          discoveryCategory: const Value<String?>('anime'),
          title: 'Subscribed Show',
          searchQuery: 'Subscribed Show',
          filterJson: Value<String>(
            jsonEncode(<String, Object?>{
              'strict': true,
              'releaseGroup': 'Group',
              'resolution': '1080p',
              'trustedOnly': true,
              'nyaaCategory': '1_0',
              'jimakuEntryId': 99,
              'jimakuEntryName': 'Subscribed Show',
              'jimakuLanguage': 'ja',
            }),
          ),
          mode: const Value<String>('ongoing'),
          startAfterEpisode: const Value<int?>(1),
          backendKind: 'legacy',
          fingerprint: 'legacy-unbound:x',
          organizationPolicy: const Value<String>('legacy'),
          subtitlePolicy: const Value<String>('required'),
          enabled: const Value<bool>(false),
          lastError: const Value<String?>(
            'needsAttention: legacy subscription backend is unbound',
          ),
          createdAt: 10,
          updatedAt: 10,
        ),
      );

      final HostStepReport report = await runStep(
        qbBackend(snapshot(const <LegacyBackendTorrent>[])),
      );
      expect(report.applied, <V183HostStepId>[
        V183HostStepId.n1LegacyPlansFinal,
      ]);

      final VideoDownloadSubscriptionRow row = (await database
          .getVideoDownloadSubscription('legacy-sub:old'))!;
      expect(row.organizationPolicy, 'library');
      expect(row.enabled, isFalse, reason: '旧导入器一律导成停用，用户原意无从知道');
      expect(row.lastError, isNull);
      expect(videoDownloadSubscriptionConfigIssue(row), isNull);
      expect(row.backendKind, _qbIdentity.kind);
      expect(row.targetSourceId, targetSourceId);
      expect(row.startAfterEpisode, 2);
      expect(row.subtitlePolicy, 'bestEffort');
      expect(jsonDecode(row.filterJson), <String, Object>{
        'strict': true,
        'releaseGroup': 'Group',
        'resolution': '1080p',
        'trustedOnly': true,
      }, reason: '`1_0`（整个动画大类）是搜索范围，不是候选的精确分类');
      final Map<String, dynamic> detail = await ledgerDetail();
      expect(detail['convertedLegacySubscriptionRows'], 1);
      expect(detail['droppedJimakuPins'], 0);
      expect(
        row.subtitlePin,
        VideoDownloadSubtitlePin(
          provider: VideoSubtitlePinProvider.jimaku,
          entryId: '99',
          language: 'ja',
        ),
        reason: 'filterJson 里的旧钉选并进 v185 的钉选列',
      );

      // 用户在面板里启用后，订阅服务能跑。
      await database.updateVideoDownloadSubscription(
        'legacy-sub:old',
        const VideoDownloadSubscriptionsCompanion(
          enabled: Value<bool>(true),
          nextCheckAt: Value<int?>(3000),
        ),
      );
      expect(
        (await checkOnce(<int>[
          3,
        ])).map((VideoDownloadEnqueueRequest r) => r.resource.remoteId),
        <String>['ep-3'],
      );
    },
  );

  test('no legacy data at all: the step completes without minting an '
      'installation id', () async {
    await runStep(
      const LegacyEmbeddedDownloadBackend(config: QbConnectionConfig()),
    );
    expect(await ledgerKind(), 'host');
    expect(
      await database.getPref(kVideoDownloadEmbeddedInstallationIdPrefKey),
      isNull,
    );
  });

  // 设计 batch3 §3.11 说 Jimaku 意图已映射进任务表——实际只有**已下好**的字幕（暂存行，
  // 条目 id 在 selectedSubtitleId 里）带得过来；`pending` 计划钉的条目，在旧计划这条路上没有「钉选
  // 条目」可生效（legacy 整理形态的字幕阶段只装暂存行、不搜），如实记进账本 droppedJimakuPins 与
  // issue，原 JSON 留在 legacy_import_archive/。非视频内容种类照常映射。用 v182 真实落盘的
  // 原样 JSON（含旧版才有的 `subtitleAlignPending` 等字段）钉住。
  test('v182 raw plan JSON: pending Jimaku pin is dropped and counted in the '
      'ledger; non-video kind is mapped', () async {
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

    final Map<String, VideoDownloadJobRow> jobs = <String, VideoDownloadJobRow>{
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
    expect(
      await database.getVideoDownloadJobSubtitles(video.jobId),
      isEmpty,
      reason: '没有暂存件的钉选不伪造成一条永远装不上的字幕行',
    );
    expect((await ledgerDetail())['droppedJimakuPins'], 1);
    expect(
      issues
          .where(
            (LegacyImportIssue issue) =>
                issue.kind == LegacyImportIssueKind.subtitlePinDropped,
          )
          .single
          .fileName,
      '$videoHash.json',
    );
    final VideoDownloadJobRow audiobook = jobs[audiobookHash]!;
    expect(audiobook.mediaKind, 'audiobook');
    expect(audiobook.organizationPolicy, 'discovery-audiobook');
    expect(audiobook.subtitlePolicy, 'none');
  });

  // 集成方定（PR 正文「集成方替用户定的」）：v182 的 `subtitleAlignPending`（只有「这一轮
  // 产出的暂存字幕」才在下完那一轮对轴；更老的计划缺字段 = false = 不对轴）不导入。导入后
  // 暂存字幕一律交给管线的同一条规则：装了对齐器（用户开了「按参考轨对轴」）就对轴再落盘，
  // 没装就原样落盘（`_installLegacyStagedSubtitles` → `_sidecarBytes`，管线测试
  // 「legacy staged subtitles are aligned before they land beside the video」钉住）。
  // 所以 false / true / 缺字段三种旧计划导出来的暂存行完全相同。
  test('subtitleAlignPending false, true, and absent import the same staged '
      'subtitle row (alignment follows the current aligner setting)', () async {
    final Directory plans = Directory(p.join(root.path, 'plans'));
    await plans.create(recursive: true);
    final File staged = File(p.join(root.path, 'subs', 'ep01.ja.srt'));
    await staged.parent.create(recursive: true);
    await staged.writeAsString('1\n00:00:01,000 --> 00:00:02,000\nx\n');
    final Map<String, Object?> variants = <String, Object?>{
      'a' * 40: false,
      'b' * 40: true,
      'c' * 40: null,
    };
    for (final MapEntry<String, Object?> variant in variants.entries) {
      await File(p.join(plans.path, '${variant.key}.json')).writeAsString(
        jsonEncode(<String, Object?>{
          'id': variant.key,
          'createdAtMs': 10,
          'seriesTitle': 'Show',
          'torrentTitle': '[G] Show - 01',
          'magnet': 'magnet:?xt=urn:btih:${variant.key}',
          'qbCategory': 'fushi',
          'subtitles': <Object?>[
            <String, Object?>{
              'episode': 1,
              'fileName': 'ep01.ja.srt',
              'stagedPath': staged.path,
              'language': 'ja',
            },
          ],
          'status': 'downloading',
          'subtitleStatus': 'resolved',
          if (variant.value != null) 'subtitleAlignPending': variant.value,
        }),
      );
    }

    await runStep(
      const LegacyEmbeddedDownloadBackend(config: QbConnectionConfig()),
    );

    final List<VideoDownloadJobRow> jobs = await database
        .getVideoDownloadJobs();
    expect(jobs, hasLength(3));
    final Set<String> shapes = <String>{};
    for (final VideoDownloadJobRow job in jobs) {
      expect(job.subtitlePolicy, 'bestEffort');
      final VideoDownloadJobSubtitleRow row =
          (await database.getVideoDownloadJobSubtitles(job.jobId)).single;
      shapes.add(
        '${job.subtitlePolicy}|${row.status}|'
        '${rootRegistry.resolveNullable(row.stagedPath)}|'
        '${row.originalFileName}|${row.language}|${row.episode}',
      );
    }
    expect(shapes, hasLength(1));
    expect(
      shapes.single,
      'bestEffort|${VideoDownloadJobSubtitleStatus.staged}|${staged.path}|'
      'ep01.ja.srt|ja|1',
    );
  });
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

/// 用户的 Nyaa 站（订阅行存的是旧写法 `nyaa`，注册表解析到它）。
final class _NyaaSite implements VideoResourceProvider {
  _NyaaSite(this.candidates);

  final List<VideoResourceCandidate> candidates;

  @override
  String get id => 'nyaa:site';

  @override
  Set<VideoDiscoveryCategory> get categories =>
      const <VideoDiscoveryCategory>{};

  @override
  int get priority => 10;

  @override
  Future<ProviderBatchResult<VideoResourceCandidate>> search(
    VideoResourceSearchRequest request,
  ) async => request.page <= 1
      ? ProviderBatchResult<VideoResourceCandidate>.success(candidates)
      : ProviderBatchResult<VideoResourceCandidate>.success(
          const <VideoResourceCandidate>[],
        );

  @override
  Future<TorrentAddPayload> resolve(VideoResourceCandidate candidate) async =>
      TorrentMagnetPayload(
        magnetUri: 'magnet:?xt=urn:btih:${candidate.infoHash}',
        torrentId: candidate.infoHash,
      );

  @override
  void close() {}
}

/// 「Group」组 1080p 受信任的一集（与旧订阅规则相符）。
final class _NyaaRelease extends VideoResourceCandidate {
  _NyaaRelease(int episode)
    : super(
        providerId: 'nyaa',
        providerInstanceId: 'site',
        remoteId: 'ep-$episode',
        title:
            '[Group] Subscribed Show - ${episode.toString().padLeft(2, '0')} [1080p]',
        providerPriority: 10,
        infoHash: episode.toRadixString(16).padLeft(40, 'c'),
        seeders: 10,
        category: '1_2',
        resolution: '1080p',
        releaseGroup: 'Group',
        trusted: true,
      );
}
