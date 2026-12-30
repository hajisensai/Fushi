import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/media/video/subtitle/video_subtitle_policy.dart';
import 'package:fushi_engine/media/video/library/video_download_job_records.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart'
    show DiscoveryImportOutcome;
import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/torrent/download_relocate_service.dart';
import 'package:fushi_engine/storage/download_save_root.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_metainfo.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/media/video/acquisition/host_video_acquisition_assembly.dart'
    show enqueueVideoAcquisitionPicks;
import 'package:fushi_engine/media/video/acquisition/video_acquisition_models.dart'
    show VideoAcquisitionDownloadSubmission;
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/metadata/download_confirmed_identity.dart'
    show
        downloadJobWorks,
        videoDownloadJobConfirmedLookup,
        videoDownloadJobConfirmedLookups;
import 'package:fushi_engine/media/video/download/release_payload.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/library/video_download_path_mapping.dart';
import 'package:fushi_engine/media/video/download/video_download_organization.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subtitle_language.dart';
import 'package:fushi_engine/media/video/discovery/video_media_reference_codec.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_registry.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_resolver.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_transport.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/subtitle/embedded_reference_subtitle_sync.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_alignment_backup.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi_engine/media/video/video_content_fingerprint.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart';
import 'package:fushi_engine/updates/notice_sync_identity.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:fushi_engine/updates/update_feed_port.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../bluray_fixture.dart';
import '../../../../../packages/fushi_engine/test/support/pipeline_test_hooks.dart';
import '../../../helpers/real_until.dart';

const String _torrentHash = '0123456789abcdef0123456789abcdef01234567';

/// 发现身份快照里的 MAL ID 优先于兼容保留的 AniDB ID。
VideoMediaReference _confirmedReference({
  VideoMetadataProviderKind provider = VideoMetadataProviderKind.mal,
  VideoMetadataMediaKind kind = VideoMetadataMediaKind.tv,
}) => VideoMediaReference(
  providerId: 'anilist',
  mediaId: '100',
  mediaKind: kind,
  discoveryCategory: VideoDiscoveryCategory.anime,
  title: 'Show',
  originalTitle: 'ショー',
  aliases: const <String>['Show'],
  year: 2026,
  season: 1,
  anidbId: 42,
  anilistId: 100,
  externalIds: <String, String>{provider.name: '42'},
);
const VideoDownloadBackendIdentity _expectedIdentity =
    VideoDownloadBackendIdentity(
      kind: 'embedded',
      profileId: 'embedded',
      fingerprint: 'installation-fingerprint',
    );
const String _expectedCategory = 'fushi-video';
const VideoDownloadBackendTarget _expectedTarget = VideoDownloadBackendTarget(
  identity: _expectedIdentity,
  category: _expectedCategory,
);

void main() {
  group('运行期间到来的唤醒（BUG-6824）', () {
    test('最后一次查库落空、本轮还没收尾时入队的任务，由补的一轮接着处理', () async {
      final _ClaimHookDatabase database = _ClaimHookDatabase();
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: _FakeTorrentBackend(
              snapshots: <TorrentSnapshot>[
                _downloadingSnapshot(progress: 0.25),
              ],
            ),
            database: database,
          );
      addTearDown(environment.close);
      database.afterClaim = (int call, VideoDownloadJobRow? row) async {
        if (call != 1) return;
        expect(row, isNull, reason: '本轮已查到没有任务');
        await environment.insertJob(
          jobId: 'late',
          stage: VideoDownloadJobStage.download,
        );
        environment.service.wake();
      };

      environment.service.wake();
      await untilReal(
        () => database.claimed.contains('late'),
        what: '间隙里入队的任务被领取（轮询间隔是 1 小时，只能靠唤醒）',
      );
      expect(database.maxConcurrentClaims, 1, reason: '不并行开第二轮');
    });

    test('处理任务的过程中入队的任务同样被领取', () async {
      final _ClaimHookDatabase database = _ClaimHookDatabase();
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: _FakeTorrentBackend(
              snapshots: <TorrentSnapshot>[
                _downloadingSnapshot(progress: 0.25),
              ],
            ),
            database: database,
          );
      addTearDown(environment.close);
      for (int i = 0; i < 8; i++) {
        await environment.insertJob(
          jobId: 'job-$i',
          stage: VideoDownloadJobStage.download,
          torrentHash: '$i' * 40,
        );
      }
      database.afterClaim = (int call, VideoDownloadJobRow? row) async {
        if (call != 8) return;
        expect(row, isNotNull);
        await environment.insertJob(
          jobId: 'late',
          stage: VideoDownloadJobStage.download,
        );
        environment.service.wake();
      };

      environment.service.wake();
      await untilReal(
        () => database.claimed.contains('late'),
        what: '第 8 条处理中入队的任务被领取',
      );
      expect(database.maxConcurrentClaims, 1);
    });

    test('没有新唤醒就不再多跑；多次唤醒只补一轮', () async {
      final _ClaimHookDatabase database = _ClaimHookDatabase();
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: _FakeTorrentBackend(snapshots: const <TorrentSnapshot>[]),
            database: database,
          );
      addTearDown(environment.close);
      database.afterClaim = (int call, VideoDownloadJobRow? row) async {
        if (call != 1) return;
        for (int i = 0; i < 5; i++) {
          environment.service.wake();
        }
      };

      environment.service.wake();
      await untilReal(() => database.claimCalls >= 2, what: '补的一轮');
      await environment.service.stop();
      expect(database.claimCalls, 2);
    });

    for (final bool dispose in <bool>[false, true]) {
      test('${dispose ? 'dispose' : 'stop'} 之后不补轮，也不再被唤醒', () async {
        final _ClaimHookDatabase database = _ClaimHookDatabase();
        final _PipelineEnvironment environment =
            await _PipelineEnvironment.create(
              backend: _FakeTorrentBackend(
                snapshots: const <TorrentSnapshot>[],
              ),
              database: database,
            );
        addTearDown(environment.close);
        late final Future<void> stopped;
        database.afterClaim = (int call, VideoDownloadJobRow? row) async {
          environment.service.wake();
          stopped = dispose
              ? environment.service.dispose()
              : environment.service.stop();
          environment.service.wake();
        };

        environment.service.wake();
        await untilReal(() => database.claimCalls == 1, what: '第一轮查库');
        await pumpEventQueue();
        await stopped;
        environment.service.wake();
        await pumpEventQueue();
        expect(database.claimCalls, 1);
      });
    }

    test('一轮抛错：错误照常上抛，期间来的唤醒仍补一轮，之后不卡死', () async {
      final _ClaimHookDatabase database = _ClaimHookDatabase();
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: _FakeTorrentBackend(
              snapshots: <TorrentSnapshot>[
                _downloadingSnapshot(progress: 0.25),
              ],
            ),
            database: database,
          );
      addTearDown(environment.close);
      final List<Object> errors = <Object>[];
      database.afterClaim = (int call, VideoDownloadJobRow? row) async {
        if (call != 1) return;
        await environment.insertJob(
          jobId: 'late',
          stage: VideoDownloadJobStage.download,
        );
        environment.service.wake();
        throw StateError('claim failed');
      };

      runZonedGuarded(
        () => environment.service.wake(),
        (Object error, StackTrace _) => errors.add(error),
      );
      await untilReal(
        () => database.claimed.contains('late') && errors.isNotEmpty,
        what: '出错那一轮期间入队的任务被领取，错误上抛',
      );
      expect(errors.single, isA<StateError>());

      await environment.insertJob(
        jobId: 'after',
        stage: VideoDownloadJobStage.download,
        torrentHash: 'a' * 40,
      );
      environment.service.wake();
      await untilReal(
        () => database.claimed.contains('after'),
        what: '出错之后仍能被唤醒',
      );
    });
  });

  group('任务多时不饿死：一轮按起点截止、领到空为止', () {
    const Duration poll = Duration(seconds: 5);

    /// [count] 条在下任务的环境；每次查库让时钟走 [step]，一轮久过 [poll] 时处理过的
    /// 任务就在本轮之内又到期。
    Future<
      ({
        _ClaimHookDatabase database,
        _PipelineEnvironment environment,
        _FakeTorrentBackend backend,
        Completer<void> roundEnded,
      })
    >
    crowded(
      int count, {
      Duration step = const Duration(seconds: 1),
      Duration listing = Duration.zero,
      Future<void> Function(int call)? onClaim,
    }) async {
      final _ClaimHookDatabase database = _ClaimHookDatabase();
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[
          for (int i = 0; i < count; i++) _downloadingSnapshotOf(_crowdHash(i)),
        ],
      );
      DateTime clock = DateTime.now().add(const Duration(minutes: 1));
      backend.whileListing = () => clock = clock.add(listing);
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: backend,
            database: database,
            pollInterval: poll,
            now: () => clock,
          );
      addTearDown(environment.close);
      for (int i = 0; i < count; i++) {
        await environment.insertJob(
          jobId: _crowdJob(i),
          stage: VideoDownloadJobStage.download,
          torrentHash: _crowdHash(i),
        );
      }
      final Completer<void> roundEnded = Completer<void>();
      database.afterClaim = (int call, VideoDownloadJobRow? row) async {
        clock = clock.add(step);
        if (row == null && !roundEnded.isCompleted) roundEnded.complete();
        await onClaim?.call(call);
      };
      return (
        database: database,
        environment: environment,
        backend: backend,
        roundEnded: roundEnded,
      );
    }

    test('12 条在下的任务加 1 条新任务：新任务轮得到', () async {
      late final _PipelineEnvironment environment;
      final env = await crowded(
        13,
        onClaim: (int call) async {
          // 每领一次就来一次唤醒，等价于一轮接一轮地跑。
          environment.service.wake();
          if (call == 60) unawaited(environment.service.stop());
        },
      );
      environment = env.environment;
      environment.service.wake();
      await untilReal(() => env.database.claimCalls >= 60, what: '连续领取 60 次');
      expect(env.database.claimed, contains(_crowdJob(12)));
    });

    test('一次唤醒把到期的每条各处理一次就停，不在本轮里又领处理过的', () async {
      final env = await crowded(20);
      env.environment.service.wake();
      await env.roundEnded.future;
      expect(env.database.claimed, <String>[
        for (int i = 0; i < 20; i++) _crowdJob(i),
      ]);
    });

    test('一轮跑到一半系统时钟被拨回：照样每条一次就停', () async {
      final env = await crowded(12, step: const Duration(minutes: -10));
      env.environment.service.wake();
      await env.roundEnded.future;
      expect(env.database.claimed, <String>[
        for (int i = 0; i < 12; i++) _crowdJob(i),
      ]);
    });

    test('轮中调高优先级的任务下一个就领；轮中重试的任务不必等下一轮', () async {
      late final _PipelineEnvironment environment;
      final env = await crowded(
        12,
        onClaim: (int call) async {
          if (call == 2) {
            await environment.service.setJobPriority(_crowdJob(11), 5);
          }
          if (call == 4) {
            await environment.database.updateVideoDownloadJob(
              _crowdJob(0),
              const VideoDownloadJobsCompanion(
                lifecycle: Value<String>(VideoDownloadJobLifecycle.failed),
                priority: Value<int>(9),
              ),
            );
            await environment.database.retryVideoDownloadJobByUser(
              jobId: _crowdJob(0),
              nowAt: DateTime.now()
                  .add(const Duration(hours: 1))
                  .millisecondsSinceEpoch,
            );
          }
        },
      );
      environment = env.environment;
      environment.service.wake();
      await env.roundEnded.future;
      expect(env.database.claimed.take(5), <String>[
        _crowdJob(0),
        _crowdJob(1),
        _crowdJob(11),
        _crowdJob(2),
        _crowdJob(0),
      ]);
    });

    test('stop 之后本轮剩下的任务一条都不再领', () async {
      late final _PipelineEnvironment environment;
      Future<void>? stopped;
      final env = await crowded(
        20,
        onClaim: (int call) async {
          if (call == 11) stopped = environment.service.stop();
        },
      );
      environment = env.environment;
      environment.service.wake();
      await untilReal(() => stopped != null, what: '第 11 次领取时停止');
      await stopped;
      expect(env.database.claimCalls, 11);
    });

    test('同一轮共用一次种子列表；一轮久过轮询间隔时重新列，不拿旧状态判断', () async {
      final quick = await crowded(12, step: Duration.zero);
      quick.environment.service.wake();
      await quick.roundEnded.future;
      expect(quick.backend.listTorrentsCalls, 1);

      final slow = await crowded(12);
      slow.environment.service.wake();
      await slow.roundEnded.future;
      // 每条 1 秒、间隔 5 秒：第 1、7 条各列一次。
      expect(slow.backend.listTorrentsCalls, 2);
    });

    test('列一次比轮询间隔还久：结果照样分给本轮各任务，不逐条重列', () async {
      final env = await crowded(
        20,
        step: Duration.zero,
        listing: const Duration(seconds: 6),
      );
      env.environment.service.wake();
      await env.roundEnded.future;
      expect(env.database.claimed, hasLength(20));
      expect(env.backend.listTorrentsCalls, 1);
    });
  });

  test('轮询撞上正在跑的一轮就跳过，不为它补轮；空闲时才起一轮', () async {
    final _ClaimHookDatabase database = _ClaimHookDatabase();
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: _FakeTorrentBackend(),
      database: database,
    );
    addTearDown(environment.close);
    late final void Function(Timer timer) tick;
    late final Timer timer;
    database.afterClaim = (int call, VideoDownloadJobRow? row) async {
      if (call != 1) return;
      for (int i = 0; i < 3; i++) {
        tick(timer);
      }
    };
    runZoned(
      environment.service.start,
      zoneSpecification: ZoneSpecification(
        createPeriodicTimer:
            (
              Zone self,
              ZoneDelegate parent,
              Zone zone,
              Duration period,
              void Function(Timer timer) callback,
            ) {
              tick = callback;
              return timer = parent.createPeriodicTimer(zone, period, callback);
            },
      ),
    );
    await untilReal(() => database.claimCalls == 1, what: '启动那一轮');
    await pumpEventQueue(times: 100);
    expect(database.claimCalls, 1);

    tick(timer);
    await untilReal(() => database.claimCalls == 2, what: '空闲时的轮询');
    await pumpEventQueue(times: 100);
    expect(database.claimCalls, 2);
  });

  test('持久化详情不依赖运行中的下载服务或后端', () async {
    final _FakeTorrentBackend backend = _FakeTorrentBackend(
      snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.25)],
    );
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: backend,
    );
    addTearDown(environment.close);
    final String jobId = await environment.service.enqueue(
      environment.enqueueRequest(),
    );
    final VideoDownloadJobRow job = await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) => row.stage == VideoDownloadJobStage.download,
    );

    final VideoDownloadJobDetails details =
        buildPersistedVideoDownloadJobDetails(
          job,
          await environment.database.getVideoDownloadJobFiles(jobId),
        );

    expect(details.backend, isNull);
    expect(details.snapshot.hash, _torrentHash);
    expect(details.snapshot.progress, 0.25);

    await deletePersistedVideoDownloadJob(
      database: environment.database,
      job: job,
      deleteFiles: false,
      pathMappings: const <VideoDownloadPathMapping>[],
      backendTorrent: const VideoDownloadBackendTorrentFate.removed(),
    );
    expect(await environment.database.getVideoDownloadJob(jobId), isNull);
  });

  test(
    'enqueue persists intent and verified hash before backend add side effect',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.25)],
        pauseAdd: true,
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      VideoDownloadJobRow? intentAtAdd;
      backend.beforeAdd = () async {
        intentAtAdd =
            (await environment.database.getVideoDownloadJobs()).single;
      };

      final String jobId = await environment.service.enqueue(
        environment.enqueueRequest(),
      );
      await backend.addEntered.future;

      final VideoDownloadJobRow persisted = intentAtAdd!;
      expect(persisted.jobId, jobId);
      expect(persisted.lifecycle, VideoDownloadJobLifecycle.active);
      expect(persisted.stage, VideoDownloadJobStage.enqueue);
      expect(persisted.resourceProvider, 'nyaa:test-instance');
      expect(persisted.selectedResourceId, 'release-1');
      expect(persisted.torrentHash, _torrentHash);
      expect(persisted.fingerprint, _expectedIdentity.fingerprint);
      expect(persisted.category, _expectedCategory);
      expect(persisted.targetSourceId, environment.sourceId);

      backend.releaseAdd();
      final VideoDownloadJobRow downloading = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.stage == VideoDownloadJobStage.download &&
            row.claimedBy == null,
      );
      expect(downloading.stageProgress, 0.25);
    },
  );

  test(
    'embedded enqueue checkpoints resume before advancing to download',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.25)],
      );
      VideoDownloadJobRow? jobAtCheckpoint;
      late final _PipelineEnvironment environment;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        onBackendTaskAdded: (VideoDownloadJobRow job) async {
          jobAtCheckpoint = await environment.database.getVideoDownloadJob(
            job.jobId,
          );
        },
      );
      addTearDown(environment.close);

      final String jobId = await environment.service.enqueue(
        environment.enqueueRequest(),
      );
      // 屏障：任务到 download 阶段之前检查点回调已经跑过。
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.stage == VideoDownloadJobStage.download,
      );

      expect(jobAtCheckpoint, isNotNull);
      expect(jobAtCheckpoint!.stage, VideoDownloadJobStage.enqueue);
      expect(jobAtCheckpoint!.torrentHash, _torrentHash);
    },
  );

  test(
    'enqueue persists the candidate magnet and skips re-search (BUG-1784)',
    () async {
      const String candidateMagnet =
          'magnet:?xt=urn:btih:$_torrentHash&dn=Show+S01E01'
          '&tr=udp%3A%2F%2Ftracker.example%3A1337%2Fannounce';
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.25)],
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: backend,
            candidateMagnetUri: candidateMagnet,
          );
      addTearDown(environment.close);

      final String jobId = await environment.service.enqueue(
        environment.enqueueRequest(),
      );
      final VideoDownloadJobRow downloading = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.stage == VideoDownloadJobStage.download,
      );

      expect(downloading.magnetUri, candidateMagnet);
      // payload 从任务行磁链物化，物化不回索引器重搜/重解析。
      expect(environment.provider.searchCalls, 0);
      expect(environment.provider.resolveCalls, 0);
      expect(backend.addCalls, 1);
    },
  );

  test('legacy job without magnet recovers offline from its info hash '
      'when re-search misses (BUG-1784)', () async {
    final _FakeTorrentBackend backend = _FakeTorrentBackend(
      snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.25)],
    );
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: backend,
    );
    addTearDown(environment.close);
    // 存量任务行形态：入队时没落磁链。索引器就算会搜空也不影响结果——BUG-1866
    // 起离线磁链是主路径，这条设置只是让「重搜找不回」这个历史前提留在用例里。
    environment.provider.returnEmptySearch = true;

    final String jobId = await environment.service.enqueue(
      environment.enqueueRequest(),
    );
    final VideoDownloadJobRow downloading = await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) => row.stage == VideoDownloadJobStage.download,
    );

    // 离线重建的磁链（info hash + 该索引器固定 tracker）落回任务行。
    expect(downloading.magnetUri, startsWith('magnet:?xt=urn:btih:'));
    expect(downloading.magnetUri, contains(_torrentHash));
    expect(environment.provider.resolveCalls, 0);
    expect(backend.addCalls, 1);
  });

  test('public indexer job resolves offline without touching the network '
      '(BUG-1866)', () async {
    final _FakeTorrentBackend backend = _FakeTorrentBackend(
      snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.25)],
    );
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: backend,
    );
    addTearDown(environment.close);
    // 原始失败路径：存量任务行没磁链，索引器又不可达。旧口径先联网重搜、抛了
    // 才兜底，那一次失败会把一个**还活着**的资源标成
    // `ExternalProviderFailure(kind=notFound)` 推到用户面前。
    environment.provider.failSearch = true;

    final String jobId = await environment.service.enqueue(
      environment.enqueueRequest(),
    );
    final VideoDownloadJobRow downloading = await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) => row.stage == VideoDownloadJobStage.download,
    );

    expect(downloading.magnetUri, contains(_torrentHash));
    expect(downloading.lastError, isNull);
    // 关键不变式：公共索引器的 payload 是任务行数据的纯函数，一次网络都不打。
    // 这条断言塌成 `searchCalls >= 0` 就等于把 BUG-1866 放回来了。
    expect(environment.provider.searchCalls, 0);
    expect(environment.provider.resolveCalls, 0);
    expect(backend.addCalls, 1);
  });

  test(
    'long enqueue renews its lease and cannot be claimed by another worker',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.2)],
        pauseAdd: true,
      );
      // 租约到期是注入时钟上的算术：时钟只在测试显式推进时走，心跳计时器晚到
      // 多久（CI 满载）都跨不过租约边界——断言的是「续期发生了」，不是「调度
      // 够快」。
      const int leaseMs = 90;
      final int startAt = DateTime.now().millisecondsSinceEpoch;
      int clockAt = startAt;
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: backend,
            leaseDuration: const Duration(milliseconds: leaseMs),
            now: () => DateTime.fromMillisecondsSinceEpoch(clockAt),
          );
      addTearDown(environment.close);

      final String jobId = await environment.service.enqueue(
        environment.enqueueRequest(),
      );
      await backend.addEntered.future;
      final VideoDownloadJobRow claimed = (await environment.database
          .getVideoDownloadJob(jobId))!;
      expect(claimed.claimedBy, 'pipeline-test-worker');
      expect(claimed.claimExpiresAt, startAt + leaseMs);

      // 两次推进，第二次越过最初的到期点 startAt + leaseMs：只有心跳把租约
      // 续到新时刻之后，worker 才仍持有它。
      clockAt = startAt + 60;
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) => row.claimExpiresAt == clockAt + leaseMs,
      );
      clockAt = startAt + 120;
      final VideoDownloadJobRow held = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) => row.claimExpiresAt == clockAt + leaseMs,
      );
      expect(held.claimedBy, 'pipeline-test-worker');
      expect(held.claimExpiresAt, greaterThan(startAt + leaseMs));
      final VideoDownloadJobRow? stolen = await environment.database
          .claimNextVideoDownloadJob(
            workerId: 'competing-worker',
            nowAt: clockAt,
            leaseDurationMs: 1000,
          );
      expect(stolen, isNull);

      backend.releaseAdd();
      final VideoDownloadJobRow downloading = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.stage == VideoDownloadJobStage.download &&
            row.claimedBy == null,
      );
      expect(downloading.lifecycle, VideoDownloadJobLifecycle.active);
    },
  );

  test('a failed transition CAS stops a worker that lost its claim', () async {
    final _FakeTorrentBackend backend = _FakeTorrentBackend(pauseAdd: true);
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: backend,
    );
    addTearDown(environment.close);

    final String jobId = await environment.service.enqueue(
      environment.enqueueRequest(),
    );
    await backend.addEntered.future;
    final int now = DateTime.now().millisecondsSinceEpoch;
    await environment.database.updateVideoDownloadJob(
      jobId,
      VideoDownloadJobsCompanion(
        claimedBy: const Value<String?>('competing-worker'),
        claimExpiresAt: Value<int?>(now + 60000),
        updatedAt: Value<int>(now),
      ),
    );
    backend.releaseAdd();
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final VideoDownloadJobRow job = (await environment.database
        .getVideoDownloadJob(jobId))!;
    expect(job.stage, VideoDownloadJobStage.enqueue);
    expect(job.lifecycle, VideoDownloadJobLifecycle.active);
    expect(job.claimedBy, 'competing-worker');
    expect(job.attemptCount, 0);
    expect(job.lastError, isNull);
  });

  for (final ({String label, VideoDownloadBackendIdentity identity}) mismatch
      in <({String label, VideoDownloadBackendIdentity identity})>[
        (
          label: 'fingerprint',
          identity: const VideoDownloadBackendIdentity(
            kind: 'embedded',
            profileId: 'embedded',
            fingerprint: 'different-installation',
          ),
        ),
        (
          label: 'profile',
          identity: const VideoDownloadBackendIdentity(
            kind: 'embedded',
            profileId: 'another-profile',
            fingerprint: 'installation-fingerprint',
          ),
        ),
        (
          label: 'kind',
          identity: const VideoDownloadBackendIdentity(
            kind: 'qbittorrent',
            profileId: 'embedded',
            fingerprint: 'installation-fingerprint',
          ),
        ),
      ]) {
    test(
      'backend ${mismatch.label} mismatch requires attention before enqueue',
      () async {
        final _FakeTorrentBackend backend = _FakeTorrentBackend();
        final _PipelineEnvironment environment =
            await _PipelineEnvironment.create(
              backend: backend,
              backendResolver: (_) async => VideoDownloadBackendBinding(
                backend: backend,
                identity: mismatch.identity,
              ),
            );
        addTearDown(environment.close);

        final String jobId = await environment.service.enqueue(
          environment.enqueueRequest(),
        );
        final VideoDownloadJobRow job = await _waitForJob(
          environment.database,
          jobId,
          (VideoDownloadJobRow row) =>
              row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
        );

        expect(job.stage, VideoDownloadJobStage.enqueue);
        expect(job.lastError, contains('no longer matches this job'));
        expect(backend.prepareCategoryCalls, 0);
        expect(backend.addCalls, 0);
        expect(environment.provider.searchCalls, 0);
      },
    );
  }

  test('改掉配置里的分类不会拦下已有任务，任务用自己那份分类投递', () async {
    // BUG-1879：分类曾被算进后端身份，用户在设置里把分类从 hibiki 改成 fushi
    // （或升级后默认分类漂移）会让全部在途任务当场判失配、卡死 needsAttention，
    // 重试还会再撞同一道门。分类是任务自己的投放位置，不是「这是哪台下载器」。
    const String jobCategory = 'hibiki';
    expect(jobCategory, isNot(_expectedCategory));

    final _FakeTorrentBackend backend = _FakeTorrentBackend(
      snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.1)],
    );
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: backend,
      // 同一台下载器（身份没变），只是用户改了设置里的分类。
      backendResolver: (_) async => VideoDownloadBackendBinding(
        backend: backend,
        identity: _expectedIdentity,
      ),
    );
    addTearDown(environment.close);

    const String jobId = 'category-changed-job';
    await environment.insertJob(
      jobId: jobId,
      stage: VideoDownloadJobStage.enqueue,
      category: jobCategory,
    );

    environment.service.wake();
    final VideoDownloadJobRow job = await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) => row.stage == VideoDownloadJobStage.download,
    );

    expect(job.lifecycle, VideoDownloadJobLifecycle.active);
    expect(job.lastError, isNull);
    // 旧任务照旧投到它自己那个分类里——旧种子本来也还在那儿。
    expect(job.category, jobCategory);
    expect(backend.preparedCategories, contains(jobCategory));
    expect(backend.preparedCategories, isNot(contains(_expectedCategory)));
  });

  test(
    'restart resumes persisted download stage without enqueueing again',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[_completeSnapshot()],
        files: const <TorrentFileEntry>[
          TorrentFileEntry(
            name: 'Show.S01E01.mkv',
            size: 1024,
            progress: 1,
            index: 0,
          ),
        ],
      );
      int bindingCalls = 0;
      late _PipelineEnvironment environment;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        backendResolver: (_) async {
          bindingCalls += 1;
          return VideoDownloadBackendBinding(
            backend: backend,
            identity: bindingCalls == 1
                ? _expectedIdentity
                : const VideoDownloadBackendIdentity(
                    kind: 'embedded',
                    profileId: 'embedded',
                    fingerprint: 'changed-after-download',
                  ),
          );
        },
      );
      addTearDown(environment.close);
      const String jobId = 'resume-download-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
        staleClaim: true,
      );

      environment.service.wake();
      final VideoDownloadJobRow job = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
      );

      expect(job.stage, VideoDownloadJobStage.organize);
      expect(job.attemptCount, 0);
      expect(backend.addCalls, 0, reason: '恢复 download 阶段不得重复 add torrent');
      expect(backend.listTorrentsCalls, 1);
      final List<VideoDownloadJobFileRow> files = await environment.database
          .getVideoDownloadJobFiles(jobId);
      expect(files, hasLength(1));
      expect(files.single.status, VideoDownloadJobFileStatus.downloaded);
      expect(files.single.backendFileIndex, 0);
    },
  );

  test(
    'incomplete download releases poll claim without consuming retry budget',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.4)],
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      const String jobId = 'poll-download-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );

      environment.service.wake();
      final VideoDownloadJobRow job = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.claimedBy == null && row.nextAttemptAt != null,
      );

      expect(job.lifecycle, VideoDownloadJobLifecycle.active);
      expect(job.stage, VideoDownloadJobStage.download);
      expect(job.stageProgress, 0.4);
      expect(job.attemptCount, 0);
      expect(job.lastError, isNull);
      expect(
        job.nextAttemptAt,
        greaterThan(DateTime.now().millisecondsSinceEpoch),
      );
      expect(backend.addCalls, 0);
      expect(backend.listTorrentsCalls, 1);
    },
  );

  test('同一轮 drain 先观察 A、再投递 B：B 不被投递前的旧快照判为缺失', () async {
    const String hashB = 'fedcba9876543210fedcba9876543210fedcba98';
    final List<TorrentSnapshot> live = <TorrentSnapshot>[
      _downloadingSnapshot(progress: 0.4),
    ];
    final _FakeTorrentBackend backend = _FakeTorrentBackend(snapshots: live);
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: backend,
    );
    addTearDown(environment.close);
    backend.beforeAdd = () async {
      live.add(
        const TorrentSnapshot(
          hash: hashB,
          name: 'Show B',
          progress: 0.3,
          phase: TorrentPhase.downloading,
          savePath: '/downloads',
          contentPath: '/downloads/ShowB',
          amountLeft: 100,
        ),
      );
    };
    await environment.insertJob(
      jobId: 'observed-first',
      stage: VideoDownloadJobStage.download,
    );
    await environment.insertJob(
      jobId: 'added-second',
      stage: VideoDownloadJobStage.enqueue,
      torrentHash: hashB,
    );

    environment.service.wake();
    final VideoDownloadJobRow job = await _waitForJob(
      environment.database,
      'added-second',
      (VideoDownloadJobRow row) =>
          row.lastError != null || row.stageProgress == 0.3,
    );

    expect(backend.addCalls, 1);
    expect(job.stage, VideoDownloadJobStage.download);
    expect(job.lastError, isNull);
    expect(job.attemptCount, 0);
    expect(job.stageProgress, 0.3);
  });

  test(
    'legacy job imports original files and copies staged subtitle without moving either',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        files: const <TorrentFileEntry>[
          TorrentFileEntry(
            name: 'Show.S01E01.mkv',
            size: 4,
            progress: 1,
            index: 0,
          ),
        ],
      );
      late _PipelineEnvironment environment;
      late Directory downloadDirectory;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: backend,
          identity: _expectedIdentity,
          pathMappings: <VideoDownloadPathMapping>[
            VideoDownloadPathMapping(
              remoteRoot: '/downloads',
              localRoot: downloadDirectory.path,
            ),
          ],
        ),
      );
      addTearDown(environment.close);
      downloadDirectory = Directory(p.join(environment.root.path, 'legacy'));
      await downloadDirectory.create(recursive: true);
      final File video = File(
        p.join(downloadDirectory.path, 'Show.S01E01.mkv'),
      );
      await video.writeAsBytes(<int>[1, 2, 3, 4]);
      final File staged = File(p.join(environment.root.path, 'episode.zh.srt'));
      await staged.writeAsString('legacy subtitle');
      const String jobId = 'legacy-import-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.organize,
        organizationPolicy: 'legacy',
        observedSavePath: '/downloads',
        subtitlePolicy: VideoDownloadSubtitlePolicy.bestEffort,
        withoutTargetSource: true,
      );
      final int now = DateTime.now().millisecondsSinceEpoch;
      await environment.database.upsertVideoDownloadJobSubtitle(
        VideoDownloadJobSubtitlesCompanion.insert(
          subtitleId: 'legacy-subtitle-1',
          jobId: jobId,
          provider: 'jimaku',
          selectedSubtitleId: const Value<String?>('legacy:episode.zh.srt'),
          language: const Value<String?>('zh'),
          episode: const Value<int?>(1),
          originalFileName: const Value<String?>('episode.zh.srt'),
          stagedPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(staged.path),
          ),
          status: const Value<String>(VideoDownloadJobSubtitleStatus.staged),
          createdAt: now,
          updatedAt: now,
        ),
      );

      environment.service.wake();
      final VideoDownloadJobRow completed = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.completed,
      );

      expect(completed.stage, VideoDownloadJobStage.import);
      expect(backend.renameFileCalls, 0);
      expect(backend.moveStorageCalls, 0);
      final VideoDownloadJobFileRow jobFile =
          (await environment.database.getVideoDownloadJobFiles(jobId)).single;
      expect(
        rootRegistry.resolveNullable(jobFile.finalAbsolutePath),
        video.path,
      );
      expect(jobFile.status, VideoDownloadJobFileStatus.imported);
      final VideoBookRow book =
          (await environment.database.allVideoBooks()).single;
      expect(rootRegistry.resolveNullable(book.videoPath), video.path);
      expect(book.sourceId, isNull, reason: '旧任务保持手动导入的无来源语义');
      final File sidecar = File(
        p.join(downloadDirectory.path, 'Show.S01E01.zh.srt'),
      );
      expect(await sidecar.readAsString(), 'legacy subtitle');
      expect(await staged.exists(), isTrue, reason: '迁移不得消费旧 staging');
      final VideoDownloadJobSubtitleRow subtitle =
          (await environment.database.getVideoDownloadJobSubtitles(
            jobId,
          )).single;
      expect(subtitle.status, VideoDownloadJobSubtitleStatus.placed);
      expect(rootRegistry.resolveNullable(subtitle.stagedPath), staged.path);
      expect(rootRegistry.resolveNullable(subtitle.finalPath), sidecar.path);
    },
  );

  test(
    'legacy reconcile keeps the files it verified before a missing one stops '
    'it',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        files: <TorrentFileEntry>[
          for (int i = 0; i < 3; i++)
            TorrentFileEntry(
              name: 'Show.S01E0${i + 1}.mkv',
              size: 4,
              progress: 1,
              index: i,
            ),
        ],
      );
      late _PipelineEnvironment environment;
      late Directory downloadDirectory;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: backend,
          identity: _expectedIdentity,
          pathMappings: <VideoDownloadPathMapping>[
            VideoDownloadPathMapping(
              remoteRoot: '/downloads',
              localRoot: downloadDirectory.path,
            ),
          ],
        ),
      );
      addTearDown(environment.close);
      downloadDirectory = Directory(p.join(environment.root.path, 'legacy'));
      await downloadDirectory.create(recursive: true);
      final File first = File(
        p.join(downloadDirectory.path, 'Show.S01E01.mkv'),
      );
      await first.writeAsBytes(<int>[1, 2, 3, 4]);
      const String jobId = 'legacy-partial-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.organize,
        organizationPolicy: 'legacy',
        observedSavePath: '/downloads',
        withoutTargetSource: true,
      );
      environment.service.wake();
      final VideoDownloadJobRow job = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
      );
      expect(job.lastError, contains('not accessible'));
      final List<VideoDownloadJobFileRow> files = await environment.database
          .getVideoDownloadJobFiles(jobId);
      expect(
        <String?>[
          for (final VideoDownloadJobFileRow row in files)
            rootRegistry.resolveNullable(row.finalAbsolutePath),
        ],
        <String?>[first.path, null, null],
      );
      expect(files.first.status, VideoDownloadJobFileStatus.organized);
    },
  );

  test('legacy subtitle never overwrites an existing sidecar', () async {
    final _FakeTorrentBackend backend = _FakeTorrentBackend(
      files: const <TorrentFileEntry>[
        TorrentFileEntry(
          name: 'Show.S01E01.mkv',
          size: 4,
          progress: 1,
          index: 0,
        ),
      ],
    );
    late _PipelineEnvironment environment;
    late Directory downloadDirectory;
    environment = await _PipelineEnvironment.create(
      backend: backend,
      backendResolver: (_) async => VideoDownloadBackendBinding(
        backend: backend,
        identity: _expectedIdentity,
        pathMappings: <VideoDownloadPathMapping>[
          VideoDownloadPathMapping(
            remoteRoot: '/downloads',
            localRoot: downloadDirectory.path,
          ),
        ],
      ),
    );
    addTearDown(environment.close);
    downloadDirectory = Directory(p.join(environment.root.path, 'legacy'));
    await downloadDirectory.create(recursive: true);
    await File(
      p.join(downloadDirectory.path, 'Show.S01E01.mkv'),
    ).writeAsBytes(<int>[1, 2, 3, 4]);
    final File existing = File(
      p.join(downloadDirectory.path, 'Show.S01E01.ja.srt'),
    );
    await existing.writeAsString('user edited subtitle');
    final File staged = File(p.join(environment.root.path, 'episode.zh.srt'));
    await staged.writeAsString('downloaded subtitle');
    const String jobId = 'legacy-no-overwrite-job';
    await environment.insertJob(
      jobId: jobId,
      stage: VideoDownloadJobStage.organize,
      organizationPolicy: 'legacy',
      observedSavePath: '/downloads',
      subtitlePolicy: VideoDownloadSubtitlePolicy.bestEffort,
      withoutTargetSource: true,
    );
    final int now = DateTime.now().millisecondsSinceEpoch;
    await environment.database.upsertVideoDownloadJobSubtitle(
      VideoDownloadJobSubtitlesCompanion.insert(
        subtitleId: 'legacy-subtitle-existing',
        jobId: jobId,
        provider: 'jimaku',
        language: const Value<String?>('zh'),
        episode: const Value<int?>(1),
        originalFileName: const Value<String?>('episode.zh.srt'),
        stagedPath: Value<StoredPath?>(
          rootRegistry.toStoredNullable(staged.path),
        ),
        status: const Value<String>(VideoDownloadJobSubtitleStatus.staged),
        createdAt: now,
        updatedAt: now,
      ),
    );

    environment.service.wake();
    // 屏障：任务完成之前字幕写盘这一步已经走过。
    await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) =>
          row.lifecycle == VideoDownloadJobLifecycle.completed,
    );

    expect(await existing.readAsString(), 'user edited subtitle');
    expect(
      await File(p.join(downloadDirectory.path, 'Show.S01E01.zh.srt')).exists(),
      isFalse,
    );
    expect(await staged.exists(), isTrue);
    final VideoDownloadJobSubtitleRow subtitle =
        (await environment.database.getVideoDownloadJobSubtitles(jobId)).single;
    expect(subtitle.status, VideoDownloadJobSubtitleStatus.skipped);
    expect(subtitle.error, contains('sidecar already exists'));
  });

  group('整理目标的非法字符替身：新任务全角，旧意图 / 已有作品目录沿用 _（ZDYNkAP3Ln）', () {
    const String legacyTarget =
        'Show_ Name (2026)/Season 01/Show_ Name (2026) - S01E01.mkv';
    const String currentTarget =
        'Show： Name (2026)/Season 01/Show： Name (2026) - S01E01.mkv';

    Future<String?> organizedTarget(
      Future<void> Function(_PipelineEnvironment environment, String jobId)
      arrange,
    ) async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        files: const <TorrentFileEntry>[
          TorrentFileEntry(
            name: 'Show.S01E01.mkv',
            size: 4,
            progress: 1,
            index: 0,
          ),
        ],
      );
      late _PipelineEnvironment environment;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: backend,
          identity: _expectedIdentity,
          pathMappings: <VideoDownloadPathMapping>[
            VideoDownloadPathMapping(
              remoteRoot: '/media',
              localRoot: environment.root.path,
            ),
          ],
        ),
      );
      addTearDown(environment.close);
      const String jobId = 'naming-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.organize,
        observedSavePath: '/media',
        subtitlePolicy: VideoDownloadSubtitlePolicy.none,
      );
      await (environment.database.update(
        environment.database.videoDownloadJobs,
      )..where((tbl) => tbl.jobId.equals(jobId))).write(
        const VideoDownloadJobsCompanion(title: Value<String>('Show: Name')),
      );
      await environment.insertDownloadedFile(
        jobId: jobId,
        name: 'Show.S01E01.mkv',
        size: 4,
      );
      await arrange(environment, jobId);

      environment.service.wake();
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.completed ||
            row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
      );
      return (await environment.database.getVideoDownloadJobFiles(
        jobId,
      )).single.targetRelativePath;
    }

    test('新任务、来源库根下没有作品目录：全角替身', () async {
      expect(
        await organizedTarget((_PipelineEnvironment env, String id) async {}),
        currentTarget,
      );
    });

    test('来源库根下已有旧规则的作品目录（订阅追更）：新集跟着落进去', () async {
      expect(
        await organizedTarget((
          _PipelineEnvironment environment,
          String id,
        ) async {
          await Directory(
            p.join(environment.root.path, 'Show_ Name (2026)'),
          ).create(recursive: true);
        }),
        legacyTarget,
      );
    });

    test('崩溃重放：旧版本落过的整理意图按旧规则重算，走向同一组目标', () async {
      expect(
        await organizedTarget((
          _PipelineEnvironment environment,
          String jobId,
        ) async {
          final VideoDownloadJobFileRow row =
              (await environment.database.getVideoDownloadJobFiles(
                jobId,
              )).single;
          await environment.database.updateVideoDownloadJobFile(
            row.id,
            VideoDownloadJobFilesCompanion(
              targetRelativePath: const Value<String?>(legacyTarget),
              finalAbsolutePath: Value<StoredPath?>(
                rootRegistry.toStoredNullable(
                  p.joinAll(<String>[
                    environment.root.path,
                    ...legacyTarget.split('/'),
                  ]),
                ),
              ),
            ),
          );
        }),
        legacyTarget,
      );
    });
  });

  // BUG-6822：文件名末尾的裸数字可能是季号，也可能是作品名。落到哪个季目录要跟这部作品
  // 已有的文件一致，重放同一条任务也不能换地方。
  group('整理：文件名末尾的裸数字', () {
    Future<String?> organized({
      required String title,
      required String name,
      int? season,
      List<String> existing = const <String>[],
      String? intent,
    }) async {
      final String file = '[Sub] $name - 03.mkv';
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        files: <TorrentFileEntry>[
          TorrentFileEntry(name: file, size: 4, progress: 1, index: 0),
        ],
      );
      late _PipelineEnvironment environment;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: backend,
          identity: _expectedIdentity,
          pathMappings: <VideoDownloadPathMapping>[
            VideoDownloadPathMapping(
              remoteRoot: '/media',
              localRoot: environment.root.path,
            ),
          ],
        ),
      );
      addTearDown(environment.close);
      const String jobId = 'numbered-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.organize,
        observedSavePath: '/media',
        subtitlePolicy: VideoDownloadSubtitlePolicy.none,
      );
      await (environment.database.update(
        environment.database.videoDownloadJobs,
      )..where((tbl) => tbl.jobId.equals(jobId))).write(
        VideoDownloadJobsCompanion(
          title: Value<String>(title),
          season: Value<int?>(season),
        ),
      );
      await environment.insertDownloadedFile(jobId: jobId, name: file, size: 4);
      for (final String directory in existing) {
        await Directory(
          p.joinAll(<String>[environment.root.path, ...directory.split('/')]),
        ).create(recursive: true);
      }
      if (intent != null) {
        final VideoDownloadJobFileRow row =
            (await environment.database.getVideoDownloadJobFiles(jobId)).single;
        await environment.database.updateVideoDownloadJobFile(
          row.id,
          VideoDownloadJobFilesCompanion(
            targetRelativePath: Value<String?>(intent),
            finalAbsolutePath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(
                p.joinAll(<String>[
                  environment.root.path,
                  ...intent.split('/'),
                ]),
              ),
            ),
            season: const Value<int?>(5),
            episode: const Value<int?>(3),
          ),
        );
      }
      environment.service.wake();
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.completed ||
            row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
      );
      return (await environment.database.getVideoDownloadJobFiles(
        jobId,
      )).single.targetRelativePath;
    }

    const String season1 =
        'Babylon 5 (2026)/Season 01/Babylon 5 (2026) - S01E03.mkv';
    const String season5 =
        'Babylon 5 (2026)/Season 05/Babylon 5 (2026) - S05E03.mkv';

    for (final int? season in <int?>[null, 1]) {
      test('作品就叫「Babylon 5」（任务要第 $season 季）：第 1 季', () async {
        expect(
          await organized(
            title: 'Babylon 5',
            name: 'Babylon 5',
            season: season,
          ),
          season1,
        );
      });
    }

    test('作品叫「Show」的「Show 2」：第 2 季', () async {
      expect(
        await organized(title: 'Show', name: 'Show 2'),
        'Show (2026)/Season 02/Show (2026) - S02E03.mkv',
      );
    });

    test('旧版本已经把前几集放进 Season 05：新集仍放第 1 季，旧目录不动', () async {
      expect(
        await organized(
          title: 'Babylon 5',
          name: 'Babylon 5',
          existing: <String>['Babylon 5 (2026)/Season 05'],
        ),
        season1,
      );
    });

    test('升级前排队的任务要的就是第 5 季：照旧', () async {
      expect(
        await organized(title: 'Babylon 5', name: 'Babylon 5', season: 5),
        season5,
      );
    });

    test('崩溃重放：旧版本落过的整理意图走向同一组目标', () async {
      expect(
        await organized(title: 'Babylon 5', name: 'Babylon 5', intent: season5),
        season5,
      );
    });
  });

  test(
    'source and observed roots can use different backend path mappings',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        files: const <TorrentFileEntry>[
          TorrentFileEntry(
            name: 'Show.S01E01.mkv',
            size: 4,
            progress: 1,
            index: 0,
          ),
        ],
      );
      late _PipelineEnvironment environment;
      late Directory downloadDirectory;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: backend,
          identity: _expectedIdentity,
          pathMappings: <VideoDownloadPathMapping>[
            VideoDownloadPathMapping(
              remoteRoot: '/downloads',
              localRoot: downloadDirectory.path,
            ),
            VideoDownloadPathMapping(
              remoteRoot: '/media',
              localRoot: environment.root.path,
            ),
          ],
        ),
      );
      addTearDown(environment.close);
      downloadDirectory = Directory(p.join(environment.root.path, 'incoming'));
      await downloadDirectory.create(recursive: true);
      const String jobId = 'multi-path-mapping-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.organize,
        observedSavePath: '/downloads',
        subtitlePolicy: VideoDownloadSubtitlePolicy.none,
      );
      await environment.insertDownloadedFile(
        jobId: jobId,
        name: 'Show.S01E01.mkv',
        size: 4,
      );

      environment.service.wake();
      // P1 契约：anilist 身份不是 MAL/TMDB 规范身份 → import 后直接完成（进视频页
      // 待确认队列），不再被强制刮到 needsAttention。
      // 屏障：任务完成之前移动存储的调用已经发生。
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.completed,
      );

      expect(backend.moveStoragePaths, <String>['/media']);
      expect(backend.renameFileCalls, 1);
      // BUG-3540：整理把种子 moveStorage 到了来源根，任务记的后端保存位置必须
      // 跟着换成来源根（后端坐标），否则 currentRelativePath 会拼回旧下载目录。
      expect(
        rootRegistry.resolveNullable(
          (await environment.database.getVideoDownloadJob(
            jobId,
          ))!.observedSavePath,
        ),
        '/media',
      );
    },
  );

  test(
    'organize validates observed path before backend storage side effects',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        files: const <TorrentFileEntry>[
          TorrentFileEntry(
            name: 'Show.S01E01.mkv',
            size: 4,
            progress: 1,
            index: 0,
          ),
        ],
      );
      late _PipelineEnvironment environment;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: backend,
          identity: _expectedIdentity,
          pathMappings: <VideoDownloadPathMapping>[
            VideoDownloadPathMapping(
              remoteRoot: '/downloads',
              localRoot: p.join(environment.root.path, 'missing'),
            ),
            VideoDownloadPathMapping(
              remoteRoot: '/media',
              localRoot: environment.root.path,
            ),
          ],
        ),
      );
      addTearDown(environment.close);
      const String jobId = 'inaccessible-observed-path-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.organize,
        observedSavePath: '/downloads',
      );
      environment.service.wake();
      final VideoDownloadJobRow job = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
      );
      expect(job.lastError, contains('not accessible'));
      expect(backend.renameFileCalls, 0);
      expect(backend.moveStorageCalls, 0);
    },
  );

  test(
    'organize requires a forward mapping for the managed source root',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        files: const <TorrentFileEntry>[
          TorrentFileEntry(
            name: 'Show.S01E01.mkv',
            size: 4,
            progress: 1,
            index: 0,
          ),
        ],
      );
      late _PipelineEnvironment environment;
      late Directory downloadDirectory;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: backend,
          identity: _expectedIdentity,
          pathMappings: <VideoDownloadPathMapping>[
            VideoDownloadPathMapping(
              remoteRoot: '/downloads',
              localRoot: downloadDirectory.path,
            ),
          ],
        ),
      );
      addTearDown(environment.close);
      downloadDirectory = Directory(p.join(environment.root.path, 'incoming'));
      await downloadDirectory.create(recursive: true);
      const String jobId = 'unmapped-source-root-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.organize,
        observedSavePath: '/downloads',
      );
      environment.service.wake();
      final VideoDownloadJobRow job = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
      );
      expect(job.lastError, contains('outside every backend path mapping'));
      expect(backend.renameFileCalls, 0);
      expect(backend.moveStorageCalls, 0);
    },
  );

  test(
    'unconfigured local backend mapping uses the filesystem anchor',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        files: const <TorrentFileEntry>[
          TorrentFileEntry(
            name: 'Show.S01E01.mkv',
            size: 4,
            progress: 1,
            index: 0,
          ),
        ],
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      final Directory downloadDirectory = Directory(
        p.join(environment.root.path, 'incoming'),
      );
      await downloadDirectory.create(recursive: true);
      const String jobId = 'default-identity-mapping-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.organize,
        observedSavePath: downloadDirectory.path,
        subtitlePolicy: VideoDownloadSubtitlePolicy.none,
      );
      await environment.insertDownloadedFile(
        jobId: jobId,
        name: 'Show.S01E01.mkv',
        size: 4,
      );

      environment.service.wake();
      // P1 契约：无 MAL/TMDB 身份 → import 后直接完成，见上一个用例的注释。
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.completed,
      );

      final String absoluteSource = p.normalize(
        p.absolute(environment.root.path),
      );
      final String anchor = p.rootPrefix(absoluteSource);
      final VideoDownloadPathMapping identity =
          VideoDownloadPathMapping.identity(
            anchor.isEmpty ? absoluteSource : anchor,
          );
      expect(backend.moveStoragePaths, <String>[
        identity.localToRemote(environment.root.path)!,
      ]);
    },
  );

  test(
    'legacy embedded resume ids survive JSON archival until terminal state',
    () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);
      await environment.insertJob(
        jobId: 'legacy-resume-active',
        stage: VideoDownloadJobStage.download,
        organizationPolicy: 'legacy',
        backendKind: 'embedded',
      );

      expect(
        legacyEmbeddedTorrentResumeIds(
          await environment.database.getVideoDownloadJobs(),
          liveSourceIds: <int>{environment.sourceId},
        ),
        <String>{_torrentHash},
      );
      await environment.database.updateVideoDownloadJob(
        'legacy-resume-active',
        const VideoDownloadJobsCompanion(
          lifecycle: Value<String>(VideoDownloadJobLifecycle.completed),
        ),
      );
      final Set<String> idsAfterCompletion = legacyEmbeddedTorrentResumeIds(
        await environment.database.getVideoDownloadJobs(),
        liveSourceIds: <int>{environment.sourceId},
      );
      expect(idsAfterCompletion, isEmpty);
    },
  );

  test(
    'library embedded resume ids keep completed torrents available to seed',
    () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);
      await environment.insertJob(
        jobId: 'library-resume-completed',
        stage: VideoDownloadJobStage.scrape,
        organizationPolicy: 'library',
        backendKind: 'embedded',
      );
      await environment.database.updateVideoDownloadJob(
        'library-resume-completed',
        const VideoDownloadJobsCompanion(
          lifecycle: Value<String>(VideoDownloadJobLifecycle.completed),
        ),
      );

      expect(
        legacyEmbeddedTorrentResumeIds(
          await environment.database.getVideoDownloadJobs(),
          liveSourceIds: <int>{environment.sourceId},
        ),
        <String>{_torrentHash},
      );
    },
  );

  test(
    'manual subtitle selection is durable and resumes an actionable job',
    () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);
      const String jobId = 'manual-subtitle-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );
      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(
          lifecycle: Value<String>(VideoDownloadJobLifecycle.needsAttention),
          lastError: Value<String?>('subtitle choice required'),
        ),
      );

      final String subtitleId = await environment.service
          .attachSubtitleSelection(
            jobId: jobId,
            candidate: _FakeSubtitleCandidate(),
            season: 1,
            episode: 2,
          );

      final VideoDownloadJobSubtitleRow selection =
          (await environment.database.getVideoDownloadJobSubtitles(
            jobId,
          )).single;
      expect(selection.subtitleId, subtitleId);
      expect(selection.provider, 'opensubtitles');
      expect(selection.selectedSubtitleId, 'subtitle-42');
      expect(selection.season, 1);
      expect(selection.episode, 2);
      expect(selection.status, VideoDownloadJobSubtitleStatus.pending);
      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(jobId))!;
      expect(job.lifecycle, VideoDownloadJobLifecycle.active);
      expect(job.lastError, isNull);
    },
  );

  // 拍板台 design-b3-n1-jimaku-pin：任务上点名的字幕不在钉选条目里时，钉选让位，
  // 否则字幕阶段只在钉选条目里重搜、永远找不回用户点名的那一条。
  test('a manual selection outside the pinned entry clears the pin; one inside '
      'keeps it', () async {
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: _FakeTorrentBackend(),
    );
    addTearDown(environment.close);
    final VideoDownloadSubtitlePin pin = VideoDownloadSubtitlePin(
      provider: VideoSubtitlePinProvider.jimaku,
      entryId: '4242',
      language: 'ja',
    );
    for (final (String jobId, String hash) in <(String, String)>[
      ('outside', 'a' * 40),
      ('inside', 'b' * 40),
    ]) {
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
        torrentHash: hash,
      );
      await environment.database.setVideoDownloadJobSubtitlePin(
        jobId: jobId,
        pin: pin,
        nowAt: 1,
      );
    }

    await environment.service.attachSubtitleSelection(
      jobId: 'outside',
      candidate: _FakeSubtitleCandidate(),
      season: 1,
      episode: 2,
    );
    await environment.service.attachSubtitleSelection(
      jobId: 'inside',
      candidate: _PinnedEntrySubtitleCandidate(),
      season: 1,
      episode: 2,
    );

    expect(
      (await environment.database.getVideoDownloadJob('outside'))!.subtitlePin,
      isNull,
    );
    expect(
      (await environment.database.getVideoDownloadJob('inside'))!.subtitlePin,
      pin,
    );
  });

  group('per-work subtitle language', () {
    // 与「restart adopts…」用例同一套种子：任务停在 subtitle 阶段、磁盘上有一集
    // 已 organize 好的视频。不预置 resolving 行，让字幕阶段真的去搜。
    Future<_PipelineEnvironment> runSubtitleStage({
      required _FakeSubtitleProvider subtitleProvider,
      VideoDownloadSubtitleLanguageResolver? resolver,
      bool Function(VideoDownloadJobRow row)? until,
      List<String> preferredSubtitleLanguages = const <String>['ja'],
      VideoDownloadSubtitlePin? pin,
      Future<void> Function(_PipelineEnvironment environment, String jobId)?
      beforeWake,
    }) async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: _FakeTorrentBackend(),
            subtitleProvider: subtitleProvider,
            subtitleLanguageResolver: resolver,
            preferredSubtitleLanguages: preferredSubtitleLanguages,
          );
      addTearDown(environment.close);
      const String jobId = 'per-work-language-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.subtitle,
      );
      await _seedOrganizedEpisode(environment, jobId);
      if (pin != null) {
        await environment.database.setVideoDownloadJobSubtitlePin(
          jobId: jobId,
          pin: pin,
          nowAt: 1,
        );
      }
      if (beforeWake != null) await beforeWake(environment, jobId);
      environment.service.wake();
      // bestEffort：候选校验不过也只是记「暂无字幕」，任务照样走到 completed。
      await _waitForJob(
        environment.database,
        jobId,
        until ??
            (VideoDownloadJobRow row) =>
                row.lifecycle == VideoDownloadJobLifecycle.completed,
      );
      return environment;
    }

    test(
      'resolver language leads the request but does not narrow it',
      () async {
        final _FakeSubtitleProvider subtitleProvider = _FakeSubtitleProvider(
          bytes: Uint8List.fromList(<int>[49, 10, 50, 10]),
        );
        VideoDownloadSubtitleLanguageQuery? seen;
        await runSubtitleStage(
          subtitleProvider: subtitleProvider,
          resolver: (VideoDownloadSubtitleLanguageQuery query) {
            seen = query;
            return 'zh';
          },
        );
        // 按作品的语言提到首位（排序首选由 explicitLanguage 负责），但**不收窄**
        // 搜索面：它来自字幕工作台的筛选记忆，是「列出来给我看」的 UI 筛选器，不是
        // 「这部番只下这个语言」的下载策略。塞成唯一值会让该语言没字幕的任务一条都
        // 下不到（policy=required 时直接 needsAttention），而用户无处撤销。
        expect(subtitleProvider.lastRequest!.languages, <String>['zh', 'ja']);
        // 查询带的是任务行本身的字段，键与导入落库的合集名同源。
        expect(seen!.jobId, 'per-work-language-job');
        expect(seen!.title, 'Show');
        expect(seen!.year, 2026);
        expect(seen!.seriesKey, 'show (2026)');
        expect(seen!.metadataProvider, 'anilist');
        expect(seen!.externalId, '100');
      },
    );

    test('全局「不限」时按作品的语言不把搜索面收成一个语言', () async {
      final _FakeSubtitleProvider subtitleProvider = _FakeSubtitleProvider(
        bytes: Uint8List.fromList(<int>[49, 10, 50, 10]),
      );
      await runSubtitleStage(
        subtitleProvider: subtitleProvider,
        preferredSubtitleLanguages: const <String>[],
        resolver: (_) => 'zh',
      );
      expect(
        subtitleProvider.lastRequest!.languages,
        isEmpty,
        reason: '全局不限就保持不限，否则该语言没字幕的作品一条都下不到',
      );
    });

    test('null from the resolver keeps the global languages', () async {
      final _FakeSubtitleProvider subtitleProvider = _FakeSubtitleProvider(
        bytes: Uint8List.fromList(<int>[49, 10, 50, 10]),
      );
      await runSubtitleStage(
        subtitleProvider: subtitleProvider,
        resolver: (_) => null,
      );
      expect(subtitleProvider.lastRequest!.languages, <String>['ja']);
    });

    // 拍板台 design-b3-n1-jimaku-pin：选种对话框手选的条目 / 语言随任务落库，字幕阶段
    // 只在这个条目里找。钉了语言就只要这个语言（用户明说的下载意图，压过全局与按作品
    // 语言）；没钉语言只钉条目，语言照全局走。
    test(
      'a pinned job searches only the pinned entry with the pinned language',
      () async {
        final _FakeSubtitleProvider subtitleProvider = _FakeSubtitleProvider(
          bytes: Uint8List.fromList(<int>[49, 10, 50, 10]),
          id: 'jimaku',
        );
        await runSubtitleStage(
          subtitleProvider: subtitleProvider,
          resolver: (_) => 'en',
          pin: VideoDownloadSubtitlePin(
            provider: VideoSubtitlePinProvider.jimaku,
            entryId: '4242',
            language: 'zh',
          ),
        );
        expect(
          subtitleProvider.lastRequest!.pinnedEntry,
          const VideoSubtitlePinnedEntry(
            provider: VideoSubtitlePinProvider.jimaku,
            entryId: '4242',
          ),
        );
        expect(subtitleProvider.lastRequest!.languages, <String>['zh']);
      },
    );

    test('a pin without a language keeps the global languages', () async {
      final _FakeSubtitleProvider subtitleProvider = _FakeSubtitleProvider(
        bytes: Uint8List.fromList(<int>[49, 10, 50, 10]),
        id: 'jimaku',
      );
      await runSubtitleStage(
        subtitleProvider: subtitleProvider,
        resolver: (_) => null,
        pin: VideoDownloadSubtitlePin(
          provider: VideoSubtitlePinProvider.jimaku,
          entryId: '4242',
        ),
      );
      expect(subtitleProvider.lastRequest!.pinnedEntry?.entryId, '4242');
      expect(subtitleProvider.lastRequest!.languages, <String>['ja']);
    });

    // 复审：钉 zh、全局只有 ja 时自动选片按 zh 选出的 resolving 行已落库，进程重启 /
    // 阶段重试后续跑要能按这条选择本身的语言找回它；只用全局语言重搜会被来源侧的语言
    // 过滤（Jimaku 本地按 request.languages 滤文件）滤掉，报「已不可用」卡进需处理。
    test(
      'resuming a resolving row picked with the pinned language finds it again',
      () async {
        final _FakeSubtitleProvider subtitleProvider = _FakeSubtitleProvider(
          bytes: Uint8List.fromList(<int>[49, 10, 50, 10]),
          id: 'jimaku',
          candidate: _PinnedEntryZhSubtitleCandidate(),
          filterByRequestLanguages: true,
        );
        final _PipelineEnvironment environment = await runSubtitleStage(
          subtitleProvider: subtitleProvider,
          resolver: (_) => null,
          pin: VideoDownloadSubtitlePin(
            provider: VideoSubtitlePinProvider.jimaku,
            entryId: '4242',
            language: 'zh',
          ),
          beforeWake: (_PipelineEnvironment environment, String jobId) async {
            final VideoDownloadJobFileRow jobFile =
                (await environment.database.getVideoDownloadJobFiles(
                  jobId,
                )).single;
            final int now = DateTime.now().millisecondsSinceEpoch;
            await environment.database.upsertVideoDownloadJobSubtitle(
              VideoDownloadJobSubtitlesCompanion.insert(
                subtitleId: '$jobId:auto',
                jobId: jobId,
                jobFileId: Value<int?>(jobFile.id),
                provider: 'jimaku',
                selectedSubtitleId: const Value<String?>(
                  '4242:Show - 02.zh.srt',
                ),
                language: const Value<String?>('zh'),
                season: const Value<int?>(1),
                episode: const Value<int?>(2),
                originalFileName: const Value<String?>('Show - 02.zh.srt'),
                status: const Value<String>(
                  VideoDownloadJobSubtitleStatus.resolving,
                ),
                createdAt: now,
                updatedAt: now,
              ),
            );
          },
        );
        expect(subtitleProvider.lastRequest!.languages, <String>['zh', 'ja']);
        final VideoDownloadJobSubtitleRow subtitle =
            (await environment.database.getVideoDownloadJobSubtitles(
              'per-work-language-job',
            )).single;
        expect(subtitle.status, VideoDownloadJobSubtitleStatus.placed);
        expect(subtitle.selectedSubtitleId, '4242:Show - 02.zh.srt');
      },
    );

    test('an unpinned job sends no pinned entry', () async {
      final _FakeSubtitleProvider subtitleProvider = _FakeSubtitleProvider(
        bytes: Uint8List.fromList(<int>[49, 10, 50, 10]),
      );
      await runSubtitleStage(
        subtitleProvider: subtitleProvider,
        resolver: (_) => null,
      );
      expect(subtitleProvider.lastRequest!.pinnedEntry, isNull);
    });

    test('a throwing resolver surfaces as a stage error instead of silently '
        'falling back', () async {
      // 解析器读的是本进程内的偏好；它抛了就是偏好层坏了，不能伪装成「没记过
      // 语言」用全局语言下字幕——按阶段异常走可重试路径，错误落在任务行上。
      final _FakeSubtitleProvider subtitleProvider = _FakeSubtitleProvider(
        bytes: Uint8List.fromList(<int>[49, 10, 50, 10]),
      );
      final _PipelineEnvironment environment = await runSubtitleStage(
        subtitleProvider: subtitleProvider,
        resolver: (_) => throw StateError('preferences unavailable'),
        until: (VideoDownloadJobRow row) =>
            (row.lastError ?? '').contains('preferences unavailable'),
      );
      expect(subtitleProvider.searchCalls, 0);
      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob('per-work-language-job'))!;
      expect(job.lifecycle, isNot(VideoDownloadJobLifecycle.completed));
      expect(job.stage, VideoDownloadJobStage.subtitle);
    });
  });

  test(
    'restart adopts an already-written resolving subtitle without duplicating it',
    () async {
      final Uint8List subtitleBytes = Uint8List.fromList(<int>[49, 10, 50, 10]);
      final _FakeSubtitleProvider subtitleProvider = _FakeSubtitleProvider(
        bytes: subtitleBytes,
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: _FakeTorrentBackend(),
            subtitleProvider: subtitleProvider,
          );
      addTearDown(environment.close);
      const String jobId = 'subtitle-rename-crash-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.subtitle,
      );
      final Directory season = Directory(
        p.join(environment.root.path, 'Show (2026)', 'Season 01'),
      );
      await season.create(recursive: true);
      final File video = File(p.join(season.path, 'Show (2026) - S01E02.mkv'));
      await video.writeAsBytes(<int>[0, 1, 2, 3], flush: true);
      final int now = DateTime.now().millisecondsSinceEpoch;
      await environment.database.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: jobId,
          backendFileIndex: const Value<int?>(0),
          originalRelativePath: p.basename(video.path),
          currentRelativePath: p.basename(video.path),
          targetRelativePath: Value<String?>(p.basename(video.path)),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(video.path),
          ),
          kind: const Value<String>('video'),
          season: const Value<int?>(1),
          episode: const Value<int?>(2),
          sizeBytes: Value<int?>(await video.length()),
          status: const Value<String>(VideoDownloadJobFileStatus.organized),
          createdAt: now,
          updatedAt: now,
        ),
      );
      final VideoDownloadJobFileRow jobFile =
          (await environment.database.getVideoDownloadJobFiles(jobId)).single;
      final File installed = File(
        p.join(season.path, 'Show (2026) - S01E02.zh-cn.srt'),
      );
      await installed.writeAsBytes(subtitleBytes, flush: true);
      await environment.database.upsertVideoDownloadJobSubtitle(
        VideoDownloadJobSubtitlesCompanion.insert(
          subtitleId: '$jobId:auto',
          jobId: jobId,
          jobFileId: Value<int?>(jobFile.id),
          provider: 'opensubtitles',
          selectedSubtitleId: const Value<String?>('subtitle-42'),
          language: const Value<String?>('zh-cn'),
          season: const Value<int?>(1),
          episode: const Value<int?>(2),
          originalFileName: const Value<String?>('Show.zh.srt'),
          stagedPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable('${installed.path}.$jobId.fushi.tmp'),
          ),
          finalPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(installed.path),
          ),
          status: const Value<String>(VideoDownloadJobSubtitleStatus.resolving),
          createdAt: now,
          updatedAt: now,
        ),
      );

      environment.service.wake();
      // P1 契约：无 MAL/TMDB 身份 → import 后直接完成，字幕落位断言不受影响。
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.completed,
      );

      final VideoDownloadJobSubtitleRow subtitle =
          (await environment.database.getVideoDownloadJobSubtitles(
            jobId,
          )).single;
      expect(subtitle.status, VideoDownloadJobSubtitleStatus.placed);
      expect(rootRegistry.resolveNullable(subtitle.finalPath), installed.path);
      expect(subtitleProvider.searchCalls, 1);
      expect(subtitleProvider.downloadCalls, 1);
      final List<FileSystemEntity> sidecars = (await season.list().toList())
          .where(
            (FileSystemEntity entity) =>
                entity is File && p.extension(entity.path) == '.srt',
          )
          .toList(growable: false);
      expect(sidecars, hasLength(1));
      final List<MediaCollectionRow> collections = await environment.database
          .getAllMediaCollections();
      expect(collections.single.name, 'Show (2026)');
    },
  );

  // batch3 N1 / TODO-1961-c+d：改名 / 移动接在管线任务上（旧计划行的入口随旧系统删掉）。
  // 只认任务自己绑定的后端；当前种子内路径向后端现取；引擎改完库路径一并迁。
  group('relocateJob', () {
    Future<(_PipelineEnvironment, _FakeTorrentBackend, String)> setUpCompleted({
      String lifecycle = VideoDownloadJobLifecycle.completed,
      String organizationPolicy = 'library',
    }) async {
      final Directory saveRoot = await Directory.systemTemp.createTemp(
        'fushi-relocate-save-',
      );
      addTearDown(() => saveRoot.delete(recursive: true));
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[
          TorrentSnapshot(
            hash: _torrentHash,
            name: 'Show',
            progress: 1,
            phase: TorrentPhase.seeding,
            savePath: saveRoot.path,
            contentPath: p.join(saveRoot.path, 'Show'),
            amountLeft: 0,
          ),
        ],
        files: const <TorrentFileEntry>[
          TorrentFileEntry(
            name: 'Show/E02.mkv',
            size: 1024,
            progress: 1,
            index: 0,
          ),
        ],
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      const String jobId = 'relocate-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.scrape,
        lifecycle: lifecycle,
        organizationPolicy: organizationPolicy,
      );
      await environment.database.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: const Value<String>('video/relocate-e02'),
          title: const Value<String>('Show'),
          videoPath: Value<StoredPath?>(
            rootRegistry.toStored(p.join(saveRoot.path, 'Show', 'E02.mkv')),
          ),
        ),
      );
      return (environment, backend, saveRoot.path);
    }

    test(
      'rename goes through the bound backend and migrates the library',
      () async {
        final (
          _PipelineEnvironment environment,
          _FakeTorrentBackend backend,
          String saveRoot,
        ) = await setUpCompleted();

        final RelocateOutcome outcome = await environment.service.relocateJob(
          'relocate-job',
          const VideoDownloadJobRename(
            fileIndex: 0,
            newRelativePath: 'Show/Show - 02.mkv',
          ),
        );

        expect(outcome.status, RelocateStatus.success);
        expect(outcome.rowsMigrated, 1);
        expect(backend.renameFileCalls, 1);
        final VideoBookRow book = (await environment.database.allVideoBooks())
            .singleWhere((VideoBookRow r) => r.bookUid == 'video/relocate-e02');
        expect(
          rootRegistry.resolveNullable(book.videoPath),
          p.join(saveRoot, 'Show', 'Show - 02.mkv'),
        );
      },
    );

    test(
      'rename of a file index the torrent does not have is refused',
      () async {
        final (
          _PipelineEnvironment environment,
          _FakeTorrentBackend backend,
          _,
        ) = await setUpCompleted();

        await expectLater(
          environment.service.relocateJob(
            'relocate-job',
            const VideoDownloadJobRename(
              fileIndex: 7,
              newRelativePath: 'x.mkv',
            ),
          ),
          throwsA(isA<VideoDownloadPipelineActionRequired>()),
        );
        expect(backend.renameFileCalls, 0);
      },
    );

    test(
      'jobs the pipeline still owns, and in-place library kinds, are refused',
      () async {
        final (_PipelineEnvironment active, _FakeTorrentBackend backend, _) =
            await setUpCompleted(lifecycle: VideoDownloadJobLifecycle.active);
        await expectLater(
          active.service.relocateJob(
            'relocate-job',
            const VideoDownloadJobMove('/elsewhere'),
          ),
          throwsA(isA<VideoDownloadPipelineActionRequired>()),
        );
        expect(backend.moveStorageCalls, 0);

        final (_PipelineEnvironment discovery, _, _) = await setUpCompleted(
          organizationPolicy: DiscoveryImportOrganization(
            DiscoveryMediaKind.novel,
          ).stored,
        );
        final VideoDownloadJobRow job = (await discovery.database
            .getVideoDownloadJob('relocate-job'))!;
        expect(videoDownloadJobCanRelocate(job), isFalse);
      },
    );
  });

  // batch3 N1：旧 JSON 计划的暂存字幕是原稿（旧版在视频下完那一轮才对轴，计划的
  // `subtitleAlignPending`）。最后一次导入进管线后，装字幕与管线自己下的字幕同一条
  // 规则：装了对齐器就对轴再落盘；暂存件原样留着（不消费用户的旧文件）。
  test(
    'legacy staged subtitles are aligned before they land beside the video',
    () async {
      final Uint8List staged = Uint8List.fromList(<int>[49, 10, 50, 10]);
      final Uint8List aligned = Uint8List.fromList(<int>[57, 10]);
      final List<String> alignedFor = <String>[];
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: _FakeTorrentBackend(),
            subtitleAligner: (Uint8List bytes, String videoPath) async {
              expect(bytes, staged);
              alignedFor.add(videoPath);
              return aligned;
            },
          );
      addTearDown(environment.close);
      const String jobId = 'legacy-staged-align-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.subtitle,
        organizationPolicy: 'legacy',
      );
      final Directory folder = Directory(p.join(environment.root.path, 'Show'));
      await folder.create(recursive: true);
      final File video = File(p.join(folder.path, 'Show - 02.mkv'));
      await video.writeAsBytes(<int>[0, 1, 2, 3], flush: true);
      final File stagedFile = File(
        p.join(environment.root.path, 'plans-subs', 'Show - 02.ja.srt'),
      );
      await stagedFile.parent.create(recursive: true);
      await stagedFile.writeAsBytes(staged, flush: true);
      final int now = DateTime.now().millisecondsSinceEpoch;
      await environment.database.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: jobId,
          backendFileIndex: const Value<int?>(0),
          originalRelativePath: p.basename(video.path),
          currentRelativePath: p.basename(video.path),
          targetRelativePath: Value<String?>(p.basename(video.path)),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(video.path),
          ),
          kind: const Value<String>('video'),
          episode: const Value<int?>(2),
          sizeBytes: Value<int?>(await video.length()),
          status: const Value<String>(VideoDownloadJobFileStatus.organized),
          createdAt: now,
          updatedAt: now,
        ),
      );
      await environment.database.upsertVideoDownloadJobSubtitle(
        VideoDownloadJobSubtitlesCompanion.insert(
          subtitleId: '$jobId:legacy-0',
          jobId: jobId,
          provider: 'legacy',
          language: const Value<String?>('ja'),
          episode: const Value<int?>(2),
          originalFileName: const Value<String?>('Show - 02.ja.srt'),
          stagedPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(stagedFile.path),
          ),
          status: const Value<String>(VideoDownloadJobSubtitleStatus.staged),
          createdAt: now,
          updatedAt: now,
        ),
      );

      environment.service.wake();
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.stage != VideoDownloadJobStage.subtitle,
      );

      final VideoDownloadJobSubtitleRow subtitle =
          (await environment.database.getVideoDownloadJobSubtitles(
            jobId,
          )).single;
      expect(subtitle.status, VideoDownloadJobSubtitleStatus.placed);
      final String sidecar = p.join(folder.path, 'Show - 02.ja.srt');
      expect(rootRegistry.resolveNullable(subtitle.finalPath), sidecar);
      expect(await File(sidecar).readAsBytes(), aligned);
      expect(alignedFor, <String>[video.path]);
      expect(await stagedFile.readAsBytes(), staged, reason: '暂存件不被消费');
    },
  );

  // batch3 N1 续跑：上一轮已把对过轴的产物落在视频旁（原稿登记在对齐备份里），
  // 崩溃在改字幕行之前。这一轮必须经对齐备份反查出原稿 == 暂存件，把它认领为
  // placed——不能当成用户自己放的字幕标 skipped，也不能另写一份 .fushiN。
  test(
    'legacy staged subtitle resume adopts its own aligned sidecar',
    () async {
      final Uint8List staged = Uint8List.fromList(<int>[49, 10, 50, 10]);
      final Uint8List firstRunAligned = Uint8List.fromList(<int>[
        50,
        10,
        51,
        10,
      ]);
      final EnginePaths savedPaths = enginePaths;
      final Directory pathsRoot = await Directory.systemTemp.createTemp(
        'fushi-legacy-align-backup-',
      );
      enginePaths = FixedEnginePaths(
        documents: pathsRoot,
        support: pathsRoot,
        temp: pathsRoot,
      );
      addTearDown(() async {
        enginePaths = savedPaths;
        await pathsRoot.delete(recursive: true);
      });
      await saveSubtitleAlignmentOriginal(
        original: staged,
        aligned: firstRunAligned,
      );
      int alignerCalls = 0;
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: _FakeTorrentBackend(),
            // 这一轮的对齐器给出不同结果：认领判据只看对齐备份，不重新对轴。
            subtitleAligner: (Uint8List bytes, String videoPath) async {
              alignerCalls++;
              return Uint8List.fromList(<int>[57, 10]);
            },
          );
      addTearDown(environment.close);
      const String jobId = 'legacy-staged-resume-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.subtitle,
        organizationPolicy: 'legacy',
      );
      final Directory folder = Directory(p.join(environment.root.path, 'Show'));
      await folder.create(recursive: true);
      final File video = File(p.join(folder.path, 'Show - 02.mkv'));
      await video.writeAsBytes(<int>[0, 1, 2, 3], flush: true);
      final File sidecar = File(p.join(folder.path, 'Show - 02.ja.srt'));
      await sidecar.writeAsBytes(firstRunAligned, flush: true);
      final File stagedFile = File(
        p.join(environment.root.path, 'plans-subs', 'Show - 02.ja.srt'),
      );
      await stagedFile.parent.create(recursive: true);
      await stagedFile.writeAsBytes(staged, flush: true);
      final int now = DateTime.now().millisecondsSinceEpoch;
      await environment.database.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: jobId,
          backendFileIndex: const Value<int?>(0),
          originalRelativePath: p.basename(video.path),
          currentRelativePath: p.basename(video.path),
          targetRelativePath: Value<String?>(p.basename(video.path)),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(video.path),
          ),
          kind: const Value<String>('video'),
          episode: const Value<int?>(2),
          sizeBytes: Value<int?>(await video.length()),
          status: const Value<String>(VideoDownloadJobFileStatus.organized),
          createdAt: now,
          updatedAt: now,
        ),
      );
      await environment.database.upsertVideoDownloadJobSubtitle(
        VideoDownloadJobSubtitlesCompanion.insert(
          subtitleId: '$jobId:legacy-0',
          jobId: jobId,
          provider: 'legacy',
          language: const Value<String?>('ja'),
          episode: const Value<int?>(2),
          originalFileName: const Value<String?>('Show - 02.ja.srt'),
          stagedPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(stagedFile.path),
          ),
          status: const Value<String>(VideoDownloadJobSubtitleStatus.staged),
          createdAt: now,
          updatedAt: now,
        ),
      );

      environment.service.wake();
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.stage != VideoDownloadJobStage.subtitle,
      );

      final VideoDownloadJobSubtitleRow subtitle =
          (await environment.database.getVideoDownloadJobSubtitles(
            jobId,
          )).single;
      expect(subtitle.status, VideoDownloadJobSubtitleStatus.placed);
      expect(rootRegistry.resolveNullable(subtitle.finalPath), sidecar.path);
      expect(await sidecar.readAsBytes(), firstRunAligned);
      expect(alignerCalls, 0, reason: '认领上一轮的产物，不重新对轴');
      final List<String> names = <String>[
        for (final FileSystemEntity e in folder.listSync()) p.basename(e.path),
      ]..sort();
      expect(names, <String>['Show - 02.ja.srt', 'Show - 02.mkv']);
    },
  );

  test(
    'restart adopts a previously aligned sidecar even if alignment would now differ',
    () async {
      final Uint8List subtitleBytes = Uint8List.fromList(<int>[49, 10, 50, 10]);
      final _FakeSubtitleProvider subtitleProvider = _FakeSubtitleProvider(
        bytes: subtitleBytes,
      );
      // 首跑写下的是对齐版（原稿登记在对齐备份里）；这一轮的对齐器给出不同结果
      // （开关变了 / 抽轨临时失败）。续跑必须认领首跑那份，不能另写 .fushiN。
      final Uint8List firstRunAligned = Uint8List.fromList(<int>[
        50,
        10,
        51,
        10,
      ]);
      int alignerCalls = 0;
      final EnginePaths savedPaths = enginePaths;
      final Directory pathsRoot = await Directory.systemTemp.createTemp(
        'fushi-align-backup-',
      );
      enginePaths = FixedEnginePaths(
        documents: pathsRoot,
        support: pathsRoot,
        temp: pathsRoot,
      );
      addTearDown(() async {
        enginePaths = savedPaths;
        await pathsRoot.delete(recursive: true);
      });
      await saveSubtitleAlignmentOriginal(
        original: subtitleBytes,
        aligned: firstRunAligned,
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: _FakeTorrentBackend(),
            subtitleProvider: subtitleProvider,
            subtitleAligner: (Uint8List bytes, String videoPath) async {
              alignerCalls++;
              return Uint8List.fromList(<int>[57, 10]);
            },
          );
      addTearDown(environment.close);
      const String jobId = 'subtitle-rename-crash-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.subtitle,
      );
      final Directory season = Directory(
        p.join(environment.root.path, 'Show (2026)', 'Season 01'),
      );
      await season.create(recursive: true);
      final File video = File(p.join(season.path, 'Show (2026) - S01E02.mkv'));
      await video.writeAsBytes(<int>[0, 1, 2, 3], flush: true);
      final int now = DateTime.now().millisecondsSinceEpoch;
      await environment.database.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: jobId,
          backendFileIndex: const Value<int?>(0),
          originalRelativePath: p.basename(video.path),
          currentRelativePath: p.basename(video.path),
          targetRelativePath: Value<String?>(p.basename(video.path)),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(video.path),
          ),
          kind: const Value<String>('video'),
          season: const Value<int?>(1),
          episode: const Value<int?>(2),
          sizeBytes: Value<int?>(await video.length()),
          status: const Value<String>(VideoDownloadJobFileStatus.organized),
          createdAt: now,
          updatedAt: now,
        ),
      );
      final VideoDownloadJobFileRow jobFile =
          (await environment.database.getVideoDownloadJobFiles(jobId)).single;
      final File installed = File(
        p.join(season.path, 'Show (2026) - S01E02.zh-cn.srt'),
      );
      await installed.writeAsBytes(firstRunAligned, flush: true);
      await environment.database.upsertVideoDownloadJobSubtitle(
        VideoDownloadJobSubtitlesCompanion.insert(
          subtitleId: '$jobId:auto',
          jobId: jobId,
          jobFileId: Value<int?>(jobFile.id),
          provider: 'opensubtitles',
          selectedSubtitleId: const Value<String?>('subtitle-42'),
          language: const Value<String?>('zh-cn'),
          season: const Value<int?>(1),
          episode: const Value<int?>(2),
          originalFileName: const Value<String?>('Show.zh.srt'),
          stagedPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable('${installed.path}.$jobId.fushi.tmp'),
          ),
          finalPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(installed.path),
          ),
          status: const Value<String>(VideoDownloadJobSubtitleStatus.resolving),
          createdAt: now,
          updatedAt: now,
        ),
      );

      environment.service.wake();
      // P1 契约：无 MAL/TMDB 身份 → import 后直接完成，字幕落位断言不受影响。
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.completed,
      );

      final VideoDownloadJobSubtitleRow subtitle =
          (await environment.database.getVideoDownloadJobSubtitles(
            jobId,
          )).single;
      expect(subtitle.status, VideoDownloadJobSubtitleStatus.placed);
      expect(rootRegistry.resolveNullable(subtitle.finalPath), installed.path);
      expect(subtitleProvider.searchCalls, 1);
      expect(subtitleProvider.downloadCalls, 1);
      final List<FileSystemEntity> sidecars = (await season.list().toList())
          .where(
            (FileSystemEntity entity) =>
                entity is File && p.extension(entity.path) == '.srt',
          )
          .toList(growable: false);
      expect(sidecars, hasLength(1));
      expect(await installed.readAsBytes(), firstRunAligned);
      expect(alignerCalls, 0);
      final List<MediaCollectionRow> collections = await environment.database
          .getAllMediaCollections();
      expect(collections.single.name, 'Show (2026)');
    },
  );

  test(
    'sidecar extension follows the downloaded file name, not the pre-download guess',
    () async {
      // SubDL 这类打包源的候选名是 `<release>.srt` 猜测，解 zip 后才知道是 .ass；
      // 管线落盘的扩展名必须按 download.fileName 定。字节要过时轴校验，给真 cue。
      final Uint8List subtitleBytes = Uint8List.fromList(
        utf8.encode('1\n00:00:01,000 --> 00:00:02,000\nhi\n'),
      );
      final _FakeSubtitleProvider subtitleProvider = _FakeSubtitleProvider(
        bytes: subtitleBytes,
        downloadFileName: 'Show.S01E02.zh.ass',
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: _FakeTorrentBackend(),
            subtitleProvider: subtitleProvider,
          );
      addTearDown(environment.close);
      const String jobId = 'subtitle-ext-from-download-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.subtitle,
      );
      final Directory season = Directory(
        p.join(environment.root.path, 'Show (2026)', 'Season 01'),
      );
      await season.create(recursive: true);
      final File video = File(p.join(season.path, 'Show (2026) - S01E02.mkv'));
      await video.writeAsBytes(<int>[0, 1, 2, 3], flush: true);
      final int now = DateTime.now().millisecondsSinceEpoch;
      await environment.database.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: jobId,
          backendFileIndex: const Value<int?>(0),
          originalRelativePath: p.basename(video.path),
          currentRelativePath: p.basename(video.path),
          targetRelativePath: Value<String?>(p.basename(video.path)),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(video.path),
          ),
          kind: const Value<String>('video'),
          season: const Value<int?>(1),
          episode: const Value<int?>(2),
          sizeBytes: Value<int?>(await video.length()),
          status: const Value<String>(VideoDownloadJobFileStatus.organized),
          createdAt: now,
          updatedAt: now,
        ),
      );
      final VideoDownloadJobFileRow jobFile =
          (await environment.database.getVideoDownloadJobFiles(jobId)).single;
      final String guessedTarget = p.join(
        season.path,
        'Show (2026) - S01E02.zh-cn.srt',
      );
      await environment.database.upsertVideoDownloadJobSubtitle(
        VideoDownloadJobSubtitlesCompanion.insert(
          subtitleId: '$jobId:auto',
          jobId: jobId,
          jobFileId: Value<int?>(jobFile.id),
          provider: 'opensubtitles',
          selectedSubtitleId: const Value<String?>('subtitle-42'),
          language: const Value<String?>('zh-cn'),
          season: const Value<int?>(1),
          episode: const Value<int?>(2),
          originalFileName: const Value<String?>('Show.S01E02.zh.srt'),
          // 下载前按候选名猜出的 .srt 目标已持久化（resolving），进程重启后续跑：
          // 管线复用这一行，落盘扩展名仍要按下载后的真实文件名改成 .ass。
          stagedPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable('$guessedTarget.$jobId.fushi.tmp'),
          ),
          finalPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(guessedTarget),
          ),
          status: const Value<String>(VideoDownloadJobSubtitleStatus.resolving),
          createdAt: now,
          updatedAt: now,
        ),
      );

      environment.service.wake();
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.completed,
      );

      final VideoDownloadJobSubtitleRow subtitle =
          (await environment.database.getVideoDownloadJobSubtitles(
            jobId,
          )).single;
      expect(subtitle.status, VideoDownloadJobSubtitleStatus.placed);
      expect(subtitle.originalFileName, 'Show.S01E02.zh.ass');
      expect(
        rootRegistry.resolveNullable(subtitle.finalPath),
        p.join(season.path, 'Show (2026) - S01E02.zh-cn.ass'),
      );
      expect(
        await File(rootRegistry.resolve(subtitle.finalPath!)).exists(),
        isTrue,
      );
      expect(await File(guessedTarget).exists(), isFalse);
    },
  );

  test(
    'scrape never falls back to a same-title unrelated local work',
    () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);
      const String jobId = 'exact-scrape-path-job';
      // P1 起 scrape 阶段只对带 MAL/TMDB 规范身份的任务运行；本用例守的是
      // 「身份确认后也绝不按标题回退映射」，故显式带上 MAL 身份。
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.scrape,
        identityJson: encodeVideoMediaReference(_confirmedReference()),
      );
      await environment.database.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: const Value<String>('video/unrelated-show'),
          title: const Value<String>('Show'),
          videoPath: Value<StoredPath?>(
            rootRegistry.toStored(p.join(environment.root.path, 'Other.mkv')),
          ),
          sourceId: Value<int?>(environment.sourceId),
        ),
      );
      final int now = DateTime.now().millisecondsSinceEpoch;
      await environment.database.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: jobId,
          backendFileIndex: const Value<int?>(0),
          originalRelativePath: 'Missing.mkv',
          currentRelativePath: 'Missing.mkv',
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(
              p.join(environment.root.path, 'Missing.mkv'),
            ),
          ),
          kind: const Value<String>('video'),
          status: const Value<String>(VideoDownloadJobFileStatus.imported),
          createdAt: now,
          updatedAt: now,
        ),
      );

      environment.service.wake();
      final VideoDownloadJobRow job = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
      );

      // 导入路径在库里根本没有行：报的是「不在视频库里」而不是笼统的映射失败。
      expect(job.lastError, contains('missing from the video library'));
      expect(job.lastError, contains('Missing.mkv'));
    },
  );

  for (final bool legacyAniDb in <bool>[false, true]) {
    test(
      'a scrape-stage job without a MAL/TMDB identity completes instead of '
      'getting pinned on needsAttention (legacy AniDB: $legacyAniDb)',
      () async {
        final _PipelineEnvironment environment =
            await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
        addTearDown(environment.close);
        const String jobId = 'anilist-only-scrape-job';
        // insertJob 默认身份是 anilist:100 —— 修前它会被强制模糊刮到歧义卡死。
        await environment.insertJob(
          jobId: jobId,
          stage: VideoDownloadJobStage.scrape,
          identityJson: legacyAniDb
              ? encodeVideoMediaReference(
                  VideoMediaReference(
                    providerId: 'anidb',
                    mediaId: '42',
                    anidbId: 42,
                    mediaKind: VideoMetadataMediaKind.tv,
                    discoveryCategory: VideoDiscoveryCategory.anime,
                    title: 'Show',
                  ),
                )
              : null,
        );

        environment.service.wake();
        await _waitForJob(
          environment.database,
          jobId,
          (VideoDownloadJobRow row) =>
              row.lifecycle == VideoDownloadJobLifecycle.completed,
        );
      },
    );
  }

  for (final VideoMetadataProviderKind provider in <VideoMetadataProviderKind>[
    VideoMetadataProviderKind.mal,
    VideoMetadataProviderKind.tmdb,
  ]) {
    for (final VideoMetadataMediaKind kind in VideoMetadataMediaKind.values) {
      test(
        'enqueue snapshot passes confirmed ${provider.name} ${kind.name} lookup',
        () async {
          final _RecordingMetadataProvider recorder =
              _RecordingMetadataProvider(provider);
          final _PipelineEnvironment environment =
              await _PipelineEnvironment.create(
                backend: _FakeTorrentBackend(),
                metadataProvider: recorder,
              );
          addTearDown(environment.close);
          const String jobId = 'confirmed-scrape-job';
          await environment.insertJob(
            jobId: jobId,
            stage: VideoDownloadJobStage.scrape,
            mediaKind: kind.name,
            identityJson: encodeVideoMediaReference(
              _confirmedReference(provider: provider, kind: kind),
            ),
          );
          final String videoPath = p.join(environment.root.path, 'Show.mkv');
          await environment.database.upsertVideoBook(
            VideoBooksCompanion(
              bookUid: const Value<String>('video/anidb-show'),
              title: const Value<String>('Show'),
              videoPath: Value<StoredPath?>(rootRegistry.toStored(videoPath)),
              sourceId: Value<int?>(environment.sourceId),
            ),
          );
          final int now = DateTime.now().millisecondsSinceEpoch;
          await environment.database.upsertVideoDownloadJobFile(
            VideoDownloadJobFilesCompanion.insert(
              jobId: jobId,
              backendFileIndex: const Value<int?>(0),
              originalRelativePath: 'Show.mkv',
              currentRelativePath: 'Show.mkv',
              finalAbsolutePath: Value<StoredPath?>(
                rootRegistry.toStoredNullable(videoPath),
              ),
              kind: const Value<String>('video'),
              status: const Value<String>(VideoDownloadJobFileStatus.imported),
              createdAt: now,
              updatedAt: now,
            ),
          );

          environment.service.wake();
          final VideoDownloadJobRow job = await _waitForJob(
            environment.database,
            jobId,
            (VideoDownloadJobRow row) =>
                row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
          );

          expect(job.lastError, contains('recorded confirmed lookup'));
          expect(recorder.lookups, hasLength(1));
          expect(recorder.lookups.single.provider, provider);
          expect(recorder.lookups.single.externalId, '42');
          expect(recorder.lookups.single.mediaKind, kind);
          expect(recorder.searchCalls, 0);
        },
      );
    }
  }
  test('subscription import publishes a per-work episode update with frame, '
      'release info and published time', () async {
    final _RecordingUpdateFeed feed = _RecordingUpdateFeed();
    final List<String> extracted = <String>[];
    final Directory frames = await Directory.systemTemp.createTemp(
      'fushi-episode-frames-',
    );
    addTearDown(() => frames.delete(recursive: true));
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: _FakeTorrentBackend(),
      updateFeed: feed,
      coverExtractor:
          ({
            required String videoPath,
            required String bookUid,
            double atSeconds = 10.0,
          }) async {
            extracted.add(videoPath);
            final File frame = File(
              p.join(frames.path, '${bookUid.replaceAll('/', '_')}.jpg'),
            );
            await frame.create(recursive: true);
            return frame.path;
          },
    );
    addTearDown(environment.close);
    const String jobId = 'subscription-episode-job';
    await environment.insertJob(
      jobId: jobId,
      stage: VideoDownloadJobStage.import,
    );
    await environment.database.updateVideoDownloadJob(
      jobId,
      const VideoDownloadJobsCompanion(
        resourceTitle: Value<String?>(
          '[SubsPlease] Show - 02 (1080p) [A1B2C3D4].mkv',
        ),
      ),
    );
    const int publishedAt = 1_760_000_000_000;
    await environment.database.upsertVideoDownloadSubscription(
      VideoDownloadSubscriptionsCompanion.insert(
        subscriptionId: 'sub-1',
        resourceProvider: 'nyaa:test-instance',
        mediaKind: 'tv',
        title: 'Show',
        searchQuery: 'Show',
        backendKind: 'embedded',
        fingerprint: _expectedIdentity.fingerprint,
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    await environment.database.upsertVideoDownloadSubscriptionItem(
      VideoDownloadSubscriptionItemsCompanion.insert(
        subscriptionId: 'sub-1',
        logicalItemKey: 's1e2',
        resourceProvider: 'nyaa:test-instance',
        selectedResourceId: 'release-1',
        title: 'Show - 02',
        season: const Value<int?>(1),
        episode: const Value<int?>(2),
        publishedAt: const Value<int?>(publishedAt),
        jobId: const Value<String?>(jobId),
        discoveredAt: 1,
        updatedAt: 1,
      ),
    );
    final int now = DateTime.now().millisecondsSinceEpoch;
    final String videoPath = p.join(
      environment.root.path,
      'Show (2026)',
      'Show S01E02.mkv',
    );
    await environment.database.upsertVideoDownloadJobFile(
      VideoDownloadJobFilesCompanion.insert(
        jobId: jobId,
        backendFileIndex: const Value<int?>(0),
        originalRelativePath: 'Show S01E02.mkv',
        currentRelativePath: 'Show S01E02.mkv',
        finalAbsolutePath: Value<StoredPath?>(
          rootRegistry.toStoredNullable(videoPath),
        ),
        kind: const Value<String>('video'),
        season: const Value<int?>(1),
        episode: const Value<int?>(2),
        status: const Value<String>(VideoDownloadJobFileStatus.organized),
        createdAt: now,
        updatedAt: now,
      ),
    );

    environment.service.wake();
    await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) =>
          row.lifecycle == VideoDownloadJobLifecycle.completed,
    );

    expect(feed.batches, hasLength(1));
    expect(feed.batches.single.kind, UpdateFeedKind.videoEpisode);
    final UpdateFeedDraft draft = feed.batches.single.drafts.single;
    expect(draft.title, 'Show');
    expect(draft.subtitle, 'S01E02 · 1080p · SubsPlease');
    expect(draft.publishedAt, publishedAt);
    expect(extracted, <String>[videoPath]);
    expect(draft.imagePath, isNotNull);
    expect(File(draft.imagePath!).existsSync(), isTrue);
    final Map<String, Object?> detail =
        jsonDecode(draft.detailJson!) as Map<String, Object?>;
    expect(draft.notificationGroup, 'collection:${detail['collectionId']}');
    expect(detail['imagePath'], draft.imagePath);
    expect(detail['publishedAt'], publishedAt);
    // 跨设备认同一集：作品的外部身份 + 季 / 集，随任务的元数据身份走。
    final VideoDownloadJobRow job = (await environment.database
        .getVideoDownloadJob(jobId))!;
    expect(
      detail[kNoticeDetailWorkKey],
      noticeEpisodeWork(
        provider: job.metadataProvider,
        externalId: job.externalId,
        season: 1,
        episode: 2,
      ),
    );
    expect(detail[kNoticeDetailWorkKey], isNotNull);
    // 抽的那帧顺手就是这集的书架封面。
    final VideoBookRow? book = await environment.database.getVideoBookByBookUid(
      detail['bookUid'] as String,
    );
    expect(rootRegistry.resolveNullable(book?.coverPath), draft.imagePath);
  });

  test(
    'a single confirmed tv episode imported by the pipeline maps back to its '
    'managed source for scraping',
    () async {
      // 用户 2026-09-21：视频发现下载单集番剧，下载完成后报「Imported media could
      // not be mapped exactly back to its managed source」。import 建的是单成员
      // 播放列表，scrape 阶段必须仍能按导入路径找回这部作品。
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);
      const String jobId = 'single-episode-scrape-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.import,
        identityJson: encodeVideoMediaReference(_confirmedReference()),
      );
      final int now = DateTime.now().millisecondsSinceEpoch;
      final String videoPath = p.join(
        environment.root.path,
        'Show (2026)',
        '[Group] Show - 07 [WebRip 1080p HEVC-10bit AAC ASSx2].mkv',
      );
      await File(videoPath).create(recursive: true);
      await environment.database.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: jobId,
          backendFileIndex: const Value<int?>(0),
          originalRelativePath: p.basename(videoPath),
          currentRelativePath: p.basename(videoPath),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(videoPath),
          ),
          kind: const Value<String>('video'),
          season: const Value<int?>(1),
          episode: const Value<int?>(7),
          status: const Value<String>(VideoDownloadJobFileStatus.organized),
          createdAt: now,
          updatedAt: now,
        ),
      );

      environment.service.wake();
      // 测试环境没有 MAL/TMDB provider：能走到「主资料源不可用」就证明路径映射
      // 成功、lookup 进了协调器；「mapped exactly」才是这条 bug。
      final VideoDownloadJobRow job = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.needsAttention ||
            row.lifecycle == VideoDownloadJobLifecycle.completed,
      );
      expect(job.stage, VideoDownloadJobStage.scrape);
      expect(job.lastError, isNot(contains('mapped exactly')));
    },
  );

  test('a confirmed episode indexed first under another source is re-owned by '
      'the managed source and scraped', () async {
    // 扫描器（重叠来源 / 竞态）抢先按别的来源建了这一集的行：文件物理上就在
    // 托管来源根目录里，scrape 阶段按托管来源收口归属，而不是「映射不回来源」。
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: _FakeTorrentBackend(),
    );
    addTearDown(environment.close);
    final int otherSourceId = await environment.database.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Overlapping library',
        mediaKind: 'video',
        rootPath: environment.root.parent.path,
        createdAt: 1,
      ),
    );
    const String jobId = 'foreign-source-scrape-job';
    await environment.insertJob(
      jobId: jobId,
      stage: VideoDownloadJobStage.scrape,
      identityJson: encodeVideoMediaReference(_confirmedReference()),
    );
    final String videoPath = p.join(
      environment.root.path,
      'Show (2026)',
      'Show S01E07.mkv',
    );
    await environment.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('video/show-s01e07'),
        title: const Value<String>('Show S01E07'),
        videoPath: Value<StoredPath?>(rootRegistry.toStored(videoPath)),
        sourceId: Value<int?>(otherSourceId),
      ),
    );
    final int now = DateTime.now().millisecondsSinceEpoch;
    await environment.database.upsertVideoDownloadJobFile(
      VideoDownloadJobFilesCompanion.insert(
        jobId: jobId,
        backendFileIndex: const Value<int?>(0),
        originalRelativePath: 'Show S01E07.mkv',
        currentRelativePath: 'Show S01E07.mkv',
        finalAbsolutePath: Value<StoredPath?>(
          rootRegistry.toStoredNullable(videoPath),
        ),
        kind: const Value<String>('video'),
        status: const Value<String>(VideoDownloadJobFileStatus.imported),
        createdAt: now,
        updatedAt: now,
      ),
    );

    environment.service.wake();
    final VideoDownloadJobRow job = await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) =>
          row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
    );
    // 测试环境没有 MAL/TMDB provider：走到「主资料源不可用」= 映射成功。
    expect(job.lastError, isNot(contains('mapped exactly')));
    expect(job.lastError?.toLowerCase(), contains('mal'));
    final VideoBookRow book = (await environment.database.getVideoBookByBookUid(
      'video/show-s01e07',
    ))!;
    expect(book.sourceId, environment.sourceId);
  });

  test('scrape failing only because the metadata provider returned 504 is '
      'retried with backoff instead of parking on needsAttention', () async {
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: _FakeTorrentBackend(),
      metadataProvider: _GatewayTimeoutMalProvider(),
    );
    addTearDown(environment.close);
    const String jobId = 'transient-scrape-job';
    await environment.insertJob(
      jobId: jobId,
      stage: VideoDownloadJobStage.scrape,
      identityJson: encodeVideoMediaReference(_confirmedReference()),
    );
    final String videoPath = p.join(
      environment.root.path,
      'Show (2026)',
      'Show S01E01.mkv',
    );
    await environment.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('video/show-s01e01'),
        title: const Value<String>('Show S01E01'),
        videoPath: Value<StoredPath?>(rootRegistry.toStored(videoPath)),
        sourceId: Value<int?>(environment.sourceId),
      ),
    );
    final int now = DateTime.now().millisecondsSinceEpoch;
    await environment.database.upsertVideoDownloadJobFile(
      VideoDownloadJobFilesCompanion.insert(
        jobId: jobId,
        backendFileIndex: const Value<int?>(0),
        originalRelativePath: 'Show S01E01.mkv',
        currentRelativePath: 'Show S01E01.mkv',
        finalAbsolutePath: Value<StoredPath?>(
          rootRegistry.toStoredNullable(videoPath),
        ),
        kind: const Value<String>('video'),
        status: const Value<String>(VideoDownloadJobFileStatus.imported),
        createdAt: now,
        updatedAt: now,
      ),
    );

    environment.service.wake();
    final VideoDownloadJobRow job = await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) =>
          row.lifecycle == VideoDownloadJobLifecycle.needsAttention ||
          row.attemptCount > 0,
    );
    expect(
      job.lifecycle,
      VideoDownloadJobLifecycle.active,
      reason: '${job.lastError}',
    );
    expect(job.stage, VideoDownloadJobStage.scrape);
    expect(job.attemptCount, 1);
    expect(job.nextAttemptAt, isNotNull);
    expect(job.lastError, contains('504'));
  });

  test('provider still 504 on the last attempt: the download completes and '
      'the scrape is left to the library backfill (not failed)', () async {
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: _FakeTorrentBackend(),
      metadataProvider: _GatewayTimeoutMalProvider(),
    );
    addTearDown(environment.close);
    const String jobId = 'transient-scrape-exhausted-job';
    await environment.insertJob(
      jobId: jobId,
      stage: VideoDownloadJobStage.scrape,
      identityJson: encodeVideoMediaReference(_confirmedReference()),
    );
    final VideoDownloadJobRow inserted = (await environment.database
        .getVideoDownloadJob(jobId))!;
    await (environment.database.update(
      environment.database.videoDownloadJobs,
    )..where((tbl) => tbl.jobId.equals(jobId))).write(
      VideoDownloadJobsCompanion(
        attemptCount: Value<int>(inserted.maxAttempts - 1),
      ),
    );
    final String videoPath = p.join(
      environment.root.path,
      'Show (2026)',
      'Show S01E01.mkv',
    );
    await environment.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('video/show-s01e01'),
        title: const Value<String>('Show S01E01'),
        videoPath: Value<StoredPath?>(rootRegistry.toStored(videoPath)),
        sourceId: Value<int?>(environment.sourceId),
      ),
    );
    final int now = DateTime.now().millisecondsSinceEpoch;
    await environment.database.upsertVideoDownloadJobFile(
      VideoDownloadJobFilesCompanion.insert(
        jobId: jobId,
        backendFileIndex: const Value<int?>(0),
        originalRelativePath: 'Show S01E01.mkv',
        currentRelativePath: 'Show S01E01.mkv',
        finalAbsolutePath: Value<StoredPath?>(
          rootRegistry.toStoredNullable(videoPath),
        ),
        kind: const Value<String>('video'),
        status: const Value<String>(VideoDownloadJobFileStatus.imported),
        createdAt: now,
        updatedAt: now,
      ),
    );

    environment.service.wake();
    final VideoDownloadJobRow job = await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) =>
          row.lifecycle != VideoDownloadJobLifecycle.active,
    );
    expect(
      job.lifecycle,
      VideoDownloadJobLifecycle.completed,
      reason: '${job.lastError}',
    );
  });

  test('a confirmed download into a folder-grouped source completes without '
      'a metadata scrape', () async {
    // 「按文件夹」来源只整理不刮削：计划器对它恒空，之前会把每条带身份的任务
    // 都报成「映射不回来源」。
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: _FakeTorrentBackend(),
    );
    addTearDown(environment.close);
    await (environment.database.update(
      environment.database.mediaSources,
    )..where((tbl) => tbl.id.equals(environment.sourceId))).write(
      const MediaSourcesCompanion(videoGroupingMode: Value<String>('folder')),
    );
    const String jobId = 'folder-mode-scrape-job';
    await environment.insertJob(
      jobId: jobId,
      stage: VideoDownloadJobStage.scrape,
      identityJson: encodeVideoMediaReference(_confirmedReference()),
    );
    final String videoPath = p.join(environment.root.path, 'Show S01E07.mkv');
    await environment.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('video/folder-show'),
        title: const Value<String>('Show S01E07'),
        videoPath: Value<StoredPath?>(rootRegistry.toStored(videoPath)),
        sourceId: Value<int?>(environment.sourceId),
      ),
    );
    final int now = DateTime.now().millisecondsSinceEpoch;
    await environment.database.upsertVideoDownloadJobFile(
      VideoDownloadJobFilesCompanion.insert(
        jobId: jobId,
        backendFileIndex: const Value<int?>(0),
        originalRelativePath: 'Show S01E07.mkv',
        currentRelativePath: 'Show S01E07.mkv',
        finalAbsolutePath: Value<StoredPath?>(
          rootRegistry.toStoredNullable(videoPath),
        ),
        kind: const Value<String>('video'),
        status: const Value<String>(VideoDownloadJobFileStatus.imported),
        createdAt: now,
        updatedAt: now,
      ),
    );

    environment.service.wake();
    final VideoDownloadJobRow job = await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) =>
          row.lifecycle == VideoDownloadJobLifecycle.completed ||
          row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
    );
    expect(
      job.lifecycle,
      VideoDownloadJobLifecycle.completed,
      reason: '${job.lastError}',
    );
  });

  test(
    'manual (non-subscription) import publishes no episode update',
    () async {
      final _RecordingUpdateFeed feed = _RecordingUpdateFeed();
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: _FakeTorrentBackend(),
            updateFeed: feed,
            coverExtractor:
                ({
                  required String videoPath,
                  required String bookUid,
                  double atSeconds = 10.0,
                }) async =>
                    fail('manual import must not extract a notification frame'),
          );
      addTearDown(environment.close);
      const String jobId = 'manual-episode-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.import,
      );
      final int now = DateTime.now().millisecondsSinceEpoch;
      await environment.database.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: jobId,
          backendFileIndex: const Value<int?>(0),
          originalRelativePath: 'Show S01E02.mkv',
          currentRelativePath: 'Show S01E02.mkv',
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(
              p.join(environment.root.path, 'Show S01E02.mkv'),
            ),
          ),
          kind: const Value<String>('video'),
          season: const Value<int?>(1),
          episode: const Value<int?>(2),
          status: const Value<String>(VideoDownloadJobFileStatus.organized),
          createdAt: now,
          updatedAt: now,
        ),
      );

      environment.service.wake();
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.completed,
      );
      expect(feed.batches, isEmpty);
    },
  );

  group('subscriptionReleaseLabel', () {
    test('picks resolution and leading group, ignores hash brackets', () {
      expect(
        VideoDownloadPipelineService.subscriptionReleaseLabel(
          '[SubsPlease] Show - 02 (1080p) [A1B2C3D4].mkv',
        ),
        '1080p · SubsPlease',
      );
      expect(
        VideoDownloadPipelineService.subscriptionReleaseLabel(
          '[A1B2C3D4] Show 02 720P',
        ),
        '720P',
      );
      expect(
        VideoDownloadPipelineService.subscriptionReleaseLabel(
          '[1080p][Group] Show - 01',
        ),
        '1080p',
        reason: '首方括号就是分辨率时不当字幕组，否则副标题「1080p · 1080p」',
      );
      expect(
        VideoDownloadPipelineService.subscriptionReleaseLabel('Show 02'),
        isNull,
      );
      expect(
        VideoDownloadPipelineService.subscriptionReleaseLabel(null),
        isNull,
      );
    });
  });

  test('a multi-movie torrent imports every standalone movie with its own '
      'title (BUG-2007)', () async {
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: _FakeTorrentBackend(),
    );
    addTearDown(environment.close);
    const String jobId = 'multi-movie-import-job';
    await environment.insertJob(
      jobId: jobId,
      stage: VideoDownloadJobStage.import,
      mediaKind: VideoMetadataMediaKind.movie.name,
    );
    final int now = DateTime.now().millisecondsSinceEpoch;
    // 故意让主片（最大文件）排在最后：主片判据是体积（与组织器抬正片一致），
    // 谁排在 files.first 不作数。
    final List<List<Object>> entries = <List<Object>>[
      <Object>['[A] Suzume [1080p].mkv', 150, 0],
      <Object>['[B] Suzume [720p].mkv', 140, 1],
      <Object>['[C] Aoi Hana [1080p].mkv', 130, 2],
      <Object>['Show (2026)/Show (2026).mkv', 200, 3],
    ];
    for (final List<Object> entry in entries) {
      final String rel = entry[0] as String;
      await environment.database.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: jobId,
          backendFileIndex: Value<int?>(entry[2] as int),
          originalRelativePath: rel,
          currentRelativePath: rel,
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(
              p.joinAll(<String>[environment.root.path, ...rel.split('/')]),
            ),
          ),
          kind: const Value<String>('video'),
          sizeBytes: Value<int?>(entry[1] as int),
          status: const Value<String>(VideoDownloadJobFileStatus.organized),
          createdAt: now,
          updatedAt: now,
        ),
      );
    }

    environment.service.wake();
    // 默认身份是 anilist:100（无 MAL/TMDB）→ import 后直接完成（P1 契约）。
    await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) =>
          row.lifecycle == VideoDownloadJobLifecycle.completed,
    );

    final List<VideoBookRow> books = await environment.database.allVideoBooks();
    expect(books, hasLength(4));
    // 主片（最大文件）沿用 job.title；解析标题唯一的并列正片用解析结果；
    // 前編/後編 式的解析撞名退回整理后文件名——有损解析绝不承担唯一性。
    expect(books.map((VideoBookRow book) => book.title).toSet(), <String>{
      'Show',
      'Aoi Hana',
      '[A] Suzume [1080p]',
      '[B] Suzume [720p]',
    });
  });

  test(
    'a pack with a sibling work imports it as its own collection, outside the '
    'job collection (kg41f2PGdC)',
    () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);
      const String jobId = 'sibling-work-import-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.import,
        releasePayload: const SiblingWorksReleasePayload(),
      );
      final int now = DateTime.now().millisecondsSinceEpoch;
      const String sequelDir =
          '[VCB-Studio] Yama no Susume Next Summit [1080p]';
      // 本作分集有集号；同包续作是「剧集任务 + video + 无集号」（整理器的并列作品）。
      final List<List<Object?>> rows = <List<Object?>>[
        // rel, season, episode, index
        <Object?>['Show/Season 01/Show - S01E01.mkv', 1, 1, 0],
        <Object?>['Show/Season 01/Show - S01E02.mkv', 1, 2, 1],
        <Object?>[
          'Show/$sequelDir/Yama no Susume Next Summit [01].mkv',
          null,
          null,
          2,
        ],
        <Object?>[
          'Show/$sequelDir/Yama no Susume Next Summit [02].mkv',
          null,
          null,
          3,
        ],
      ];
      for (final List<Object?> row in rows) {
        final String rel = row[0]! as String;
        await environment.database.upsertVideoDownloadJobFile(
          VideoDownloadJobFilesCompanion.insert(
            jobId: jobId,
            backendFileIndex: Value<int?>(row[3]! as int),
            originalRelativePath: rel,
            currentRelativePath: rel,
            finalAbsolutePath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(
                p.joinAll(<String>[environment.root.path, ...rel.split('/')]),
              ),
            ),
            kind: const Value<String>('video'),
            season: Value<int?>(row[1] as int?),
            episode: Value<int?>(row[2] as int?),
            sizeBytes: const Value<int?>(100),
            status: const Value<String>(VideoDownloadJobFileStatus.organized),
            createdAt: now,
            updatedAt: now,
          ),
        );
      }

      environment.service.wake();
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.completed,
      );

      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(jobId))!;
      final List<VideoBookRow> books = await environment.database
          .allVideoBooks();
      expect(books, hasLength(4));
      final Map<String, String> uidByName = <String, String>{
        for (final VideoBookRow book in books)
          p.basename(rootRegistry.localPathOrEmpty(book.videoPath)):
              book.bookUid,
      };
      final Set<String> jobMembers = <String>{
        for (final MediaCollectionItemRow item
            in await environment.database.getCollectionItems(job.collectionId!))
          item.entryKey,
      };
      // 任务合集只含本作两集，续作不冒充本作分集。
      expect(jobMembers, <String>{
        uidByName['Show - S01E01.mkv']!,
        uidByName['Show - S01E02.mkv']!,
      });
      // 续作按源目录单独成合集。
      final MediaCollectionRow sequel =
          (await environment.database.getAllMediaCollections()).singleWhere(
            (MediaCollectionRow c) => c.name == sequelDir,
          );
      expect(
        <String>{
          for (final MediaCollectionItemRow item
              in await environment.database.getCollectionItems(sequel.id))
            item.entryKey,
        },
        <String>{
          uidByName['Yama no Susume Next Summit [01].mkv']!,
          uidByName['Yama no Susume Next Summit [02].mkv']!,
        },
      );
      expect(
        (await environment.database.getVideoDownloadJobFiles(
          jobId,
        )).map((VideoDownloadJobFileRow f) => f.status).toSet(),
        <String>{VideoDownloadJobFileStatus.imported},
      );
    },
  );

  test('movie subtitle search only targets the main movie; sibling standalone '
      'movies wait for their own identities (BUG-2007)', () async {
    final Uint8List subtitleBytes = Uint8List.fromList(<int>[49, 10, 50, 10]);
    final _FakeSubtitleProvider subtitleProvider = _FakeSubtitleProvider(
      bytes: subtitleBytes,
    );
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: _FakeTorrentBackend(),
      subtitleProvider: subtitleProvider,
    );
    addTearDown(environment.close);
    const String jobId = 'multi-movie-subtitle-job';
    await environment.insertJob(
      jobId: jobId,
      stage: VideoDownloadJobStage.subtitle,
      mediaKind: VideoMetadataMediaKind.movie.name,
    );
    final Directory movieDir = Directory(
      p.join(environment.root.path, 'Show (2026)'),
    );
    await movieDir.create(recursive: true);
    final File main = File(p.join(movieDir.path, 'Show (2026).mkv'));
    await main.writeAsBytes(<int>[0, 1, 2, 3], flush: true);
    final File sibling = File(p.join(movieDir.path, 'Zoku Show.mkv'));
    await sibling.writeAsBytes(<int>[0, 1], flush: true);
    final int now = DateTime.now().millisecondsSinceEpoch;
    // 并列正片故意排在前面；主片 = 最大 sizeBytes。
    await environment.database.upsertVideoDownloadJobFile(
      VideoDownloadJobFilesCompanion.insert(
        jobId: jobId,
        backendFileIndex: const Value<int?>(0),
        originalRelativePath: 'Zoku Show.mkv',
        currentRelativePath: 'Zoku Show.mkv',
        finalAbsolutePath: Value<StoredPath?>(
          rootRegistry.toStoredNullable(sibling.path),
        ),
        kind: const Value<String>('video'),
        sizeBytes: const Value<int?>(100),
        status: const Value<String>(VideoDownloadJobFileStatus.organized),
        createdAt: now,
        updatedAt: now,
      ),
    );
    await environment.database.upsertVideoDownloadJobFile(
      VideoDownloadJobFilesCompanion.insert(
        jobId: jobId,
        backendFileIndex: const Value<int?>(1),
        originalRelativePath: 'Show (2026).mkv',
        currentRelativePath: 'Show (2026).mkv',
        finalAbsolutePath: Value<StoredPath?>(
          rootRegistry.toStoredNullable(main.path),
        ),
        kind: const Value<String>('video'),
        sizeBytes: const Value<int?>(400),
        status: const Value<String>(VideoDownloadJobFileStatus.organized),
        createdAt: now,
        updatedAt: now,
      ),
    );

    environment.service.wake();
    await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) =>
          row.lifecycle == VideoDownloadJobLifecycle.completed,
    );

    // 只搜了主片一次：并列正片拿 job 身份去搜只会装上主片的字幕，必须留给
    // 刮削后按各自规范身份的补齐链路。
    expect(subtitleProvider.searchCalls, 1);
    final List<VideoDownloadJobFileRow> files = await environment.database
        .getVideoDownloadJobFiles(jobId);
    final int mainFileId = files
        .singleWhere(
          (VideoDownloadJobFileRow row) =>
              row.originalRelativePath == 'Show (2026).mkv',
        )
        .id;
    for (final VideoDownloadJobSubtitleRow row
        in await environment.database.getVideoDownloadJobSubtitles(jobId)) {
      expect(row.jobFileId, mainFileId);
    }
  });

  test('a multi-movie scrape binds the confirmed identity to the main movie '
      'instead of dropping it (BUG-2007)', () async {
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: _FakeTorrentBackend(),
    );
    addTearDown(environment.close);
    const String jobId = 'multi-movie-scrape-job';
    await environment.insertJob(
      jobId: jobId,
      stage: VideoDownloadJobStage.scrape,
      mediaKind: VideoMetadataMediaKind.movie.name,
      identityJson: encodeVideoMediaReference(_confirmedReference()),
    );
    final String mainPath = p.join(environment.root.path, 'Show Main.mkv');
    final String siblingPath = p.join(environment.root.path, 'Zoku Show.mkv');
    await environment.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('video/multi-main'),
        title: const Value<String>('Show Main'),
        videoPath: Value<StoredPath?>(rootRegistry.toStored(mainPath)),
        sourceId: Value<int?>(environment.sourceId),
      ),
    );
    await environment.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('video/multi-sibling'),
        title: const Value<String>('Zoku Show'),
        videoPath: Value<StoredPath?>(rootRegistry.toStored(siblingPath)),
        sourceId: Value<int?>(environment.sourceId),
      ),
    );
    final int now = DateTime.now().millisecondsSinceEpoch;
    await environment.database.upsertVideoDownloadJobFile(
      VideoDownloadJobFilesCompanion.insert(
        jobId: jobId,
        backendFileIndex: const Value<int?>(0),
        originalRelativePath: 'Zoku Show.mkv',
        currentRelativePath: 'Zoku Show.mkv',
        finalAbsolutePath: Value<StoredPath?>(
          rootRegistry.toStoredNullable(siblingPath),
        ),
        kind: const Value<String>('video'),
        sizeBytes: const Value<int?>(100),
        status: const Value<String>(VideoDownloadJobFileStatus.imported),
        createdAt: now,
        updatedAt: now,
      ),
    );
    await environment.database.upsertVideoDownloadJobFile(
      VideoDownloadJobFilesCompanion.insert(
        jobId: jobId,
        backendFileIndex: const Value<int?>(1),
        originalRelativePath: 'Show Main.mkv',
        currentRelativePath: 'Show Main.mkv',
        finalAbsolutePath: Value<StoredPath?>(
          rootRegistry.toStoredNullable(mainPath),
        ),
        kind: const Value<String>('video'),
        sizeBytes: const Value<int?>(400),
        status: const Value<String>(VideoDownloadJobFileStatus.imported),
        createdAt: now,
        updatedAt: now,
      ),
    );

    environment.service.wake();
    // 首版实现把多作品批次直接 complete——用户在下载确认时选定的 MAL/TMDB 身份
    // 被静默丢弃。现在必须绑给主片所在作品并真正进入刮削：测试环境没有可用
    // MAL/TMDB provider，coordinator 对已确认身份 fail closed，报「主资料源不可
    // 用」即证明 lookup 进了管线而不是被丢掉。
    final VideoDownloadJobRow job = await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) =>
          row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
    );
    expect(job.lastError?.toLowerCase(), contains('mal'));
  });

  test(
    'a movie job holding a multi-episode pack is reclassified to tv and '
    'imported as one collection with per-episode titles (BUG-2760)',
    () async {
      // 用户生产库原样：TMDB 电影身份 + 12 集合集包（这里取 3 集足以复现）。
      // 修前：最大一集成「电影正片」，其余进 Extras、不入库。
      final List<TorrentFileEntry> pack = <TorrentFileEntry>[
        for (int episode = 1; episode <= 3; episode++)
          TorrentFileEntry(
            name:
                '[Karin] Yanisuu - 0$episode '
                '[ABEMA Early Release][WEB-DL 1080p AVC-8bit AAC].mkv',
            size: episode == 2 ? 900 : 700,
            progress: 1,
            index: episode - 1,
          ),
      ];
      final _FakeTorrentBackend backend = _FakeTorrentBackend(files: pack);
      late _PipelineEnvironment environment;
      late Directory downloadDirectory;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: backend,
          identity: _expectedIdentity,
          pathMappings: <VideoDownloadPathMapping>[
            VideoDownloadPathMapping(
              remoteRoot: '/downloads',
              localRoot: downloadDirectory.path,
            ),
            VideoDownloadPathMapping(
              remoteRoot: '/media',
              localRoot: environment.root.path,
            ),
          ],
        ),
      );
      addTearDown(environment.close);
      downloadDirectory = Directory(p.join(environment.root.path, 'incoming'));
      await downloadDirectory.create(recursive: true);
      const String jobId = 'movie-identity-episode-pack-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.organize,
        observedSavePath: '/downloads',
        subtitlePolicy: VideoDownloadSubtitlePolicy.none,
        mediaKind: VideoMetadataMediaKind.movie.name,
        identityJson: encodeVideoMediaReference(
          VideoMediaReference(
            providerId: 'tmdb',
            mediaId: '1749852',
            mediaKind: VideoMetadataMediaKind.movie,
            discoveryCategory: VideoDiscoveryCategory.movie,
            title: 'Show',
            year: 2026,
            tmdbId: 1749852,
          ),
        ),
      );
      final int now = DateTime.now().millisecondsSinceEpoch;
      for (final TorrentFileEntry file in pack) {
        await environment.database.upsertVideoDownloadJobFile(
          VideoDownloadJobFilesCompanion.insert(
            jobId: jobId,
            backendFileIndex: Value<int?>(file.index),
            originalRelativePath: file.name,
            currentRelativePath: file.name,
            sizeBytes: Value<int?>(file.size),
            status: const Value<String>(VideoDownloadJobFileStatus.downloaded),
            createdAt: now,
            updatedAt: now,
          ),
        );
      }

      environment.service.wake();
      // 电影命名空间的 TMDB id 不能当剧集身份：改判后丢弃，任务 import 后直接
      // 完成（交给媒体库自动识别），而不是拿 /tv/1749852 去刮一部别的剧。
      final VideoDownloadJobRow completed = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.completed,
      );

      expect(completed.mediaKind, VideoMetadataMediaKind.tv.name);
      expect(completed.collectionId, isNotNull);
      final List<VideoDownloadJobFileRow> files = await environment.database
          .getVideoDownloadJobFiles(jobId);
      expect(
        files.map((VideoDownloadJobFileRow row) => row.kind),
        everyElement('video'),
      );
      expect(
        files.map((VideoDownloadJobFileRow row) => row.targetRelativePath),
        everyElement(contains('/Season 01/')),
      );
      final List<VideoBookRow> books = await environment.database
          .allVideoBooks();
      expect(books.map((VideoBookRow book) => book.title).toSet(), <String>{
        'Show - S01E01',
        'Show - S01E02',
        'Show - S01E03',
      });
    },
  );

  test(
    'a tv job holding a single standalone feature is reclassified to a movie '
    'named after the file and drops the series identity (9Fpg5zXriP)',
    () async {
      // 用户原样：TV 版身份（tv · 2015，TMDB + MAL）配上单文件剧场版。修前整理
      // 抛 `unable to determine episode number`，任务卡在 needsAttention。
      const TorrentFileEntry feature = TorrentFileEntry(
        name:
            '[FFF-Kantai] Hibike! Euphonium - Chikai no Finale '
            '[BD][1080p-FLAC].mkv',
        size: 900,
        progress: 1,
        index: 0,
      );
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        files: <TorrentFileEntry>[feature],
      );
      late _PipelineEnvironment environment;
      late Directory downloadDirectory;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: backend,
          identity: _expectedIdentity,
          pathMappings: <VideoDownloadPathMapping>[
            VideoDownloadPathMapping(
              remoteRoot: '/downloads',
              localRoot: downloadDirectory.path,
            ),
            VideoDownloadPathMapping(
              remoteRoot: '/media',
              localRoot: environment.root.path,
            ),
          ],
        ),
      );
      addTearDown(environment.close);
      downloadDirectory = Directory(p.join(environment.root.path, 'incoming'));
      await downloadDirectory.create(recursive: true);
      const String jobId = 'tv-identity-standalone-feature-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.organize,
        observedSavePath: '/downloads',
        subtitlePolicy: VideoDownloadSubtitlePolicy.none,
        identityJson: encodeVideoMediaReference(
          VideoMediaReference(
            providerId: 'tmdb',
            mediaId: '62564',
            mediaKind: VideoMetadataMediaKind.tv,
            discoveryCategory: VideoDiscoveryCategory.anime,
            title: 'Show',
            year: 2015,
            season: 1,
            tmdbId: 62564,
            externalIds: const <String, String>{'mal': '27989'},
          ),
        ),
      );
      final int now = DateTime.now().millisecondsSinceEpoch;
      await environment.database.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: jobId,
          backendFileIndex: Value<int?>(feature.index),
          originalRelativePath: feature.name,
          currentRelativePath: feature.name,
          sizeBytes: Value<int?>(feature.size),
          status: const Value<String>(VideoDownloadJobFileStatus.downloaded),
          createdAt: now,
          updatedAt: now,
        ),
      );

      environment.service.wake();
      // 剧的 TMDB / MAL id 都描述 TV 版：改判后整份丢弃，任务 import 后直接完成
      // （交给媒体库自动识别），而不是拿 TV 版身份去刮剧场版。
      final VideoDownloadJobRow completed = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.completed,
      );

      expect(completed.mediaKind, VideoMetadataMediaKind.movie.name);
      expect(completed.title, 'Hibike! Euphonium - Chikai no Finale');
      expect(completed.year, isNull);
      expect(completed.season, isNull);
      expect(completed.collectionId, isNull);
      // 身份整份清掉（不像 BUG-2760 只丢 TMDB）：MAL / AniList 的剧集 id 留着，
      // 库内补刮照样会把剧场版绑回 TV 版。
      expect(completed.identityJson, isNull);
      expect(completed.metadataProvider, isNull);
      expect(completed.externalId, isNull);
      expect(videoDownloadJobConfirmedLookups(completed), isEmpty);
      final VideoDownloadJobFileRow file =
          (await environment.database.getVideoDownloadJobFiles(jobId)).single;
      expect(file.kind, 'video');
      expect(file.episode, isNull);
      expect(
        file.targetRelativePath,
        'Hibike! Euphonium - Chikai no Finale/'
        'Hibike! Euphonium - Chikai no Finale.mkv',
      );
      final List<VideoBookRow> books = await environment.database
          .allVideoBooks();
      expect(books.map((VideoBookRow book) => book.title), <String>[
        'Hibike! Euphonium - Chikai no Finale',
      ]);
    },
  );

  test(
    'retry resets an actionable job and wakes the persisted stage',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.3)],
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      const String jobId = 'retry-user-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );
      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(
          lifecycle: Value<String>(VideoDownloadJobLifecycle.failed),
          attemptCount: Value<int>(4),
          lastError: Value<String?>('temporary failure'),
          completedAt: Value<int?>(1),
        ),
      );

      await environment.service.retryJob(jobId);
      final VideoDownloadJobRow job = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.active &&
            row.claimedBy == null &&
            row.nextAttemptAt != null,
      );
      expect(job.stage, VideoDownloadJobStage.download);
      expect(job.attemptCount, 0);
      expect(job.lastError, isNull);
      expect(job.completedAt, isNull);
    },
  );

  test(
    'retry rewinds a missing embedded torrent and enqueues it again',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(pauseAdd: true);
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      const String jobId = 'retry-missing-embedded-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );
      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(
          lifecycle: Value<String>(VideoDownloadJobLifecycle.failed),
          attemptCount: Value<int>(6),
          lastError: Value<String?>(
            'Bad state: torrent is not visible in the original backend',
          ),
        ),
      );

      await environment.service.retryJob(jobId);
      await backend.addEntered.future;
      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(jobId))!;

      expect(job.stage, VideoDownloadJobStage.enqueue);
      expect(job.backendTaskId, isNull);
      expect(job.torrentHash, _torrentHash);
      expect(backend.addCalls, 1);
    },
  );

  test(
    'missing active embedded torrent is rewound and consumes retry budget',
    () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);
      const String jobId = 'active-missing-embedded-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );

      environment.service.wake();
      final VideoDownloadJobRow job = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.stage == VideoDownloadJobStage.enqueue && row.claimedBy == null,
      );

      expect(job.lifecycle, VideoDownloadJobLifecycle.active);
      expect(job.backendTaskId, isNull);
      // A rewind is a retry: it spends budget and stays diagnosable, so a task
      // the engine can never hold cannot loop forever while the UI shows an
      // eternally running job.
      expect(job.attemptCount, 1);
      expect(job.lastError, videoDownloadMissingBackendTaskError);
      expect(
        job.nextAttemptAt,
        greaterThan(DateTime.now().millisecondsSinceEpoch),
      );
    },
  );

  test(
    'an embedded task that never survives a rewind lap ends up failed',
    () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: _FakeTorrentBackend(),
            pollInterval: Duration.zero,
          );
      addTearDown(environment.close);
      const String jobId = 'never-holdable-embedded-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );

      // Every lap re-adds the torrent successfully and then finds it gone again;
      // re-entering the download stage must not refund the retry budget. A lap
      // reschedules itself, so each one needs a round of its own.
      final int laps = (await environment.database.getVideoDownloadJob(
        jobId,
      ))!.maxAttempts;
      for (int lap = 1; lap <= laps; lap++) {
        environment.service.wake();
        await _waitForJob(
          environment.database,
          jobId,
          (VideoDownloadJobRow row) =>
              row.attemptCount >= lap && row.claimedBy == null,
        );
      }
      final VideoDownloadJobRow job = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.failed,
      );

      expect(job.attemptCount, greaterThanOrEqualTo(job.maxAttempts));
      expect(job.lastError, videoDownloadMissingBackendTaskError);
      expect(job.nextAttemptAt, isNull);
      expect(job.claimedBy, isNull);
      expect(job.backendTaskId, isNull);
      expect(job.stage, VideoDownloadJobStage.enqueue);
      expect(environment.backend.addCalls, greaterThan(1));
    },
  );

  test(
    'delete never follows a backend path out of the observed save path',
    () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);
      final Directory savePath = Directory(
        p.join(environment.root.path, 'downloads'),
      );
      await savePath.create(recursive: true);
      final File inside = File(p.join(savePath.path, 'Show S01E01.mkv'));
      await inside.writeAsString('inside');
      final File outside = File(p.join(environment.root.path, 'private.mkv'));
      await outside.writeAsString('outside');

      const String jobId = 'escaping-backend-path-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
        observedSavePath: savePath.path,
      );
      // A backend controls these names verbatim. p.join drops its root for an
      // absolute second argument, so an unchecked join would delete both.
      for (final String name in <String>[
        'Show S01E01.mkv',
        '../private.mkv',
        outside.path,
        p.join(environment.root.path, 'private.mkv').replaceAll('/', r'\'),
      ]) {
        await environment.insertBackendFile(jobId: jobId, name: name);
      }

      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(jobId))!;
      await deletePersistedVideoDownloadJob(
        database: environment.database,
        job: job,
        deleteFiles: true,
        pathMappings: const <VideoDownloadPathMapping>[],
        backendTorrent: const VideoDownloadBackendTorrentFate.removed(),
      );

      expect(await outside.exists(), isTrue);
      expect(await inside.exists(), isFalse);
      expect(await environment.database.getVideoDownloadJob(jobId), isNull);
    },
  );

  // BUG-3539：外接远端 qBittorrent 的 observedSavePath 是它那台机器上的路径，
  // 任务删除必须经该配置档的路径映射换成本机路径再删，绝不把远端路径当本机路径。
  group('delete resolves the backend save path through the path mapping', () {
    const String remoteSavePath = '/fushi-remote-qb-test/downloads';

    Future<({_PipelineEnvironment environment, File local, String jobId})>
    seed() async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);
      final Directory mounted = Directory(
        p.join(environment.root.path, 'nas', 'downloads'),
      );
      await mounted.create(recursive: true);
      final File local = File(p.join(mounted.path, 'Show S01E01.mkv'));
      await local.writeAsString('payload');
      const String jobId = 'remote-qb-delete-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
        observedSavePath: remoteSavePath,
      );
      await environment.insertBackendFile(
        jobId: jobId,
        name: 'Show S01E01.mkv',
      );
      return (environment: environment, local: local, jobId: jobId);
    }

    test('mapped remote save path deletes the local mount file', () async {
      final seeded = await seed();
      final VideoDownloadJobRow job = (await seeded.environment.database
          .getVideoDownloadJob(seeded.jobId))!;
      await deletePersistedVideoDownloadJob(
        database: seeded.environment.database,
        job: job,
        deleteFiles: true,
        pathMappings: <VideoDownloadPathMapping>[
          VideoDownloadPathMapping(
            remoteRoot: remoteSavePath,
            localRoot: seeded.local.parent.path,
          ),
        ],
        backendTorrent: const VideoDownloadBackendTorrentFate.removed(),
      );
      expect(await seeded.local.exists(), isFalse);
      expect(
        await seeded.environment.database.getVideoDownloadJob(seeded.jobId),
        isNull,
      );
    });

    test(
      'unmapped remote save path is not interpreted as a local path',
      () async {
        final seeded = await seed();
        final VideoDownloadJobRow job = (await seeded.environment.database
            .getVideoDownloadJob(seeded.jobId))!;
        await deletePersistedVideoDownloadJob(
          database: seeded.environment.database,
          job: job,
          deleteFiles: true,
          pathMappings: const <VideoDownloadPathMapping>[],
          backendTorrent: const VideoDownloadBackendTorrentFate.removed(),
        );
        // 映射不到 → 这条兜底不走，本机文件不受牵连；任务行照样删除。
        expect(await seeded.local.exists(), isTrue);
        expect(
          await seeded.environment.database.getVideoDownloadJob(seeded.jobId),
          isNull,
        );
      },
    );
  });

  group('BUG-6799 删除任务只删本任务落位的文件', () {
    const String jobId = 'second-release-job';
    const String e01 = 'Show (2026)/Season 01/Show (2026) - S01E01.mkv';
    const String e02 = 'Show (2026)/Season 01/Show (2026) - S01E02.mkv';
    late _OnDiskTorrentBackend backend;
    late _PipelineEnvironment environment;

    String inLibrary(String relative) =>
        p.joinAll(<String>[environment.root.path, ...relative.split('/')]);

    /// 库里原有的一份（文件 + 条目）。
    Future<File> seedLibraryEpisode(String relative, String content) async {
      final File file = File(inLibrary(relative));
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
      await environment.database.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value<String>('video/$relative'),
          title: Value<String>(p.basename(relative)),
          videoPath: Value<StoredPath?>(rootRegistry.toStored(file.path)),
        ),
      );
      return file;
    }

    /// 下完、停在整理阶段的一条任务：[payload] 是种子里的文件（名字 → 内容）。
    Future<void> seedDownloadedJob(Map<String, String> payload) async {
      final Directory downloads = Directory(
        p.join(environment.root.path, 'incoming'),
      );
      await downloads.create(recursive: true);
      backend.savePath = downloads.path;
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.organize,
        observedSavePath: downloads.path,
        subtitlePolicy: VideoDownloadSubtitlePolicy.none,
      );
      final int now = DateTime.now().millisecondsSinceEpoch;
      for (final (int index, MapEntry<String, String> file)
          in payload.entries.indexed) {
        await File(
          p.join(downloads.path, file.key),
        ).writeAsString(file.value, flush: true);
        backend.names[index] = file.key;
        backend.sizes[index] = file.value.length;
        await environment.database.upsertVideoDownloadJobFile(
          VideoDownloadJobFilesCompanion.insert(
            jobId: jobId,
            backendFileIndex: Value<int?>(index),
            originalRelativePath: file.key,
            currentRelativePath: file.key,
            sizeBytes: Value<int?>(file.value.length),
            status: const Value<String>(VideoDownloadJobFileStatus.downloaded),
            createdAt: now,
            updatedAt: now,
          ),
        );
      }
    }

    Future<VideoDownloadJobRow> runUntilSettled() {
      environment.service.wake();
      return _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle != VideoDownloadJobLifecycle.active,
      );
    }

    Future<void> expectInLibrary(String relative, String content) async {
      expect(await File(inLibrary(relative)).readAsString(), content);
      expect(
        await environment.database.getVideoBookByBookUid('video/$relative'),
        isNotNull,
      );
    }

    setUp(() async {
      backend = _OnDiskTorrentBackend();
      environment = await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
    });

    test('整季包撞上库里已有的集：删失败任务只删自己下的，原有文件和条目都留着', () async {
      await seedLibraryEpisode(e02, 'original');
      await seedDownloadedJob(<String, String>{
        'Show.S01E01.mkv': 'pack one',
        'Show.S01E02.mkv': 'pack two!',
      });

      final VideoDownloadJobRow failed = await runUntilSettled();
      expect(failed.lifecycle, VideoDownloadJobLifecycle.needsAttention);
      expect(failed.lastError, contains('target already exists'));

      await environment.service.deleteJob(jobId, deleteFiles: true);

      await expectInLibrary(e02, 'original');
      for (final String name in backend.names.values) {
        expect(
          File(p.join(environment.root.path, 'incoming', name)).existsSync(),
          isFalse,
          reason: '本任务下的文件照删：$name',
        );
      }
      expect(await environment.database.getVideoDownloadJob(jobId), isNull);
    });

    test('库里原有的一份大小恰好相同：重试不把它认成自己的', () async {
      await seedLibraryEpisode(e01, 'AAAA');
      await seedDownloadedJob(<String, String>{'Show.S01E01.mkv': 'BBBB'});
      expect(
        (await runUntilSettled()).lifecycle,
        VideoDownloadJobLifecycle.needsAttention,
      );

      await environment.service.retryJob(jobId);
      final VideoDownloadJobRow retried = await runUntilSettled();
      expect(retried.lifecycle, VideoDownloadJobLifecycle.needsAttention);
      expect(retried.lastError, contains('target already exists'));

      await environment.service.deleteJob(jobId, deleteFiles: true);
      await expectInLibrary(e01, 'AAAA');
    });

    test('改名成功、挪动时才撞名：那个位置不算本任务的文件', () async {
      await seedDownloadedJob(<String, String>{'Show.S01E01.mkv': 'mine'});
      backend.beforeMoveStorage = () async {
        await seedLibraryEpisode(e01, 'original');
      };
      expect(
        (await runUntilSettled()).lifecycle,
        VideoDownloadJobLifecycle.needsAttention,
      );
      await environment.service.deleteJob(jobId, deleteFiles: true);
      await expectInLibrary(e01, 'original');
    });

    test('旧版本留下的失败任务（行上已写着别人的路径）同样不删原有文件', () async {
      await seedLibraryEpisode(e01, 'original');
      await seedDownloadedJob(<String, String>{'Show.S01E01.mkv': 'mine'});
      final VideoDownloadJobFileRow row =
          (await environment.database.getVideoDownloadJobFiles(jobId)).single;
      await environment.database.updateVideoDownloadJobFile(
        row.id,
        VideoDownloadJobFilesCompanion(
          targetRelativePath: const Value<String?>(e01),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStored(inLibrary(e01)),
          ),
          kind: const Value<String>('video'),
        ),
      );
      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(
          lifecycle: Value<String>(VideoDownloadJobLifecycle.needsAttention),
        ),
      );
      await environment.service.deleteJob(jobId, deleteFiles: true);
      await expectInLibrary(e01, 'original');
    });

    test('挪动成功、还没记落位路径就崩溃：重放认领自己的文件，不报撞名', () async {
      await seedDownloadedJob(<String, String>{'Show.S01E01.mkv': 'mine'});
      final VideoDownloadJobFileRow row =
          (await environment.database.getVideoDownloadJobFiles(jobId)).single;
      await environment.database.updateVideoDownloadJobFile(
        row.id,
        const VideoDownloadJobFilesCompanion(
          targetRelativePath: Value<String?>(e01),
          kind: Value<String>('video'),
        ),
      );
      await environment.database.updateVideoDownloadJob(
        jobId,
        VideoDownloadJobsCompanion(
          releasePayload: Value<String?>(const LooseReleasePayload().stored),
        ),
      );
      await backend.renameFile(_torrentHash, 0, e01);
      await backend.moveStorage(_torrentHash, environment.root.path);
      final int renames = backend.renameFileCalls;

      final VideoDownloadJobRow done = await runUntilSettled();
      expect(
        done.lifecycle,
        VideoDownloadJobLifecycle.completed,
        reason: '${done.lastError}',
      );
      expect(backend.renameFileCalls, renames);
      final VideoDownloadJobFileRow placed =
          (await environment.database.getVideoDownloadJobFiles(jobId)).single;
      expect(
        rootRegistry.resolveNullable(placed.finalAbsolutePath),
        inLibrary(e01),
      );

      await environment.service.deleteJob(jobId, deleteFiles: true);
      expect(await File(inLibrary(e01)).exists(), isFalse);
      expect(await environment.database.allVideoBooks(), isEmpty);
    });

    /// 整季包 E01 + E02 已入库，用户在库里连文件删掉 E02。
    Future<Map<int, VideoDownloadJobFileRow>> seedPackWithoutE02() async {
      await seedDownloadedJob(<String, String>{
        'Show.S01E01.mkv': 'pack one',
        'Show.S01E02.mkv': 'pack two',
      });
      expect(
        (await runUntilSettled()).lifecycle,
        VideoDownloadJobLifecycle.completed,
      );
      await File(inLibrary(e02)).delete();
      for (final VideoBookRow book
          in await environment.database.allVideoBooks()) {
        if (rootRegistry.localPathOrEmpty(book.videoPath) == inLibrary(e02)) {
          await environment.database.deleteVideoBook(book.bookUid);
        }
      }
      await reconcileVideoDownloadJobsAfterLocalDelete(
        database: environment.database,
        deletedPaths: <String>{inLibrary(e02)},
        pipeline: environment.service,
      );
      return <int, VideoDownloadJobFileRow>{
        for (final VideoDownloadJobFileRow row
            in await environment.database.getVideoDownloadJobFiles(jobId))
          row.episode!: row,
      };
    }

    Future<File> seedSubtitle({
      required String owner,
      required int fileId,
      required String relative,
      required String status,
    }) async {
      final File file = File(inLibrary(relative));
      await file.writeAsString(relative);
      await environment.database.upsertVideoDownloadJobSubtitle(
        VideoDownloadJobSubtitlesCompanion.insert(
          subtitleId: '$owner:$fileId',
          jobId: owner,
          jobFileId: Value<int?>(fileId),
          provider: 'jimaku',
          finalPath: Value<StoredPath?>(rootRegistry.toStored(file.path)),
          status: Value<String>(status),
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      return file;
    }

    test('整季包里删掉的一集原位又有了新文件（没有任务记着它）：删整季包不带走新文件与字幕', () async {
      final Map<int, VideoDownloadJobFileRow> rows = await seedPackWithoutE02();
      expect(rows[2]!.status, VideoDownloadJobFileStatus.skipped);
      await seedLibraryEpisode(e02, 'mine now');
      final File e01Subtitle = await seedSubtitle(
        owner: jobId,
        fileId: rows[1]!.id,
        relative: e01.replaceAll('.mkv', '.ja.srt'),
        status: VideoDownloadJobSubtitleStatus.placed,
      );
      final File e02Subtitle = await seedSubtitle(
        owner: jobId,
        fileId: rows[2]!.id,
        relative: e02.replaceAll('.mkv', '.ja.srt'),
        status: VideoDownloadJobSubtitleStatus.placed,
      );

      await environment.service.deleteJob(jobId, deleteFiles: true);

      await expectInLibrary(e02, 'mine now');
      expect(await e02Subtitle.exists(), isTrue);
      expect(await File(inLibrary(e01)).exists(), isFalse);
      expect(await e01Subtitle.exists(), isFalse);
    });

    test('手动选的字幕没下成：同名位置上用户原有的字幕不算本任务的', () async {
      await seedDownloadedJob(<String, String>{'Show.S01E01.mkv': 'mine'});
      expect(
        (await runUntilSettled()).lifecycle,
        VideoDownloadJobLifecycle.completed,
      );
      final File subtitle = await seedSubtitle(
        owner: jobId,
        fileId: (await environment.database.getVideoDownloadJobFiles(
          jobId,
        )).single.id,
        relative: e01.replaceAll('.mkv', '.ja.srt'),
        status: VideoDownloadJobSubtitleStatus.unavailable,
      );

      await environment.service.deleteJob(jobId, deleteFiles: true);

      expect(await File(inLibrary(e01)).exists(), isFalse);
      expect(await subtitle.exists(), isTrue);
    });

    test('两条任务的同一集（不同封装）共用一份字幕：删一条不带走另一条的字幕', () async {
      await seedDownloadedJob(<String, String>{'Show.S01E01.mkv': 'mine'});
      expect(
        (await runUntilSettled()).lifecycle,
        VideoDownloadJobLifecycle.completed,
      );
      final String mp4 = e01.replaceAll('.mkv', '.mp4');
      final String shared = e01.replaceAll('.mkv', '.ja.srt');
      await seedLibraryEpisode(mp4, 'other');
      await environment.insertJob(
        jobId: 'mp4-job',
        stage: VideoDownloadJobStage.scrape,
        lifecycle: VideoDownloadJobLifecycle.completed,
        torrentHash: 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee',
      );
      await environment.database.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: 'mp4-job',
          backendFileIndex: const Value<int?>(0),
          originalRelativePath: mp4,
          currentRelativePath: mp4,
          targetRelativePath: Value<String?>(mp4),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStored(inLibrary(mp4)),
          ),
          kind: const Value<String>('video'),
          status: const Value<String>(VideoDownloadJobFileStatus.imported),
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      for (final String owner in <String>[jobId, 'mp4-job']) {
        await seedSubtitle(
          owner: owner,
          fileId: (await environment.database.getVideoDownloadJobFiles(
            owner,
          )).single.id,
          relative: shared,
          status: VideoDownloadJobSubtitleStatus.placed,
        );
      }

      await environment.service.deleteJob(jobId, deleteFiles: true);
      expect(await File(inLibrary(e01)).exists(), isFalse);
      expect(await File(inLibrary(shared)).exists(), isTrue);

      await environment.service.deleteJob('mp4-job', deleteFiles: true);
      expect(await File(inLibrary(shared)).exists(), isFalse);
    });

    test('整季包里删掉的一集已由别的任务重新下好：删整季包不带走它', () async {
      await seedDownloadedJob(<String, String>{
        'Show.S01E01.mkv': 'pack one',
        'Show.S01E02.mkv': 'pack two',
      });
      expect(
        (await runUntilSettled()).lifecycle,
        VideoDownloadJobLifecycle.completed,
      );
      // 库里删掉 E02（行标 skipped，路径还留着），另一条任务把它下回原位。
      final VideoDownloadJobFileRow packRow =
          (await environment.database.getVideoDownloadJobFiles(
            jobId,
          )).singleWhere((VideoDownloadJobFileRow row) => row.episode == 2);
      await environment.database.updateVideoDownloadJobFile(
        packRow.id,
        const VideoDownloadJobFilesCompanion(
          status: Value<String>(VideoDownloadJobFileStatus.skipped),
        ),
      );
      for (final VideoBookRow book
          in await environment.database.allVideoBooks()) {
        await environment.database.deleteVideoBook(book.bookUid);
      }
      await seedLibraryEpisode(e02, 'redownloaded');
      await environment.insertJob(
        jobId: 'redownload-job',
        stage: VideoDownloadJobStage.scrape,
        lifecycle: VideoDownloadJobLifecycle.completed,
        torrentHash: 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee',
      );
      await environment.database.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: 'redownload-job',
          backendFileIndex: const Value<int?>(0),
          originalRelativePath: 'Show.S01E02.v2.mkv',
          currentRelativePath: e02,
          targetRelativePath: const Value<String?>(e02),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStored(inLibrary(e02)),
          ),
          kind: const Value<String>('video'),
          status: const Value<String>(VideoDownloadJobFileStatus.imported),
          createdAt: 1,
          updatedAt: 1,
        ),
      );

      await environment.service.deleteJob(jobId, deleteFiles: true);

      await expectInLibrary(e02, 'redownloaded');
      expect(await File(inLibrary(e01)).exists(), isFalse);
    });
  });

  // BUG-2949：一个任务的多集入库行走一次批量删除，全部消失、库外的行不受牵连。
  test(
    'deleting a multi-episode job removes every imported library row',
    () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);
      final Directory savePath = Directory(
        p.join(environment.root.path, 'downloads'),
      );
      await savePath.create(recursive: true);

      const String jobId = 'multi-episode-delete-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
        observedSavePath: savePath.path,
      );
      final List<String> episodeUids = <String>[];
      for (int episode = 1; episode <= 3; episode++) {
        final String name = 'Show S01E0$episode.mkv';
        final File file = File(p.join(savePath.path, name));
        await file.writeAsString('episode $episode');
        await environment.insertBackendFile(jobId: jobId, name: name);
        final String uid = 'video/show-s01e0$episode';
        episodeUids.add(uid);
        await environment.database.upsertVideoBook(
          VideoBooksCompanion(
            bookUid: Value<String>(uid),
            title: Value<String>('Show S01E0$episode'),
            videoPath: Value<StoredPath?>(rootRegistry.toStored(file.path)),
          ),
        );
      }
      final File unrelated = File(p.join(environment.root.path, 'Other.mkv'));
      await unrelated.writeAsString('other');
      await environment.database.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: const Value<String>('video/other'),
          title: const Value<String>('Other'),
          videoPath: Value<StoredPath?>(rootRegistry.toStored(unrelated.path)),
        ),
      );

      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(jobId))!;
      await deletePersistedVideoDownloadJob(
        database: environment.database,
        job: job,
        deleteFiles: true,
        pathMappings: const <VideoDownloadPathMapping>[],
        backendTorrent: const VideoDownloadBackendTorrentFate.removed(),
      );

      for (final String uid in episodeUids) {
        expect(
          await environment.database.getVideoBookByBookUid(uid),
          isNull,
          reason: '$uid must be removed with its downloaded file',
        );
      }
      expect(
        await environment.database.getVideoBookByBookUid('video/other'),
        isNotNull,
      );
      expect(await unrelated.exists(), isTrue);
      expect(await environment.database.getVideoDownloadJob(jobId), isNull);
    },
  );

  test(
    'a locked file leaves the durable job deleted and is reported',
    () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);
      final Directory savePath = Directory(
        p.join(environment.root.path, 'downloads'),
      );
      await savePath.create(recursive: true);
      final File locked = File(p.join(savePath.path, 'Locked S01E01.mkv'));
      await locked.writeAsString('locked');
      final File free = File(p.join(savePath.path, 'Free S01E02.mkv'));
      await free.writeAsString('free');
      final RandomAccessFile handle = await locked.open(mode: FileMode.write);
      addTearDown(handle.close);

      const String jobId = 'locked-file-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
        observedSavePath: savePath.path,
      );
      await environment.insertBackendFile(
        jobId: jobId,
        name: p.basename(locked.path),
      );
      await environment.insertBackendFile(
        jobId: jobId,
        name: p.basename(free.path),
      );

      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(jobId))!;
      await expectLater(
        deletePersistedVideoDownloadJob(
          database: environment.database,
          job: job,
          deleteFiles: true,
          pathMappings: const <VideoDownloadPathMapping>[],
          backendTorrent: const VideoDownloadBackendTorrentFate.removed(),
        ),
        throwsA(isA<VideoDownloadJobDeleteIncomplete>()),
      );

      // The durable row must be gone even so, otherwise every retry repeats the
      // half of the deletion that already succeeded.
      expect(await environment.database.getVideoDownloadJob(jobId), isNull);
      expect(await locked.exists(), isTrue);
      expect(await free.exists(), isFalse);
    },
    skip: !Platform.isWindows
        ? 'holding an open handle only blocks deletion on Windows'
        : null,
  );

  group('BUG-3700 moved seeds stay claimed by their job row', () {
    // 整理后种子被 moveStorage 到来源根继续做种：savePath 不在任何
    // 「下载根/分类」目录下。后端按内置引擎的真实规则（目录即分类）过滤。
    late _DirectoryCategoryTorrentBackend backend;
    late _PipelineEnvironment environment;
    const String jobId = 'seeding-in-source-root';

    setUp(() async {
      final Directory downloadRoot = await Directory.systemTemp.createTemp(
        'fushi-download-root-',
      );
      addTearDown(() => downloadRoot.delete(recursive: true));
      backend = _DirectoryCategoryTorrentBackend(
        saveRoots: DownloadSaveRoots(active: downloadRoot.path),
      );
      environment = await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      backend.seed(
        TorrentSnapshot(
          hash: _torrentHash,
          name: 'Show',
          progress: 1,
          phase: TorrentPhase.seeding,
          rawState: 'uploading',
          savePath: environment.root.path,
          contentPath: p.join(environment.root.path, 'Show'),
          amountLeft: 0,
          upRateBps: 32 * 1024,
        ),
      );
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.import,
        lifecycle: VideoDownloadJobLifecycle.completed,
        observedSavePath: environment.root.path,
      );
    });

    test('the fake filters like the embedded engine (premise)', () async {
      expect(
        await backend.listTorrents(category: _expectedCategory),
        isEmpty,
        reason: '前提：挪到来源根的种子按分类列不出来，否则本组断言是空壳。',
      );
    });

    test('task snapshots still report the seed and its upload rate', () async {
      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(jobId))!;

      final Map<String, TorrentSnapshot> snapshots = await environment.service
          .loadTaskSnapshots(<VideoDownloadJobRow>[job]);

      expect(snapshots.keys, <String>[jobId]);
      expect(snapshots[jobId]!.upRateBps, 32 * 1024);
      expect(snapshots[jobId]!.isComplete, isTrue);
    });

    test('job details keep live data instead of missingFromBackend', () async {
      final VideoDownloadJobDetails details = await environment.service
          .loadJobDetails(jobId);

      expect(details.liveDataAbsence, VideoDownloadLiveDataAbsence.none);
      // 交出的是任务自己那台后端（经快照总线包了一层：详情页的写操作同样作废
      // 观测），调用落到同一个实例上。
      final int listFilesBefore = backend.listFilesCalls;
      await details.backend!.listFiles(_torrentHash);
      expect(backend.listFilesCalls, listFilesBefore + 1);
      expect(details.snapshot.upRateBps, 32 * 1024);
    });
  });

  // 复审回归：详情交出的后端经快照总线包过一层，详情页凭能力判断「是不是本机
  // 内置引擎会话」（BUG-2950 网络诊断横幅），包装层必须原样转发这个判据。
  test('job details backend keeps the local-session capability through the '
      'snapshot-hub wrapper', () async {
    final _LocalSessionFakeTorrentBackend backend =
        _LocalSessionFakeTorrentBackend(
          snapshots: const <TorrentSnapshot>[
            TorrentSnapshot(
              hash: _torrentHash,
              name: 'Show',
              progress: 0.5,
              phase: TorrentPhase.downloading,
              savePath: '',
              contentPath: '',
              amountLeft: 1,
            ),
          ],
        );
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: backend,
    );
    addTearDown(environment.close);
    const String jobId = 'local-session-details';
    await environment.insertJob(
      jobId: jobId,
      stage: VideoDownloadJobStage.download,
    );

    final VideoDownloadJobDetails details = await environment.service
        .loadJobDetails(jobId);

    expect(details.backend, isNotNull);
    expect(identical(details.backend, backend), isFalse, reason: '前提：经过包装');
    expect(
      details.backend!.capabilities.has(
        TorrentEngineFeature.localSessionDiagnostics,
      ),
      isTrue,
    );
  });

  test('投递进行中暂停等交接完成，恢复复用同一后端任务', () async {
    final _FakeTorrentBackend backend = _FakeTorrentBackend(
      snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.25)],
      pauseAdd: true,
    );
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: backend,
    );
    addTearDown(environment.close);
    final String jobId = await environment.service.enqueue(
      environment.enqueueRequest(),
    );
    await backend.addEntered.future;
    final Future<void> pause = environment.service.cancelJob(jobId);
    // 以同一数据库的读取作为屏障，暂停请求先于 add 的回执发出。
    final VideoDownloadJobRow pending = (await environment.database
        .getVideoDownloadJob(jobId))!;
    backend.releaseAdd();
    await pause;
    expect(pending.backendTaskId, isNull);
    final VideoDownloadJobRow paused = (await environment.database
        .getVideoDownloadJob(jobId))!;
    expect(paused.lifecycle, VideoDownloadJobLifecycle.cancelled);
    expect(paused.stage, VideoDownloadJobStage.download);
    expect(paused.backendTaskId, _torrentHash);
    expect(backend.pausedTorrentIds, <String>[_torrentHash]);

    await environment.service.resumeJob(jobId);
    expect(backend.resumedTorrentIds, <String>[_torrentHash]);
    expect(backend.addCalls, 1);
  });

  test('检查点失败后保留投递回执，仍能暂停，恢复只重做检查点', () async {
    final _FakeTorrentBackend backend = _FakeTorrentBackend(
      snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.25)],
    );
    int checkpoints = 0;
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: backend,
      onBackendTaskAdded: (VideoDownloadJobRow job) async {
        if (++checkpoints == 1) {
          throw const VideoDownloadPipelineActionRequired('checkpoint failed');
        }
      },
    );
    addTearDown(environment.close);
    final String jobId = await environment.service.enqueue(
      environment.enqueueRequest(),
    );
    final VideoDownloadJobRow failed = await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) =>
          row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
    );
    expect(failed.backendTaskId, _torrentHash);
    expect(failed.stage, VideoDownloadJobStage.enqueue);
    await environment.service.cancelJob(jobId);
    expect(backend.pausedTorrentIds, <String>[_torrentHash]);
    await environment.service.resumeJob(jobId);
    await _waitForJob(
      environment.database,
      jobId,
      (VideoDownloadJobRow row) => row.stage == VideoDownloadJobStage.download,
    );
    expect(checkpoints, 2);
    expect(backend.addCalls, 1);
    expect(backend.resumedTorrentIds, <String>[_torrentHash]);
  });

  test(
    'cancel pauses the exact backend task and never deletes its files',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend();
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      const String jobId = 'cancel-user-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );

      await environment.service.cancelJob(jobId);

      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(jobId))!;
      expect(job.lifecycle, VideoDownloadJobLifecycle.cancelled);
      expect(job.claimedBy, isNull);
      expect(backend.pauseCalls, 1);
      expect(backend.pausedTorrentIds, <String>[_torrentHash]);
    },
  );

  test(
    'resume restarts the exact paused backend task and durable job',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.4)],
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      const String jobId = 'resume-user-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );
      await environment.service.cancelJob(jobId);

      await environment.service.resumeJob(jobId);

      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(jobId))!;
      expect(job.lifecycle, VideoDownloadJobLifecycle.active);
      expect(job.stage, VideoDownloadJobStage.download);
      expect(job.completedAt, isNull);
      expect(backend.resumeCalls, 1);
      expect(backend.resumedTorrentIds, <String>[_torrentHash]);
    },
  );

  test(
    'resume rewinds a paused embedded task missing from fast-resume',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(pauseAdd: true);
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      const String jobId = 'resume-missing-embedded-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );
      await environment.service.cancelJob(jobId);

      await environment.service.resumeJob(jobId);
      await backend.addEntered.future;

      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(jobId))!;
      expect(job.lifecycle, VideoDownloadJobLifecycle.active);
      expect(job.stage, VideoDownloadJobStage.enqueue);
      expect(job.backendTaskId, isNull);
      expect(job.torrentHash, _torrentHash);
      expect(backend.resumeCalls, 0);
      expect(backend.addCalls, 1);
    },
  );

  // 用户报：迁到 fushi_host 之前就暂停、种子没移植过去的任务，批量「继续」
  // 计为失败（The torrent is no longer available in the original backend）。
  // 用户显式继续 / 重试应在**同一个**已校验的后端上按原资源重建，不限内置引擎。
  group('fushi_host task missing from the host', () {
    const VideoDownloadBackendIdentity hostIdentity =
        VideoDownloadBackendIdentity(
          kind: 'fushi_host',
          profileId: 'installation-fingerprint',
          fingerprint: 'installation-fingerprint',
        );

    Future<_PipelineEnvironment> hostEnvironment(
      _FakeTorrentBackend backend, {
      DateTime Function()? now,
    }) => _PipelineEnvironment.create(
      backend: backend,
      now: now,
      backendResolver: (_) async =>
          VideoDownloadBackendBinding(backend: backend, identity: hostIdentity),
    );

    Future<void> insertHostJob(
      _PipelineEnvironment environment,
      String jobId,
    ) async {
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
        backendKind: 'fushi_host',
      );
      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(
          backendProfileId: Value<String?>('installation-fingerprint'),
        ),
      );
    }

    /// 让管线按自己的轮询节奏连看 [rounds] 次后端。时钟由用例拨，每次拨过一个轮询
    /// 间隔再唤醒，机器多慢都是同样的次数。
    Future<void> observeRounds(
      _PipelineEnvironment environment,
      _FlakyTorrentBackend backend,
      void Function(Duration by) advance, {
      int rounds = 13,
    }) async {
      for (int i = 0; i < rounds; i++) {
        final int before = backend.listTorrentsCalls;
        environment.service.wake();
        await _waitForJob(
          environment.database,
          (await environment.database.getVideoDownloadJobs()).single.jobId,
          (VideoDownloadJobRow row) =>
              backend.listTorrentsCalls > before && row.claimedBy == null,
        );
        advance(environment.service.pollInterval);
      }
    }

    // BUG-6359：服务端重启 / 断连期间看不到种子时，任务曾按通用重试 6 次（约 5 分钟）
    // 就进终态 failed，后端回来、种子下完也不再整理入库。
    test(
      'a host that cannot answer keeps the job waiting without spending its '
      'retry budget, then organizes once the torrent is back complete',
      () async {
        final _FlakyTorrentBackend backend = _FlakyTorrentBackend(
          files: const <TorrentFileEntry>[
            TorrentFileEntry(
              name: 'Show.S01E01.mkv',
              size: 4,
              progress: 1,
              index: 0,
            ),
          ],
        )..unreachable = true;
        DateTime clock = DateTime.now();
        final _PipelineEnvironment environment = await hostEnvironment(
          backend,
          now: () => clock,
        );
        addTearDown(environment.close);
        const String jobId = 'host-restarting-job';
        await insertHostJob(environment, jobId);

        // 远多于 maxAttempts 次观察都答不上来。
        await observeRounds(
          environment,
          backend,
          (Duration by) => clock = clock.add(by),
        );
        final VideoDownloadJobRow waiting = (await environment.database
            .getVideoDownloadJob(jobId))!;
        expect(waiting.lifecycle, VideoDownloadJobLifecycle.active);
        expect(waiting.stage, VideoDownloadJobStage.download);
        expect(waiting.attemptCount, 0);
        expect(waiting.backendTaskId, _torrentHash);
        expect(
          waiting.lastError,
          contains(videoDownloadBackendUnreachableError),
        );
        expect(backend.addCalls, 0);

        // 后端回来，种子其实一直在下、已经下完：按 info hash 认回并进入整理。
        backend
          ..live.add(_completeSnapshot())
          ..unreachable = false;
        environment.service.wake();
        final VideoDownloadJobRow resumed = await _waitForJob(
          environment.database,
          jobId,
          (VideoDownloadJobRow row) =>
              row.stage != VideoDownloadJobStage.download,
        );
        expect(resumed.lifecycle, isNot(VideoDownloadJobLifecycle.failed));
        expect(resumed.stage, isNot(VideoDownloadJobStage.enqueue));
        expect(backend.addCalls, 0);
        final List<VideoDownloadJobFileRow> files = await environment.database
            .getVideoDownloadJobFiles(jobId);
        expect(files, hasLength(1));
      },
    );

    test(
      'an unconfirmed absence waits in place instead of re-adding or failing',
      () async {
        final _FlakyTorrentBackend backend = _FlakyTorrentBackend()
          ..presence = TorrentPresence.unconfirmed;
        DateTime clock = DateTime.now();
        final _PipelineEnvironment environment = await hostEnvironment(
          backend,
          now: () => clock,
        );
        addTearDown(environment.close);
        const String jobId = 'host-unconfirmed-job';
        await insertHostJob(environment, jobId);

        await observeRounds(
          environment,
          backend,
          (Duration by) => clock = clock.add(by),
        );
        final VideoDownloadJobRow job = (await environment.database
            .getVideoDownloadJob(jobId))!;
        expect(job.lifecycle, VideoDownloadJobLifecycle.active);
        expect(job.stage, VideoDownloadJobStage.download);
        expect(job.attemptCount, 0);
        expect(job.lastError, videoDownloadTorrentUnconfirmedError);
        expect(backend.addCalls, 0);
      },
    );

    test(
      'a host that confirms the torrent is gone gets it re-added on the same '
      'host, like every other backend',
      () async {
        final _FlakyTorrentBackend backend = _FlakyTorrentBackend();
        final _PipelineEnvironment environment = await hostEnvironment(backend);
        addTearDown(environment.close);
        const String jobId = 'host-absent-job';
        await insertHostJob(environment, jobId);

        environment.service.wake();
        final VideoDownloadJobRow job = await _waitForJob(
          environment.database,
          jobId,
          (VideoDownloadJobRow row) =>
              row.stage == VideoDownloadJobStage.enqueue &&
              row.claimedBy == null,
        );
        expect(job.lifecycle, VideoDownloadJobLifecycle.active);
        expect(job.backendKind, 'fushi_host');
        expect(job.backendTaskId, isNull);
        expect(job.torrentHash, _torrentHash);
        expect(job.attemptCount, 1);
        expect(job.lastError, videoDownloadMissingBackendTaskError);
      },
    );

    test('a torrent held by another device needs attention', () async {
      final _FlakyTorrentBackend backend = _FlakyTorrentBackend()
        ..presence = TorrentPresence.heldElsewhere;
      final _PipelineEnvironment environment = await hostEnvironment(backend);
      addTearDown(environment.close);
      const String jobId = 'host-held-elsewhere-job';
      await insertHostJob(environment, jobId);

      environment.service.wake();
      final VideoDownloadJobRow job = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
      );
      expect(job.stage, VideoDownloadJobStage.download);
      expect(job.lastError, videoDownloadTorrentHeldElsewhereError);
      expect(backend.addCalls, 0);
    });

    test(
      'seeing the torrent again refunds the budget spent while it was lost',
      () async {
        final _FlakyTorrentBackend backend = _FlakyTorrentBackend()
          ..live.add(_downloadingSnapshot(progress: 0.5));
        final _PipelineEnvironment environment = await hostEnvironment(backend);
        addTearDown(environment.close);
        const String jobId = 'host-recovered-job';
        await insertHostJob(environment, jobId);
        await environment.database.updateVideoDownloadJob(
          jobId,
          const VideoDownloadJobsCompanion(
            attemptCount: Value<int>(4),
            lastError: Value<String?>(videoDownloadMissingBackendTaskError),
          ),
        );

        environment.service.wake();
        final VideoDownloadJobRow job = await _waitForJob(
          environment.database,
          jobId,
          (VideoDownloadJobRow row) =>
              row.stageProgress == 0.5 && row.claimedBy == null,
        );
        expect(job.lifecycle, VideoDownloadJobLifecycle.active);
        expect(job.attemptCount, 0);
        expect(job.lastError, isNull);
      },
    );

    test('resume rewinds to enqueue on the same host backend', () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(pauseAdd: true);
      final _PipelineEnvironment environment = await hostEnvironment(backend);
      addTearDown(environment.close);
      const String jobId = 'resume-missing-host-job';
      await insertHostJob(environment, jobId);
      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(
          lifecycle: Value<String>(VideoDownloadJobLifecycle.cancelled),
        ),
      );

      final Map<String, Object> failures = await environment.service.resumeJobs(
        <String>[jobId],
      );
      await backend.addEntered.future;

      expect(failures, isEmpty);
      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(jobId))!;
      expect(job.lifecycle, VideoDownloadJobLifecycle.active);
      expect(job.stage, VideoDownloadJobStage.enqueue);
      expect(job.backendKind, 'fushi_host');
      expect(job.torrentHash, _torrentHash);
      expect(backend.resumeCalls, 0);
      expect(backend.addCalls, 1);
    });

    test(
      'retry rewinds a missing host torrent and enqueues it again',
      () async {
        final _FakeTorrentBackend backend = _FakeTorrentBackend(pauseAdd: true);
        final _PipelineEnvironment environment = await hostEnvironment(backend);
        addTearDown(environment.close);
        const String jobId = 'retry-missing-host-job';
        await insertHostJob(environment, jobId);
        await environment.database.updateVideoDownloadJob(
          jobId,
          const VideoDownloadJobsCompanion(
            lifecycle: Value<String>(VideoDownloadJobLifecycle.failed),
            attemptCount: Value<int>(6),
            lastError: Value<String?>(
              'Bad state: torrent is not visible in the original backend',
            ),
          ),
        );

        await environment.service.retryJob(jobId);
        await backend.addEntered.future;

        final VideoDownloadJobRow job = (await environment.database
            .getVideoDownloadJob(jobId))!;
        expect(job.stage, VideoDownloadJobStage.enqueue);
        expect(job.backendTaskId, isNull);
        expect(backend.addCalls, 1);
      },
    );

    test('resume still refuses when the host identity changed', () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(pauseAdd: true);
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: backend,
            backendResolver: (_) async => VideoDownloadBackendBinding(
              backend: backend,
              identity: const VideoDownloadBackendIdentity(
                kind: 'fushi_host',
                profileId: 'another-host',
                fingerprint: 'another-host',
              ),
            ),
          );
      addTearDown(environment.close);
      const String jobId = 'resume-other-host-job';
      await insertHostJob(environment, jobId);
      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(
          lifecycle: Value<String>(VideoDownloadJobLifecycle.cancelled),
        ),
      );

      await expectLater(
        environment.service.resumeJob(jobId),
        throwsA(isA<VideoDownloadPipelineActionRequired>()),
      );
      expect(backend.addCalls, 0);
      expect(
        (await environment.database.getVideoDownloadJob(jobId))!.lifecycle,
        VideoDownloadJobLifecycle.cancelled,
      );
    });
  });

  test(
    'cancel refuses to touch a task when backend identity changed',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend();
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: backend,
            backendResolver: (_) async => VideoDownloadBackendBinding(
              backend: backend,
              identity: const VideoDownloadBackendIdentity(
                kind: 'embedded',
                profileId: 'embedded',
                fingerprint: 'another-installation',
              ),
            ),
          );
      addTearDown(environment.close);
      const String jobId = 'cancel-mismatched-backend';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );

      await expectLater(
        environment.service.cancelJob(jobId),
        throwsA(isA<VideoDownloadPipelineActionRequired>()),
      );

      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(jobId))!;
      expect(job.lifecycle, VideoDownloadJobLifecycle.active);
      expect(backend.pauseCalls, 0);
    },
  );

  group('BUG-5072 completed job seeding pause / resume', () {
    test('pauses and resumes the exact seeding torrent on its own backend '
        'without touching the completed lifecycle', () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[_completeSnapshot()],
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      const String jobId = 'seeding-completed-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.scrape,
        lifecycle: VideoDownloadJobLifecycle.completed,
      );

      await environment.service.pauseSeedingJob(jobId);
      expect(backend.pausedTorrentIds, <String>[_torrentHash]);
      expect(
        (await environment.database.getVideoDownloadJob(jobId))!.lifecycle,
        VideoDownloadJobLifecycle.completed,
      );

      await environment.service.resumeSeedingJob(jobId);
      expect(backend.resumedTorrentIds, <String>[_torrentHash]);
      expect(
        (await environment.database.getVideoDownloadJob(jobId))!.lifecycle,
        VideoDownloadJobLifecycle.completed,
      );
    });

    test('refuses when the torrent is no longer in the backend', () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend();
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      const String jobId = 'seed-removed-completed-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.scrape,
        lifecycle: VideoDownloadJobLifecycle.completed,
      );

      await expectLater(
        environment.service.pauseSeedingJob(jobId),
        throwsA(isA<VideoDownloadPipelineActionRequired>()),
      );
      expect(backend.pauseCalls, 0);
    });

    test(
      'refuses a backend whose identity no longer matches the job',
      () async {
        final _FakeTorrentBackend backend = _FakeTorrentBackend(
          snapshots: <TorrentSnapshot>[_completeSnapshot()],
        );
        final _PipelineEnvironment environment =
            await _PipelineEnvironment.create(
              backend: backend,
              backendResolver: (_) async => VideoDownloadBackendBinding(
                backend: backend,
                identity: const VideoDownloadBackendIdentity(
                  kind: 'embedded',
                  profileId: 'embedded',
                  fingerprint: 'another-installation',
                ),
              ),
            );
        addTearDown(environment.close);
        const String jobId = 'seed-mismatched-backend';
        await environment.insertJob(
          jobId: jobId,
          stage: VideoDownloadJobStage.scrape,
          lifecycle: VideoDownloadJobLifecycle.completed,
        );

        await expectLater(
          environment.service.pauseSeedingJob(jobId),
          throwsA(isA<VideoDownloadPipelineActionRequired>()),
        );
        await expectLater(
          environment.service.resumeSeedingJob(jobId),
          throwsA(isA<VideoDownloadPipelineActionRequired>()),
        );
        expect(backend.pauseCalls, 0);
        expect(backend.resumeCalls, 0);
      },
    );

    // HBK-AUDIT-025：批量停 / 续做种整批只枚举一次后端。修复前逐条
    // pauseSeedingJob 每条都 listTorrents 一次（N 条 = N 次，每次遍历 M 颗）。
    test('batch pause / resume seeding lists the backend once per batch and '
        'reports per-job failures', () async {
      final List<String> hashes = <String>[
        for (int i = 0; i < 6; i++) i.toString() * 40,
      ];
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[
          // 第 6 颗不在后端：只有它失败，其余照常。
          for (final String hash in hashes.take(5))
            TorrentSnapshot(
              hash: hash,
              name: 'Show',
              progress: 1,
              phase: TorrentPhase.seeding,
              rawState: 'uploading',
              savePath: '/downloads',
              contentPath: '/downloads/Show',
              amountLeft: 0,
            ),
        ],
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      final List<String> jobIds = <String>[
        for (int i = 0; i < hashes.length; i++) 'seed-batch-$i',
      ];
      for (int i = 0; i < hashes.length; i++) {
        await environment.insertJob(
          jobId: jobIds[i],
          stage: VideoDownloadJobStage.scrape,
          lifecycle: VideoDownloadJobLifecycle.completed,
          torrentHash: hashes[i],
        );
      }

      final Map<String, Object> pauseFailures = await environment.service
          .pauseSeedingJobs(jobIds);
      expect(backend.listTorrentsCalls, 1);
      expect(backend.pausedTorrentIds, hashes.take(5).toList());
      expect(pauseFailures.keys, <String>[jobIds.last]);
      expect(
        pauseFailures[jobIds.last],
        isA<VideoDownloadPipelineActionRequired>(),
      );

      final Map<String, Object> resumeFailures = await environment.service
          .resumeSeedingJobs(jobIds);
      expect(backend.listTorrentsCalls, 2);
      expect(backend.resumedTorrentIds, hashes.take(5).toList());
      expect(resumeFailures.keys, <String>[jobIds.last]);
      for (final String jobId in jobIds) {
        expect(
          (await environment.database.getVideoDownloadJob(jobId))!.lifecycle,
          VideoDownloadJobLifecycle.completed,
        );
      }
    });

    test('batch resume of user-paused jobs lists the backend once', () async {
      final List<String> hashes = <String>[
        for (int i = 0; i < 4; i++) i.toString() * 40,
      ];
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[
          for (final String hash in hashes)
            TorrentSnapshot(
              hash: hash,
              name: 'Show',
              progress: 0.4,
              phase: TorrentPhase.paused,
              rawState: 'stoppedDL',
              savePath: '/downloads',
              contentPath: '/downloads/Show',
              amountLeft: 100,
            ),
        ],
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      final List<String> jobIds = <String>[
        for (int i = 0; i < hashes.length; i++) 'resume-batch-$i',
      ];
      for (int i = 0; i < hashes.length; i++) {
        await environment.insertJob(
          jobId: jobIds[i],
          stage: VideoDownloadJobStage.download,
          lifecycle: VideoDownloadJobLifecycle.cancelled,
          torrentHash: hashes[i],
        );
      }

      final Map<String, Object> failures = await environment.service.resumeJobs(
        jobIds,
      );
      expect(failures, isEmpty);
      // 批内 4 条恢复共用第 1 次枚举（整批结束才唤醒调度，drain 自己的枚举
      // 发生在之后，不算）。
      expect(backend.listTorrentsCallsAtResume, <int>[1, 1, 1, 1]);
      expect(backend.resumedTorrentIds, hashes);
      for (final String jobId in jobIds) {
        expect(
          (await environment.database.getVideoDownloadJob(jobId))!.lifecycle,
          VideoDownloadJobLifecycle.active,
        );
      }
    });

    test('refuses jobs that are not completed', () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.4)],
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      const String jobId = 'seed-active-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );

      await expectLater(
        environment.service.pauseSeedingJob(jobId),
        throwsA(isA<VideoDownloadPipelineActionRequired>()),
      );
      expect(backend.pauseCalls, 0);
    });
  });

  test(
    'delete removes a stale task even when its backend cannot pause it',
    () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        pauseResult: false,
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      const String jobId = 'delete-stale-backend-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.organize,
        lifecycle: VideoDownloadJobLifecycle.needsAttention,
      );

      // 这个后端不支持摘种子：任务行照删，但种子可能还在后端，如实报出来。
      await expectLater(
        environment.service.deleteJob(jobId, deleteFiles: false),
        throwsA(
          isA<VideoDownloadJobDeleteIncomplete>().having(
            (VideoDownloadJobDeleteIncomplete e) =>
                e.retainedTorrent?.torrentId,
            'retainedTorrent',
            _torrentHash,
          ),
        ),
      );

      expect(await environment.database.getVideoDownloadJob(jobId), isNull);
      expect(backend.pauseCalls, 0);
    },
  );

  // BUG-6360：fushi_host 旧 host 的租约按配对凭据指纹认主，重新配对后旧任务的种子
  // 「不归本机」，DELETE 回 404，RemoteFushiTorrentBackend.removeTorrent 折成 false、
  // torrentPresence 只能答 unconfirmed / heldElsewhere。以前 deleteJob 不看返回值、
  // 整段吞异常：任务行删了、种子留在 host 引擎里永远做种，调用方拿到成功。
  group('删除任务时种子没能从后端摘掉：任务行照删，但不报成功', () {
    Future<_PipelineEnvironment> environmentWith(
      _RemovingTorrentBackend backend,
    ) async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      await environment.insertJob(
        jobId: 'refused-removal-job',
        stage: VideoDownloadJobStage.scrape,
        lifecycle: VideoDownloadJobLifecycle.completed,
      );
      return environment;
    }

    for (final TorrentPresence presence in <TorrentPresence>[
      TorrentPresence.unconfirmed,
      TorrentPresence.heldElsewhere,
      TorrentPresence.present,
    ]) {
      test('摘除被拒、种子 ${presence.name} → 抛 retainedTorrent，任务行已删', () async {
        final _RemovingTorrentBackend backend = _RemovingTorrentBackend(
          failingIds: const <String>{_torrentHash},
          presenceOverrides: <String, TorrentPresence>{_torrentHash: presence},
        );
        final _PipelineEnvironment environment = await environmentWith(backend);

        await expectLater(
          environment.service.deleteJob(
            'refused-removal-job',
            deleteFiles: true,
          ),
          throwsA(
            isA<VideoDownloadJobDeleteIncomplete>()
                .having(
                  (VideoDownloadJobDeleteIncomplete e) =>
                      e.retainedTorrent?.torrentId,
                  'retainedTorrent',
                  _torrentHash,
                )
                .having(
                  (VideoDownloadJobDeleteIncomplete e) => e.paths,
                  'paths',
                  isEmpty,
                ),
          ),
        );
        expect(backend.removals, <(String, bool)>[(_torrentHash, true)]);
        expect(
          await environment.database.getVideoDownloadJob('refused-removal-job'),
          isNull,
        );
      });
    }

    test('摘除被拒但确证种子已不在后端 → 算摘掉，正常完成', () async {
      final _RemovingTorrentBackend backend = _RemovingTorrentBackend(
        failingIds: const <String>{_torrentHash},
        presenceOverrides: const <String, TorrentPresence>{
          _torrentHash: TorrentPresence.absent,
        },
      );
      final _PipelineEnvironment environment = await environmentWith(backend);

      await environment.service.deleteJob(
        'refused-removal-job',
        deleteFiles: false,
      );
      expect(backend.removals, <(String, bool)>[(_torrentHash, false)]);
      expect(
        await environment.database.getVideoDownloadJob('refused-removal-job'),
        isNull,
      );
    });

    test('摘除成功 → 正常完成', () async {
      final _RemovingTorrentBackend backend = _RemovingTorrentBackend();
      final _PipelineEnvironment environment = await environmentWith(backend);

      await environment.service.deleteJob(
        'refused-removal-job',
        deleteFiles: false,
      );
      expect(backend.removals, <(String, bool)>[(_torrentHash, false)]);
    });

    test('原后端不可用（没配置）→ 任务行照删，种子按可能还在报', () async {
      final _RemovingTorrentBackend backend = _RemovingTorrentBackend();
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: backend,
            backendResolver: (_) async => null,
          );
      addTearDown(environment.close);
      await environment.insertJob(
        jobId: 'offline-backend-job',
        stage: VideoDownloadJobStage.scrape,
        lifecycle: VideoDownloadJobLifecycle.completed,
      );

      await expectLater(
        environment.service.deleteJob(
          'offline-backend-job',
          deleteFiles: false,
        ),
        throwsA(
          isA<VideoDownloadJobDeleteIncomplete>().having(
            (VideoDownloadJobDeleteIncomplete e) => e.retainedTorrent?.reason,
            'reason',
            contains('unavailable'),
          ),
        ),
      );
      expect(backend.removals, isEmpty);
      expect(
        await environment.database.getVideoDownloadJob('offline-backend-job'),
        isNull,
      );
    });

    test('没有管线的删除入口：任务行记着种子 → 按可能还在报；没记种子 → 正常完成', () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _RemovingTorrentBackend());
      addTearDown(environment.close);
      await environment.insertJob(
        jobId: 'no-pipeline-job',
        stage: VideoDownloadJobStage.scrape,
        lifecycle: VideoDownloadJobLifecycle.completed,
      );
      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob('no-pipeline-job'))!;

      await expectLater(
        deletePersistedVideoDownloadJob(
          database: environment.database,
          job: job,
          deleteFiles: false,
          pathMappings: const <VideoDownloadPathMapping>[],
          backendTorrent: kVideoDownloadNoPipelineTorrentFate,
        ),
        throwsA(isA<VideoDownloadJobDeleteIncomplete>()),
      );
      expect(
        await environment.database.getVideoDownloadJob('no-pipeline-job'),
        isNull,
      );

      // 没记种子身份的任务（还没投递）：后端里没有它的东西，不算遗留。
      await deletePersistedVideoDownloadJob(
        database: environment.database,
        job: job.copyWith(
          torrentHash: const Value<String?>(null),
          backendTaskId: const Value<String?>(null),
        ),
        deleteFiles: false,
        pathMappings: const <VideoDownloadPathMapping>[],
        backendTorrent: kVideoDownloadNoPipelineTorrentFate,
      );
    });
  });

  // BUG-5731 复审：删除任务摘种子只问**任务绑定的**那台后端（按 job.backendKind
  // 认领），能力位也按它判。两台后端能力位互相错开：读回别的后端时「能摘的没摘」
  // 或「不能摘的去摘」必有一条红（原 AnimeDownloadService.deletePlan 的同名闸门，
  // 旧 JSON 计划系统删除后由管线接住）。
  test('delete removes the torrent through the job-bound backend and gates '
      "removal on that backend's capabilities", () async {
    const VideoDownloadBackendIdentity qbIdentity =
        VideoDownloadBackendIdentity(
          kind: 'qbittorrent',
          profileId: 'embedded',
          fingerprint: 'installation-fingerprint',
        );
    final _UndeclaredRemovalBackend embedded = _UndeclaredRemovalBackend();
    final _RemovingTorrentBackend qb = _RemovingTorrentBackend();
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: embedded,
      backendResolver: (VideoDownloadJobRow job) async =>
          job.backendKind == 'qbittorrent'
          ? VideoDownloadBackendBinding(backend: qb, identity: qbIdentity)
          : VideoDownloadBackendBinding(
              backend: embedded,
              identity: _expectedIdentity,
            ),
    );
    addTearDown(environment.close);
    const String onQb = 'cccccccccccccccccccccccccccccccccccccccc';
    const String onEmbedded = 'dddddddddddddddddddddddddddddddddddddddd';
    await environment.insertJob(
      jobId: 'job-on-qb',
      stage: VideoDownloadJobStage.scrape,
      lifecycle: VideoDownloadJobLifecycle.completed,
      backendKind: 'qbittorrent',
      torrentHash: onQb,
    );
    await environment.insertJob(
      jobId: 'job-on-embedded',
      stage: VideoDownloadJobStage.scrape,
      lifecycle: VideoDownloadJobLifecycle.completed,
      torrentHash: onEmbedded,
    );

    await environment.service.deleteJob('job-on-qb', deleteFiles: false);
    expect(qb.removals, <(String, bool)>[(onQb, false)]);

    expect(embedded.removals, isEmpty);
    // 内置引擎不宣告摘种子：不发删除（也不借 qB 去摘），任务行照样删掉，但
    // 种子没摘如实报出来。
    await expectLater(
      environment.service.deleteJob('job-on-embedded', deleteFiles: false),
      throwsA(
        isA<VideoDownloadJobDeleteIncomplete>().having(
          (VideoDownloadJobDeleteIncomplete e) => e.retainedTorrent?.torrentId,
          'retainedTorrent',
          onEmbedded,
        ),
      ),
    );
    expect(qb.removals, <(String, bool)>[(onQb, false)]);
    expect(embedded.removals, isEmpty);
    expect(await environment.database.getVideoDownloadJob('job-on-qb'), isNull);
    expect(
      await environment.database.getVideoDownloadJob('job-on-embedded'),
      isNull,
    );
  });

  test('retry rejects a job that is already active', () async {
    final _PipelineEnvironment environment = await _PipelineEnvironment.create(
      backend: _FakeTorrentBackend(),
    );
    addTearDown(environment.close);
    const String jobId = 'retry-active-job';
    await environment.insertJob(
      jobId: jobId,
      stage: VideoDownloadJobStage.download,
    );

    await expectLater(
      environment.service.retryJob(jobId),
      throwsA(isA<VideoDownloadPipelineActionRequired>()),
    );
  });

  // 手动添加任务（2026-08-21 用户点名「用户没办法手动导入任务」）。
  group('enqueueManual', () {
    const String manualMagnet = 'magnet:?xt=urn:btih:$_torrentHash&dn=Manual';

    test('磁力视频任务落 manual 行：无发现身份、策略 library', () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);

      final String jobId = await environment.service.enqueueManual(
        VideoDownloadManualEnqueueRequest(
          title: 'Manual Movie',
          backendTarget: _expectedTarget,
          magnetUri: manualMagnet,
          targetSourceId: environment.sourceId,
        ),
      );
      final VideoDownloadJobRow? job = await environment.database
          .getVideoDownloadJob(jobId);
      expect(job, isNotNull);
      expect(job!.resourceProvider, kManualVideoDownloadResourceProvider);
      expect(job.magnetUri, manualMagnet);
      expect(job.torrentHash, _torrentHash);
      expect(
        job.metadataProvider,
        isNull,
        reason: '手动任务没有发现身份，import 后必须直接完成而不是进 scrape',
      );
      expect(job.externalId, isNull);
      expect(job.mediaKind, VideoMetadataMediaKind.movie.name);
      expect(job.organizationPolicy, 'library');
      expect(job.subtitlePolicy, VideoDownloadSubtitlePolicy.none.name);
      expect(job.targetSourceId, environment.sourceId);
      expect(job.title, 'Manual Movie');
    });

    test('入参校验：双 payload / 零 payload / 无 hash 磁力 / 视频缺来源', () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);
      final InspectedTorrentMetainfo metainfo = inspectTorrentMetainfo(
        _manualV1Metainfo(),
      );

      await expectLater(
        environment.service.enqueueManual(
          VideoDownloadManualEnqueueRequest(
            title: 'x',
            backendTarget: _expectedTarget,
            magnetUri: manualMagnet,
            metainfo: metainfo,
            targetSourceId: environment.sourceId,
          ),
        ),
        throwsArgumentError,
        reason: '磁力与 .torrent 恰好二选一',
      );
      await expectLater(
        environment.service.enqueueManual(
          VideoDownloadManualEnqueueRequest(
            title: 'x',
            backendTarget: _expectedTarget,
            targetSourceId: environment.sourceId,
          ),
        ),
        throwsArgumentError,
      );
      await expectLater(
        environment.service.enqueueManual(
          VideoDownloadManualEnqueueRequest(
            title: 'x',
            backendTarget: _expectedTarget,
            magnetUri: 'magnet:?dn=no-hash',
            targetSourceId: environment.sourceId,
          ),
        ),
        throwsA(isA<VideoDownloadPipelineActionRequired>()),
      );
      await expectLater(
        environment.service.enqueueManual(
          VideoDownloadManualEnqueueRequest(
            title: 'x',
            backendTarget: _expectedTarget,
            magnetUri: manualMagnet,
          ),
        ),
        throwsA(isA<VideoDownloadPipelineActionRequired>()),
        reason: '视频任务必须有受管来源',
      );
    });

    test('.torrent 任务：元数据先落盘（<jobId>.torrent），hash 取自 metainfo', () async {
      final Directory manualDir = await Directory.systemTemp.createTemp(
        'fushi-manual-torrents-',
      );
      addTearDown(() async {
        if (await manualDir.exists()) await manualDir.delete(recursive: true);
      });
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);
      final VideoDownloadPipelineService service = VideoDownloadPipelineService(
        hooks: testPipelineHooks(),
        database: environment.database,
        resourceRegistry: environment.resourceRegistry,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: environment.backend,
          identity: _expectedIdentity,
        ),
        scrapeCoordinator: environment.scrapeCoordinator,
        manualTorrentDirectory: manualDir,
        workerId: 'manual-metainfo-worker',
        pollInterval: const Duration(hours: 1),
      );
      addTearDown(service.dispose);
      final InspectedTorrentMetainfo metainfo = inspectTorrentMetainfo(
        _manualV1Metainfo(),
      );

      final String jobId = await service.enqueueManual(
        VideoDownloadManualEnqueueRequest(
          title: 'Manual Torrent',
          backendTarget: _expectedTarget,
          metainfo: metainfo,
          targetSourceId: environment.sourceId,
        ),
      );

      expect(
        File(p.join(manualDir.path, '$jobId.torrent')).existsSync(),
        isTrue,
        reason: '重启后 payload 从这份落盘元数据重新物化',
      );
      final VideoDownloadJobRow? job = await environment.database
          .getVideoDownloadJob(jobId);
      expect(job!.torrentHash, metainfo.torrentId);
      expect(job.magnetUri, isNull);
    });

    test('.torrent 任务在未配置落盘目录时显式拒绝', () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);
      await expectLater(
        environment.service.enqueueManual(
          VideoDownloadManualEnqueueRequest(
            title: 'x',
            backendTarget: _expectedTarget,
            metainfo: inspectTorrentMetainfo(_manualV1Metainfo()),
            targetSourceId: environment.sourceId,
          ),
        ),
        throwsA(isA<VideoDownloadPipelineActionRequired>()),
      );
    });

    test('发现域任务：策略 discovery-<kind>、无字幕、无目标来源；无 importer 拒绝', () async {
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
      addTearDown(environment.close);

      await expectLater(
        environment.service.enqueueManual(
          VideoDownloadManualEnqueueRequest(
            title: 'A Novel',
            backendTarget: _expectedTarget,
            magnetUri: manualMagnet,
            discoveryKind: DiscoveryMediaKind.novel,
          ),
        ),
        throwsA(isA<VideoDownloadPipelineActionRequired>()),
        reason: '本设备没接发现导入执行器时不能默默收下书任务',
      );

      final VideoDownloadPipelineService service = VideoDownloadPipelineService(
        hooks: testPipelineHooks(),
        database: environment.database,
        resourceRegistry: environment.resourceRegistry,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: environment.backend,
          identity: _expectedIdentity,
        ),
        scrapeCoordinator: environment.scrapeCoordinator,
        discoveryImporter:
            (DiscoveryMediaKind kind, List<String> paths) async =>
                const DiscoveryImportOutcome(importedCount: 1),
        workerId: 'manual-discovery-worker',
        pollInterval: const Duration(hours: 1),
      );
      addTearDown(service.dispose);

      final String jobId = await service.enqueueManual(
        VideoDownloadManualEnqueueRequest(
          title: 'A Novel',
          backendTarget: _expectedTarget,
          magnetUri: manualMagnet,
          discoveryKind: DiscoveryMediaKind.novel,
          // 故意同时给字幕策略与来源：发现域任务必须把它们归零。
          subtitlePolicy: VideoDownloadSubtitlePolicy.bestEffort,
          targetSourceId: environment.sourceId,
        ),
      );
      final VideoDownloadJobRow? job = await environment.database
          .getVideoDownloadJob(jobId);
      expect(job!.organizationPolicy, 'discovery-novel');
      expect(
        job.subtitlePolicy,
        VideoDownloadSubtitlePolicy.none.name,
        reason: '非视频内容没有字幕概念',
      );
      expect(job.targetSourceId, isNull, reason: '发现域任务不进受管视频来源');
      expect(job.mediaKind, DiscoveryMediaKind.novel.name);
    });
  });

  group('手动视频任务：只下选中文件 + 年份 + 作品身份（互联 / CLI 代下载）', () {
    Future<
      ({
        _PipelineEnvironment environment,
        _FakePausedMetainfoBackend backend,
        VideoDownloadPipelineService service,
      })
    >
    setUpSelective() async {
      final Directory manualDir = await Directory.systemTemp.createTemp(
        'fushi-video-select-',
      );
      addTearDown(() async {
        if (await manualDir.exists()) await manualDir.delete(recursive: true);
      });
      final _FakePausedMetainfoBackend backend = _FakePausedMetainfoBackend(
        fileCount: 3,
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      final VideoDownloadPipelineService service = VideoDownloadPipelineService(
        hooks: testPipelineHooks(),
        database: environment.database,
        resourceRegistry: environment.resourceRegistry,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: backend,
          identity: _expectedIdentity,
        ),
        scrapeCoordinator: environment.scrapeCoordinator,
        manualTorrentDirectory: manualDir,
        workerId: 'video-select-worker',
        pollInterval: const Duration(hours: 1),
      );
      addTearDown(service.dispose);
      return (environment: environment, backend: backend, service: service);
    }

    for (final bool deleteFiles in <bool>[false, true]) {
      test('选择下载拒绝接管后删除记录不碰原任务（deleteFiles=$deleteFiles）', () async {
        final (
          :_PipelineEnvironment environment,
          :_FakePausedMetainfoBackend backend,
          :VideoDownloadPipelineService service,
        ) = await setUpSelective();
        final InspectedTorrentMetainfo metainfo = inspectTorrentMetainfo(
          _manualPackMetainfo(),
        );
        final String hash = metainfo.torrentId.toLowerCase();
        backend.held.add(hash);
        final String jobId = await service.enqueueManual(
          VideoDownloadManualEnqueueRequest(
            title: 'Existing pack',
            backendTarget: _expectedTarget,
            metainfo: metainfo,
            selectedFileIndexes: <int>{1},
            targetSourceId: environment.sourceId,
          ),
        );
        final VideoDownloadJobRow refused = await _waitForJob(
          environment.database,
          jobId,
          (VideoDownloadJobRow row) =>
              row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
        );
        expect(refused.lastError, contains('already exists'));
        expect(refused.torrentHash, hash);
        expect(refused.backendTaskId, isNull);
        expect((await service.loadJobDetails(jobId)).backend, isNull);
        await service.deleteJob(jobId, deleteFiles: deleteFiles);
        expect(await environment.database.getVideoDownloadJob(jobId), isNull);
        expect(backend.held, <String>{hash});
        expect(backend.removeDeleteFiles, isEmpty);
        expect(backend.pausedAdds, isEmpty);
      });
    }

    test('只有选中的文件交给后端下载，其余标 skip；年份与 TMDB 身份落任务行', () async {
      final (
        :_PipelineEnvironment environment,
        :_FakePausedMetainfoBackend backend,
        :VideoDownloadPipelineService service,
      ) = await setUpSelective();
      final FushiDatabase database = environment.database;
      final InspectedTorrentMetainfo metainfo = inspectTorrentMetainfo(
        _manualPackMetainfo(),
      );

      final String jobId = await service.enqueueManual(
        VideoDownloadManualEnqueueRequest(
          title: 'Doraemon Movie 10',
          backendTarget: _expectedTarget,
          metainfo: metainfo,
          selectedFileIndexes: <int>{1},
          year: 1989,
          metadataProvider: 'tmdb',
          externalId: '12345',
          targetSourceId: environment.sourceId,
        ),
      );

      final VideoDownloadJobRow job = (await database.getVideoDownloadJob(
        jobId,
      ))!;
      expect(job.year, 1989, reason: '手动任务不再把年份写死成 null');
      expect(job.metadataProvider, 'tmdb');
      expect(job.externalId, '12345');
      final VideoMetadataLookup? lookup = videoDownloadJobConfirmedLookup(job);
      expect(
        lookup?.provider,
        VideoMetadataProviderKind.tmdb,
        reason: '有确认身份 → import 后进 scrape 阶段按这个身份直取，不按标题搜',
      );
      expect(lookup?.externalId, '12345');
      expect(lookup?.mediaKind, VideoMetadataMediaKind.movie);
      expect(
        <int?, bool>{
          for (final VideoDownloadJobFileRow row
              in await database.getVideoDownloadJobFiles(jobId))
            row.backendFileIndex: row.selected,
        },
        <int, bool>{0: false, 1: true, 2: false},
      );

      service.wake();
      // 屏障：任务回到 download 且没人认领时，前一轮的副作用都已落地。
      await _waitForJob(
        database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.stage == VideoDownloadJobStage.download &&
            row.claimedBy == null,
      );
      expect(backend.pausedAdds, <String>[
        metainfo.torrentId.toLowerCase(),
      ], reason: '选择性任务以暂停态加入，设好优先级再开始');
      expect(backend.priorities, <int, TorrentFilePriority>{
        0: TorrentFilePriority.skip,
        1: TorrentFilePriority.normal,
        2: TorrentFilePriority.skip,
      });
    });

    test('选中全部文件 = 整颗 torrent：不落选择行（否则 add 阶段判选择不完整卡死）', () async {
      final (
        :_PipelineEnvironment environment,
        backend: _,
        :VideoDownloadPipelineService service,
      ) = await setUpSelective();
      final String jobId = await service.enqueueManual(
        VideoDownloadManualEnqueueRequest(
          title: 'Whole Pack',
          backendTarget: _expectedTarget,
          metainfo: inspectTorrentMetainfo(_manualPackMetainfo()),
          selectedFileIndexes: <int>{0, 1, 2},
          targetSourceId: environment.sourceId,
        ),
      );
      expect(
        await environment.database.getVideoDownloadJobFiles(jobId),
        isEmpty,
      );
    });

    test('单文件种子传 [0] = 整颗 torrent：同样不落选择行', () async {
      final (
        :_PipelineEnvironment environment,
        backend: _,
        :VideoDownloadPipelineService service,
      ) = await setUpSelective();
      final String jobId = await service.enqueueManual(
        VideoDownloadManualEnqueueRequest(
          title: 'Single',
          backendTarget: _expectedTarget,
          metainfo: inspectTorrentMetainfo(_manualV1Metainfo()),
          selectedFileIndexes: <int>{0},
          targetSourceId: environment.sourceId,
        ),
      );
      expect(
        await environment.database.getVideoDownloadJobFiles(jobId),
        isEmpty,
      );
    });

    test('重启恢复：旧版本落库的「全选」文件行按整颗 torrent 投递，不卡「选择不完整」', () async {
      final (
        :_PipelineEnvironment environment,
        :_FakePausedMetainfoBackend backend,
        :VideoDownloadPipelineService service,
      ) = await setUpSelective();
      final FushiDatabase database = environment.database;
      final InspectedTorrentMetainfo metainfo = inspectTorrentMetainfo(
        _manualPackMetainfo(),
      );
      final String jobId = await service.enqueueManual(
        VideoDownloadManualEnqueueRequest(
          title: 'Legacy Whole Pack',
          backendTarget: _expectedTarget,
          metainfo: metainfo,
          selectedFileIndexes: <int>{1},
          targetSourceId: environment.sourceId,
        ),
      );
      // 降级逻辑上线前（develop 上 #2015 的入口）建的任务：文件行全是 selected。
      final int now = DateTime.now().millisecondsSinceEpoch;
      for (final VideoDownloadJobFileRow row
          in await database.getVideoDownloadJobFiles(jobId)) {
        await database.upsertVideoDownloadJobFile(
          VideoDownloadJobFilesCompanion(
            jobId: Value<String>(jobId),
            backendFileIndex: Value<int?>(row.backendFileIndex),
            originalRelativePath: Value<String>(row.originalRelativePath),
            currentRelativePath: Value<String>(row.currentRelativePath),
            kind: Value<String>(row.kind),
            sizeBytes: Value<int?>(row.sizeBytes),
            selected: const Value<bool>(true),
            status: const Value<String>(VideoDownloadJobFileStatus.pending),
            createdAt: Value<int>(row.createdAt),
            updatedAt: Value<int>(now),
          ),
        );
      }
      expect(
        (await database.getVideoDownloadJobFiles(
          jobId,
        )).every((VideoDownloadJobFileRow row) => row.selected),
        isTrue,
      );

      service.wake();
      final VideoDownloadJobRow job = await _waitForJob(
        database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.claimedBy == null &&
            (row.stage == VideoDownloadJobStage.download ||
                row.lifecycle != VideoDownloadJobLifecycle.active),
      );
      expect(
        job.lifecycle,
        VideoDownloadJobLifecycle.active,
        reason: job.lastError ?? '',
      );
      expect(job.stage, VideoDownloadJobStage.download);
      expect(job.lastError, isNull);
      expect(backend.pausedAdds, isEmpty, reason: '全选不走暂停 + 写优先级');
      expect(backend.wholeAdds, <String>[metainfo.torrentId.toLowerCase()]);
      expect(backend.priorities, isEmpty);
    });

    test('显式 AniDB 身份也能直取（默认主源），MAL 同理', () async {
      final (
        :_PipelineEnvironment environment,
        backend: _,
        :VideoDownloadPipelineService service,
      ) = await setUpSelective();
      for (final (String provider, VideoMetadataProviderKind kind)
          in <(String, VideoMetadataProviderKind)>[
            ('anidb', VideoMetadataProviderKind.anidb),
            ('mal', VideoMetadataProviderKind.mal),
          ]) {
        final String jobId = await service.enqueueManual(
          VideoDownloadManualEnqueueRequest(
            title: 'Movie $provider',
            backendTarget: _expectedTarget,
            magnetUri: provider == 'anidb'
                ? 'magnet:?xt=urn:btih:${'a' * 40}'
                : 'magnet:?xt=urn:btih:${'b' * 40}',
            metadataProvider: provider,
            externalId: '777',
            targetSourceId: environment.sourceId,
          ),
        );
        final VideoMetadataLookup? lookup = videoDownloadJobConfirmedLookup(
          (await environment.database.getVideoDownloadJob(jobId))!,
        );
        expect(lookup?.provider, kind, reason: provider);
        expect(lookup?.externalId, '777');
      }
    });
  });

  group('同包多卷选择（CoreAudio/TMW，BUG-2764）', () {
    test('后一卷排队等上一卷让出 torrent，而不是创建失败；同一卷再点被识别为已在队列', () async {
      final Directory manualDir = await Directory.systemTemp.createTemp(
        'fushi-pack-torrents-',
      );
      addTearDown(() async {
        if (await manualDir.exists()) await manualDir.delete(recursive: true);
      });
      final _FakePausedMetainfoBackend backend = _FakePausedMetainfoBackend(
        fileCount: 3,
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      final FushiDatabase database = environment.database;
      final VideoDownloadPipelineService service = VideoDownloadPipelineService(
        hooks: testPipelineHooks(),
        database: database,
        resourceRegistry: environment.resourceRegistry,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: backend,
          identity: _expectedIdentity,
        ),
        scrapeCoordinator: environment.scrapeCoordinator,
        manualTorrentDirectory: manualDir,
        workerId: 'pack-selection-worker',
        pollInterval: const Duration(hours: 1),
      );
      addTearDown(service.dispose);
      final InspectedTorrentMetainfo metainfo = inspectTorrentMetainfo(
        _manualPackMetainfo(),
      );
      final String hash = metainfo.torrentId.toLowerCase();
      Future<String> enqueueVolume(int index) => service.enqueueManual(
        VideoDownloadManualEnqueueRequest(
          title: 'Volume $index',
          backendTarget: _expectedTarget,
          metainfo: metainfo,
          selectedFileIndexes: <int>{index},
          discoveryKind: DiscoveryMediaKind.audiobook,
          importAfterDownload: false,
        ),
      );

      final String first = await enqueueVolume(0);
      // 用户原始失败：同包第二卷在这里抛「already managed」→「无法创建下载」。
      final String second = await enqueueVolume(1);
      await expectLater(
        enqueueVolume(1),
        throwsA(isA<VideoDownloadAlreadyQueued>()),
        reason: '同一卷点两次不能排出两个下载同一文件的任务',
      );
      expect((await database.getVideoDownloadJob(first))!.torrentHash, hash);
      final VideoDownloadJobRow queued = (await database.getVideoDownloadJob(
        second,
      ))!;
      expect(
        queued.torrentHash,
        isNull,
        reason: '排队的任务不占 (fingerprint, torrent_hash) 唯一槽位',
      );
      expect(queued.selectedResourceId.toLowerCase(), hash);

      service.wake();
      await _waitForJob(
        database,
        first,
        (VideoDownloadJobRow row) =>
            row.stage == VideoDownloadJobStage.download &&
            row.claimedBy == null,
      );
      final VideoDownloadJobRow waiting = await _waitForJob(
        database,
        second,
        (VideoDownloadJobRow row) =>
            row.claimedBy == null && row.nextAttemptAt != null,
      );
      expect(waiting.stage, VideoDownloadJobStage.enqueue);
      expect(
        waiting.lifecycle,
        VideoDownloadJobLifecycle.active,
        reason: '等同包持有者不是故障，不能进「需要处理」',
      );
      expect(waiting.lastError, isNull);
      expect(waiting.attemptCount, 0, reason: '排队等待不耗重试预算');
      expect(waiting.torrentHash, isNull);
      expect(backend.pausedAdds, <String>[
        hash,
      ], reason: '后端里同一颗 torrent 同时只归一个任务');
      expect(backend.priorities, <int, TorrentFilePriority>{
        0: TorrentFilePriority.normal,
        1: TorrentFilePriority.skip,
        2: TorrentFilePriority.skip,
      });

      // 上一卷完成：只下载型任务把 torrent 从后端摘掉并让出槽位（与
      // _resolveDiscoveryDownloadPaths 收尾同形）。
      await backend.removeTorrent(hash);
      await database.updateVideoDownloadJob(
        first,
        const VideoDownloadJobsCompanion(
          lifecycle: Value<String>(VideoDownloadJobLifecycle.completed),
          backendTaskId: Value<String?>(null),
          torrentHash: Value<String?>(null),
        ),
      );
      await database.updateVideoDownloadJob(
        second,
        const VideoDownloadJobsCompanion(nextAttemptAt: Value<int?>(null)),
      );
      service.wake();
      final VideoDownloadJobRow tookOver = await _waitForJob(
        database,
        second,
        (VideoDownloadJobRow row) =>
            row.stage == VideoDownloadJobStage.download &&
            row.claimedBy == null,
      );
      expect(tookOver.torrentHash, hash);
      expect(tookOver.lastError, isNull);
      expect(backend.pausedAdds, <String>[hash, hash]);
      expect(backend.priorities, <int, TorrentFilePriority>{
        0: TorrentFilePriority.skip,
        1: TorrentFilePriority.normal,
        2: TorrentFilePriority.skip,
      });
    });
  });

  group('skipDownloadExtras', () {
    List<TorrentFileEntry> mixedFiles() => <TorrentFileEntry>[
      const TorrentFileEntry(
        name: 'Show/EP01.mkv',
        size: 4,
        progress: 0.5,
        index: 0,
      ),
      const TorrentFileEntry(
        name: 'Show/EP02.mkv',
        size: 4,
        progress: 0.5,
        index: 1,
      ),
      const TorrentFileEntry(
        name: 'Show/SPs/NCOP.mkv',
        size: 4,
        progress: 0,
        index: 2,
      ),
      const TorrentFileEntry(
        name: 'Show/PV/PV1.mp4',
        size: 4,
        progress: 0,
        index: 3,
      ),
    ];

    Future<_PipelineEnvironment> createEnvironment(
      _FakeDetailTorrentBackend backend, {
      bool Function()? skipDownloadExtras,
    }) async {
      late _PipelineEnvironment environment;
      late Directory downloadDirectory;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        skipDownloadExtras: skipDownloadExtras,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: backend,
          identity: _expectedIdentity,
          pathMappings: <VideoDownloadPathMapping>[
            VideoDownloadPathMapping(
              remoteRoot: '/downloads',
              localRoot: downloadDirectory.path,
            ),
            VideoDownloadPathMapping(
              remoteRoot: '/media',
              localRoot: environment.root.path,
            ),
          ],
        ),
      );
      downloadDirectory = Directory(p.join(environment.root.path, 'incoming'));
      await downloadDirectory.create(recursive: true);
      return environment;
    }

    /// 跑一轮下载观察：唤醒后等到本轮释放 claim。
    Future<void> observeOnce(
      _PipelineEnvironment environment,
      String jobId,
    ) async {
      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(nextAttemptAt: Value<int?>(null)),
      );
      environment.service.wake();
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.claimedBy == null && row.nextAttemptAt != null,
      );
    }

    test('下载途中跳过特典文件，完成后只整理正片', () async {
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.4)],
        files: mixedFiles(),
      );
      final _PipelineEnvironment environment = await createEnvironment(
        backend,
        skipDownloadExtras: () => true,
      );
      addTearDown(environment.close);
      const String jobId = 'skip-extras-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
        subtitlePolicy: VideoDownloadSubtitlePolicy.none,
      );

      await observeOnce(environment, jobId);

      expect(backend.priorities, <int, TorrentFilePriority>{
        2: TorrentFilePriority.skip,
        3: TorrentFilePriority.skip,
      });
      final List<VideoDownloadJobFileRow> rows = await environment.database
          .getVideoDownloadJobFiles(jobId);
      final Map<int, VideoDownloadJobFileRow> byIndex =
          <int, VideoDownloadJobFileRow>{
            for (final VideoDownloadJobFileRow row in rows)
              row.backendFileIndex!: row,
          };
      expect(byIndex.keys.toSet(), <int>{0, 1, 2, 3});
      expect(byIndex[0]!.selected, isTrue);
      expect(byIndex[1]!.selected, isTrue);
      expect(byIndex[2]!.selected, isFalse);
      expect(byIndex[3]!.selected, isFalse);
      expect(byIndex[2]!.status, VideoDownloadJobFileStatus.skipped);
      expect(byIndex[0]!.status, VideoDownloadJobFileStatus.downloading);

      // 第二轮仍未完成：已决定过，不再重复写优先级。
      backend.priorities.clear();
      await observeOnce(environment, jobId);
      expect(backend.priorities, isEmpty);

      backend.snapshots[0] = _completeSnapshot();
      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(nextAttemptAt: Value<int?>(null)),
      );
      environment.service.wake();
      final VideoDownloadJobRow done = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle != VideoDownloadJobLifecycle.active,
      );
      expect(
        done.lifecycle,
        VideoDownloadJobLifecycle.completed,
        reason: '${done.lastError}',
      );
      expect(backend.renamedIndexes..sort(), <int>[
        0,
        1,
      ], reason: '被跳过的特典不改名、不落位');
      final List<VideoDownloadJobFileRow> finalRows = await environment.database
          .getVideoDownloadJobFiles(jobId);
      for (final VideoDownloadJobFileRow row in finalRows) {
        if (row.backendFileIndex! >= 2) {
          expect(row.selected, isFalse);
          expect(row.status, VideoDownloadJobFileStatus.skipped);
          expect(row.finalAbsolutePath, isNull);
          expect(row.targetRelativePath, isNull);
        } else {
          expect(row.kind, 'video');
          expect(row.finalAbsolutePath, isNotNull);
        }
      }
      expect(
        (await environment.database.allVideoBooks()).length,
        2,
        reason: '只有两集正片入库',
      );
    });

    test('整个种子都是特典时一个也不跳', () async {
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.4)],
        files: <TorrentFileEntry>[
          const TorrentFileEntry(
            name: 'Show/SPs/NCOP.mkv',
            size: 4,
            progress: 0,
            index: 0,
          ),
          const TorrentFileEntry(
            name: 'Show/PV/PV1.mp4',
            size: 4,
            progress: 0,
            index: 1,
          ),
        ],
      );
      final _PipelineEnvironment environment = await createEnvironment(
        backend,
        skipDownloadExtras: () => true,
      );
      addTearDown(environment.close);
      const String jobId = 'all-extras-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );

      await observeOnce(environment, jobId);

      expect(backend.priorities, isEmpty);
      expect(
        await environment.database.getVideoDownloadJobFiles(jobId),
        isEmpty,
      );
    });

    test('没有特典的种子只判一次，之后的轮询不再列文件', () async {
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.4)],
        files: <TorrentFileEntry>[
          const TorrentFileEntry(
            name: 'Show/EP01.mkv',
            size: 4,
            progress: 0.5,
            index: 0,
          ),
          const TorrentFileEntry(
            name: 'Show/EP02.mkv',
            size: 4,
            progress: 0.5,
            index: 1,
          ),
        ],
      );
      final _PipelineEnvironment environment = await createEnvironment(
        backend,
        skipDownloadExtras: () => true,
      );
      addTearDown(environment.close);
      const String jobId = 'no-extras-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );

      for (int round = 0; round < 3; round++) {
        await observeOnce(environment, jobId);
      }

      expect(backend.listFilesCalls, 1);
      expect(backend.priorities, isEmpty);
      expect(
        await environment.database.getVideoDownloadJobFiles(jobId),
        isEmpty,
        reason: '不落全选文件行，保持既有非选择性路径',
      );
    });

    test('自动跳过特典的任务丢了后端任务：磁力整颗重加，下一轮补写 skip 优先级', () async {
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.4)],
        files: mixedFiles(),
      );
      final _PipelineEnvironment environment = await createEnvironment(
        backend,
        skipDownloadExtras: () => true,
      );
      addTearDown(environment.close);
      const String jobId = 'extras-rewind-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );
      await observeOnce(environment, jobId);
      expect(backend.priorities.keys.toSet(), <int>{2, 3});

      // 内置引擎快速恢复丢失：后端里没有这颗 torrent 了。
      backend.snapshots.clear();
      backend.priorities.clear();
      backend.beforeAdd = () async {
        backend.snapshots.add(_downloadingSnapshot(progress: 0.1));
      };
      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(nextAttemptAt: Value<int?>(null)),
      );
      environment.service.wake();
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.stage == VideoDownloadJobStage.enqueue && row.claimedBy == null,
      );

      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(nextAttemptAt: Value<int?>(null)),
      );
      environment.service.wake();
      final VideoDownloadJobRow readded = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.stage == VideoDownloadJobStage.download &&
            row.claimedBy == null,
      );
      expect(
        readded.lifecycle,
        VideoDownloadJobLifecycle.active,
        reason: '${readded.lastError}',
      );
      expect(backend.addCalls, 1, reason: '磁力走普通整颗添加，不要求 .torrent 元数据');

      await observeOnce(environment, jobId);
      expect(backend.priorities, <int, TorrentFilePriority>{
        2: TorrentFilePriority.skip,
        3: TorrentFilePriority.skip,
      });
      final List<VideoDownloadJobFileRow> rows = await environment.database
          .getVideoDownloadJobFiles(jobId);
      expect(rows.length, 4, reason: '不重复写行');

      // 本进程已补写过：后续轮询不再重复写。
      backend.priorities.clear();
      await observeOnce(environment, jobId);
      expect(backend.priorities, isEmpty);
    });

    test('自动跳过特典的任务删除时整颗连文件删', () async {
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.4)],
        files: mixedFiles(),
      );
      final _PipelineEnvironment environment = await createEnvironment(
        backend,
        skipDownloadExtras: () => true,
      );
      addTearDown(environment.close);
      const String jobId = 'extras-delete-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );
      await observeOnce(environment, jobId);
      expect(
        (await environment.database.getVideoDownloadJobFiles(jobId))
            .where((VideoDownloadJobFileRow row) => !row.selected)
            .map((VideoDownloadJobFileRow row) => row.kind)
            .toSet(),
        <String>{'extra'},
      );

      await environment.service.deleteJob(jobId, deleteFiles: true);

      expect(backend.removeDeleteFiles, <bool>[true]);
      expect(await environment.database.getVideoDownloadJob(jobId), isNull);
    });

    test('用户亲手选文件的任务仍走选择性路径（重投要元数据、删除不连合集）', () async {
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[],
        files: mixedFiles(),
      );
      final _PipelineEnvironment environment = await createEnvironment(
        backend,
        skipDownloadExtras: () => true,
      );
      addTearDown(environment.close);
      const String jobId = 'user-selection-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.enqueue,
      );
      final int now = DateTime.now().millisecondsSinceEpoch;
      for (final TorrentFileEntry file in mixedFiles()) {
        await environment.database.upsertVideoDownloadJobFile(
          VideoDownloadJobFilesCompanion.insert(
            jobId: jobId,
            backendFileIndex: Value<int?>(file.index),
            originalRelativePath: file.name,
            currentRelativePath: file.name,
            kind: const Value<String>('other'),
            selected: Value<bool>(file.index == 0),
            createdAt: now,
            updatedAt: now,
          ),
        );
      }

      environment.service.wake();
      final VideoDownloadJobRow job = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
      );
      expect(job.lastError, contains('single-file selection'));
      expect(backend.addCalls, 0);

      await environment.service.deleteJob(jobId, deleteFiles: true);
      expect(backend.removeDeleteFiles, <bool>[false]);
    });

    test('开关未装配或关闭时行为不变', () async {
      for (final bool Function()? toggle in <bool Function()?>[
        null,
        () => false,
      ]) {
        final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
          snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.4)],
          files: mixedFiles(),
        );
        final _PipelineEnvironment environment = await createEnvironment(
          backend,
          skipDownloadExtras: toggle,
        );
        const String jobId = 'no-skip-job';
        await environment.insertJob(
          jobId: jobId,
          stage: VideoDownloadJobStage.download,
        );

        await observeOnce(environment, jobId);

        expect(backend.priorities, isEmpty);
        expect(backend.listFilesCalls, 0, reason: '未完成时不该去列文件');
        expect(
          await environment.database.getVideoDownloadJobFiles(jobId),
          isEmpty,
        );
        await environment.close();
      }
    });

    test('磁力元数据未到（文件列表为空）时本轮不动，下一轮再判', () async {
      final List<TorrentFileEntry> files = <TorrentFileEntry>[];
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0)],
        files: files,
      );
      final _PipelineEnvironment environment = await createEnvironment(
        backend,
        skipDownloadExtras: () => true,
      );
      addTearDown(environment.close);
      const String jobId = 'metadata-pending-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );

      await observeOnce(environment, jobId);
      expect(backend.priorities, isEmpty);
      expect(
        await environment.database.getVideoDownloadJobFiles(jobId),
        isEmpty,
      );

      files.addAll(mixedFiles());
      await observeOnce(environment, jobId);
      expect(backend.priorities.keys.toSet(), <int>{2, 3});
      expect(
        (await environment.database.getVideoDownloadJobFiles(jobId)).length,
        4,
      );
    });

    test('后端拒绝写优先级时不落文件行，下一轮重试', () async {
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.4)],
        files: mixedFiles(),
      )..priorityResult = false;
      final _PipelineEnvironment environment = await createEnvironment(
        backend,
        skipDownloadExtras: () => true,
      );
      addTearDown(environment.close);
      const String jobId = 'priority-rejected-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );

      await observeOnce(environment, jobId);
      expect(
        await environment.database.getVideoDownloadJobFiles(jobId),
        isEmpty,
      );
      final VideoDownloadJobRow? job = await environment.database
          .getVideoDownloadJob(jobId);
      expect(job!.lifecycle, VideoDownloadJobLifecycle.active);
      expect(job.attemptCount, 0);

      backend.priorityResult = true;
      await observeOnce(environment, jobId);
      expect(
        (await environment.database.getVideoDownloadJobFiles(jobId)).length,
        4,
      );
    });
  });

  group('importWhileDownloading（边下边播，design-b3-n1-play-while-dl）', () {
    List<TorrentFileEntry> episodeFiles() => <TorrentFileEntry>[
      const TorrentFileEntry(
        name: 'Show/EP01.mkv',
        size: 4,
        progress: 1,
        index: 0,
      ),
      const TorrentFileEntry(
        name: 'Show/EP02.mkv',
        size: 4,
        progress: 0.2,
        index: 1,
      ),
    ];

    Future<_PipelineEnvironment> createEnvironment(
      _FakeDetailTorrentBackend backend,
    ) async {
      late _PipelineEnvironment environment;
      late Directory downloadDirectory;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: backend,
          identity: _expectedIdentity,
          pathMappings: <VideoDownloadPathMapping>[
            VideoDownloadPathMapping(
              remoteRoot: '/downloads',
              localRoot: downloadDirectory.path,
            ),
            VideoDownloadPathMapping(
              remoteRoot: '/media',
              localRoot: environment.root.path,
            ),
          ],
        ),
      );
      downloadDirectory = Directory(p.join(environment.root.path, 'incoming'));
      await downloadDirectory.create(recursive: true);
      return environment;
    }

    // 第 1 次读库在登记请求之前，第 2 次在登记之后。
    for (final int call in <int>[1, 2]) {
      test('第 $call 次核对任务时管线停下：请求报错，不永远挂着', () async {
        final _ClaimHookDatabase database = _ClaimHookDatabase();
        final _PipelineEnvironment environment =
            await _PipelineEnvironment.create(
              backend: _FakeTorrentBackend(),
              database: database,
            );
        addTearDown(environment.close);
        await environment.insertJob(
          jobId: 'early-stop',
          stage: VideoDownloadJobStage.download,
        );
        database.afterGetJob = (int n) async {
          if (n == call) await environment.service.dispose();
        };
        await expectLater(
          environment.service.importWhileDownloading('early-stop'),
          throwsA(isA<VideoDownloadPipelineActionRequired>()),
        );
      });
    }

    test('下载途中整理 + 入库并写标记，任务留在下载阶段；下完认领已落位文件、照常走完', () async {
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.6)],
        files: episodeFiles(),
      );
      final _PipelineEnvironment environment = await createEnvironment(backend);
      addTearDown(environment.close);
      const String jobId = 'early-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
        subtitlePolicy: VideoDownloadSubtitlePolicy.none,
      );
      final VideoDownloadJobRow before = (await environment.database
          .getVideoDownloadJob(jobId))!;
      expect(
        videoDownloadJobEarlyImport(before, admitted: false).canRequest,
        isTrue,
      );

      expect(
        await environment.service.importWhileDownloading(jobId),
        VideoDownloadEarlyImport.imported,
      );

      // 请求在下载阶段的租约里处理完，本轮照常释放、等下一轮观察。
      final VideoDownloadJobRow early = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.claimedBy == null && row.nextAttemptAt != null,
      );
      expect(early.importedEarlyAt, isNotNull);
      expect(early.stage, VideoDownloadJobStage.download);
      expect(early.lifecycle, VideoDownloadJobLifecycle.active);
      expect(
        (await videoDownloadJobEarlyImportOf(
          environment.database,
          early,
        )).status,
        VideoDownloadEarlyImportStatus.admitted,
        reason: '库里有条目才算已入库',
      );
      expect(
        (await videoDownloadJobEarlyImportOf(
          environment.database,
          early,
        )).canRequest,
        isFalse,
        reason: '入库成功之后不再提供入口',
      );
      expect(backend.renamedIndexes..sort(), <int>[0, 1]);
      final List<VideoDownloadJobFileRow> placed = await environment.database
          .getVideoDownloadJobFiles(jobId);
      expect(placed, hasLength(2));
      for (final VideoDownloadJobFileRow row in placed) {
        expect(row.kind, 'video');
        expect(row.finalAbsolutePath, isNotNull);
        expect(
          row.status,
          VideoDownloadJobFileStatus.downloading,
          reason: '文件还没下完，状态不提前写成已整理 / 已入库',
        );
      }
      expect(
        (await environment.database.allVideoBooks()).length,
        2,
        reason: '没下完的集也先入库（库里显示缺失）',
      );

      // 下载途中文件只有半截：来源扫描的补算（或提前入库当场）记下的是半截内容的指纹。
      final DateTime halfWrittenAt = DateTime(2026, 1, 1);
      for (final VideoDownloadJobFileRow row in placed) {
        final File file = File(
          rootRegistry.localPathOrEmpty(row.finalAbsolutePath!),
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(<int>[1, 2]);
        await file.setLastModified(halfWrittenAt);
      }
      await backfillVideoContentFingerprints(environment.database);
      for (final VideoBookRow book
          in await environment.database.allVideoBooks()) {
        expect(
          (await environment.database.videoContentFingerprintOf(
            book.bookUid,
          ))?.fileSizeBytes,
          2,
        );
      }

      // 后端下完：文件已在提前整理落的位置（真实后端里种子一直写在那儿）。
      for (final VideoDownloadJobFileRow row in placed) {
        final File file = File(
          rootRegistry.localPathOrEmpty(row.finalAbsolutePath!),
        );
        await file.writeAsBytes(<int>[1, 2, 3, 4]);
        await file.setLastModified(DateTime(2026, 1, 2));
      }
      backend.snapshots[0] = _completeSnapshot();
      final int renamesBefore = backend.renamedIndexes.length;
      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(nextAttemptAt: Value<int?>(null)),
      );
      environment.service.wake();
      final VideoDownloadJobRow done = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle != VideoDownloadJobLifecycle.active,
      );
      expect(
        done.lifecycle,
        VideoDownloadJobLifecycle.completed,
        reason: '${done.lastError}',
      );
      expect(
        backend.renamedIndexes.length,
        renamesBefore,
        reason: '整理阶段认领已落位文件，不重算计划再改名',
      );
      expect(
        (await environment.database.allVideoBooks()).length,
        2,
        reason: '下完那次入库同路径复用，不重复建条目',
      );
      for (final VideoDownloadJobFileRow row
          in await environment.database.getVideoDownloadJobFiles(jobId)) {
        expect(row.status, VideoDownloadJobFileStatus.imported);
      }
      for (final VideoBookRow book
          in await environment.database.allVideoBooks()) {
        final VideoContentFingerprintRow? fingerprint = await environment
            .database
            .videoContentFingerprintOf(book.bookUid);
        expect(
          fingerprint?.fileSizeBytes,
          4,
          reason: '下完那次入库按完整文件改正提前入库时的半截指纹',
        );
        expect(
          fingerprint?.fingerprint,
          (await computeVideoContentFingerprint(
            rootRegistry.localPathOrEmpty(book.videoPath),
          ))?.value,
        );
      }
    });

    test('只有原盘的载荷：落位之前就拒绝，后端不改名不挪位置、标记为空', () async {
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.4)],
        files: <TorrentFileEntry>[
          for (final (int i, String name) in <String>[
            'Movie BD/BDMV/index.bdmv',
            'Movie BD/BDMV/MovieObject.bdmv',
            'Movie BD/BDMV/PLAYLIST/00001.mpls',
            'Movie BD/BDMV/CLIPINF/00001.clpi',
            'Movie BD/BDMV/STREAM/00001.m2ts',
          ].indexed)
            TorrentFileEntry(name: name, size: 4, progress: 0.4, index: i),
        ],
      );
      final _PipelineEnvironment environment = await createEnvironment(backend);
      addTearDown(environment.close);
      const String jobId = 'early-disc';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
        subtitlePolicy: VideoDownloadSubtitlePolicy.none,
      );

      await expectLater(
        environment.service.importWhileDownloading(jobId),
        throwsA(
          isA<VideoDownloadPipelineActionRequired>().having(
            (VideoDownloadPipelineActionRequired e) => e.toString(),
            'message',
            contains('Disc releases'),
          ),
        ),
      );
      final VideoDownloadJobRow after = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.claimedBy == null && row.nextAttemptAt != null,
      );
      expect(backend.renamedIndexes, isEmpty);
      expect(backend.moveStorageCalls, 0);
      expect(after.importedEarlyAt, isNull);
      expect(after.filesOutsideManagedSource, isTrue);
      expect(after.stage, VideoDownloadJobStage.download);
      expect(after.lifecycle, VideoDownloadJobLifecycle.active);
      expect(await environment.database.allVideoBooks(), isEmpty);
    });

    test('落位之后入库失败：标记已写（文件已在来源里），下完由整理认领并照常入库', () async {
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.6)],
        files: episodeFiles(),
      );
      final _PipelineEnvironment environment = await createEnvironment(backend);
      addTearDown(environment.close);
      const String jobId = 'early-admit-fails';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
        subtitlePolicy: VideoDownloadSubtitlePolicy.none,
      );
      // 入库那一步失败（写视频行被数据库拒绝）。
      await environment.database.customStatement(
        'CREATE TEMP TRIGGER reject_video_books BEFORE INSERT ON video_books '
        "BEGIN SELECT RAISE(ABORT, 'admission rejected'); END",
      );

      await expectLater(
        environment.service.importWhileDownloading(jobId),
        throwsA(anything),
      );
      final VideoDownloadJobRow early = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.claimedBy == null && row.nextAttemptAt != null,
      );
      expect(backend.moveStorageCalls, 1, reason: '种子已挪进来源');
      expect(early.importedEarlyAt, isNotNull, reason: '文件已在来源里，标记必须跟着成立');
      expect(early.filesOutsideManagedSource, isFalse);
      expect(early.targetSourceRebindable, isFalse);
      expect(early.stage, VideoDownloadJobStage.download);
      expect(early.lifecycle, VideoDownloadJobLifecycle.active);
      expect(await environment.database.allVideoBooks(), isEmpty);

      await environment.database.customStatement(
        'DROP TRIGGER reject_video_books',
      );
      for (final VideoDownloadJobFileRow row
          in await environment.database.getVideoDownloadJobFiles(jobId)) {
        final File file = File(
          rootRegistry.localPathOrEmpty(row.finalAbsolutePath!),
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(<int>[1, 2, 3, 4]);
      }
      backend.snapshots[0] = _completeSnapshot();
      final int renamesBefore = backend.renamedIndexes.length;
      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(nextAttemptAt: Value<int?>(null)),
      );
      environment.service.wake();
      final VideoDownloadJobRow done = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle != VideoDownloadJobLifecycle.active,
      );
      expect(
        done.lifecycle,
        VideoDownloadJobLifecycle.completed,
        reason: '${done.lastError}',
      );
      expect(backend.renamedIndexes.length, renamesBefore);
      expect((await environment.database.allVideoBooks()).length, 2);
    });

    test('落位后入库失败：状态是「已放进来源、未入库」且入口保留；重试认领已落位文件、不重复改名、不重复建条目', () async {
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.6)],
        files: episodeFiles(),
      );
      final _PipelineEnvironment environment = await createEnvironment(backend);
      addTearDown(environment.close);
      const String jobId = 'early-admit-retry';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
        subtitlePolicy: VideoDownloadSubtitlePolicy.none,
      );
      await environment.database.customStatement(
        'CREATE TEMP TRIGGER reject_video_books BEFORE INSERT ON video_books '
        "BEGIN SELECT RAISE(ABORT, 'admission rejected'); END",
      );
      await expectLater(
        environment.service.importWhileDownloading(jobId),
        throwsA(anything),
      );
      final VideoDownloadJobRow failed = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.claimedBy == null && row.nextAttemptAt != null,
      );
      expect(failed.importedEarlyAt, isNotNull);
      final ({VideoDownloadEarlyImportStatus status, bool canRequest}) stuck =
          await videoDownloadJobEarlyImportOf(environment.database, failed);
      expect(stuck.status, VideoDownloadEarlyImportStatus.placedNotAdmitted);
      expect(stuck.canRequest, isTrue, reason: '库里没有条目，入口必须保留以便重试入库');

      await environment.database.customStatement(
        'DROP TRIGGER reject_video_books',
      );
      // 真实后端里改名是持久的：第一次提前整理改成功的名字，列文件时就是新名字。
      for (final VideoDownloadJobFileRow row
          in await environment.database.getVideoDownloadJobFiles(jobId)) {
        final TorrentFileEntry old = backend.files[row.backendFileIndex!];
        backend.files[row.backendFileIndex!] = TorrentFileEntry(
          name: row.targetRelativePath!,
          size: old.size,
          progress: old.progress,
          index: old.index,
        );
      }
      final int renamesBefore = backend.renamedIndexes.length;
      expect(
        await environment.service.importWhileDownloading(jobId),
        VideoDownloadEarlyImport.imported,
      );
      final VideoDownloadJobRow retried = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.claimedBy == null && row.nextAttemptAt != null,
      );
      expect(backend.renamedIndexes.length, renamesBefore, reason: '认领，不重新整理');
      expect(retried.importedEarlyAt, failed.importedEarlyAt);
      expect(
        (await videoDownloadJobEarlyImportOf(
          environment.database,
          retried,
        )).status,
        VideoDownloadEarlyImportStatus.admitted,
      );
      expect((await environment.database.allVideoBooks()).length, 2);

      // 条目已在：再点只会被拒（入口已收起），库里不会多出条目。
      await expectLater(
        environment.service.importWhileDownloading(jobId),
        throwsA(isA<VideoDownloadPipelineActionRequired>()),
      );
      expect((await environment.database.allVideoBooks()).length, 2);
    });

    test('元数据还没解析出文件：请求报错，任务原样继续下载', () async {
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0)],
        files: <TorrentFileEntry>[],
      );
      final _PipelineEnvironment environment = await createEnvironment(backend);
      addTearDown(environment.close);
      const String jobId = 'early-no-metadata';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
        subtitlePolicy: VideoDownloadSubtitlePolicy.none,
      );

      await expectLater(
        environment.service.importWhileDownloading(jobId),
        throwsA(isA<VideoDownloadPipelineActionRequired>()),
      );
      final VideoDownloadJobRow after = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.claimedBy == null && row.nextAttemptAt != null,
      );
      expect(after.lifecycle, VideoDownloadJobLifecycle.active);
      expect(after.stage, VideoDownloadJobStage.download);
      expect(after.importedEarlyAt, isNull);
      expect(
        await environment.database.getVideoDownloadJobFiles(jobId),
        isEmpty,
      );
    });

    test('不在下载中的任务直接拒绝，不登记请求', () async {
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[_completeSnapshot()],
        files: episodeFiles(),
      );
      final _PipelineEnvironment environment = await createEnvironment(backend);
      addTearDown(environment.close);
      await environment.insertJob(
        jobId: 'organizing',
        stage: VideoDownloadJobStage.organize,
      );
      await expectLater(
        environment.service.importWhileDownloading('organizing'),
        throwsA(isA<VideoDownloadPipelineActionRequired>()),
      );
      await expectLater(
        environment.service.importWhileDownloading('missing'),
        throwsA(isA<VideoDownloadPipelineActionRequired>()),
      );
    });

    test('提前入库过的任务丢了后端种子：报需处理，不退回入队重投', () async {
      final _FakeDetailTorrentBackend backend = _FakeDetailTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.5)],
        files: episodeFiles(),
      );
      final _PipelineEnvironment environment = await createEnvironment(backend);
      addTearDown(environment.close);
      const String jobId = 'early-lost';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
        subtitlePolicy: VideoDownloadSubtitlePolicy.none,
      );
      expect(
        await environment.service.importWhileDownloading(jobId),
        VideoDownloadEarlyImport.imported,
      );
      await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.claimedBy == null && row.nextAttemptAt != null,
      );

      backend.snapshots.clear();
      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(nextAttemptAt: Value<int?>(null)),
      );
      environment.service.wake();
      final VideoDownloadJobRow lost = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle != VideoDownloadJobLifecycle.active,
      );
      expect(lost.lifecycle, VideoDownloadJobLifecycle.needsAttention);
      expect(lost.stage, VideoDownloadJobStage.download);
      expect(lost.lastError, contains('imported early'));
      await expectLater(
        environment.service.retryJob(jobId),
        throwsA(isA<VideoDownloadPipelineActionRequired>()),
      );
    });
  });

  group('BUG-2755 download save path follows the target source', () {
    String incomingOf(String root) =>
        p.normalize(p.absolute(p.join(root, '.fushi-incoming', 'fushi-video')));

    Future<void> failJob(
      _PipelineEnvironment environment,
      String jobId, {
      String lifecycle = VideoDownloadJobLifecycle.needsAttention,
      int? targetSourceId,
      bool clearTarget = false,
    }) => environment.database.updateVideoDownloadJob(
      jobId,
      VideoDownloadJobsCompanion(
        lifecycle: Value<String>(lifecycle),
        lastError: const Value<String?>(
          'The managed video source no longer exists',
        ),
        targetSourceId: clearTarget
            ? const Value<int?>(null)
            : targetSourceId == null
            ? const Value<int?>.absent()
            : Value<int?>(targetSourceId),
      ),
    );

    Future<int> insertSource(
      _PipelineEnvironment environment,
      String name, {
      bool create = true,
    }) async {
      final Directory directory = Directory(
        p.join(environment.root.path, name),
      );
      if (create) await directory.create(recursive: true);
      return environment.database.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: name,
          mediaKind: 'video',
          rootPath: directory.path,
          createdAt: 2,
        ),
      );
    }

    Future<void> insertSubscription(
      _PipelineEnvironment environment, {
      required int targetSourceId,
      required String jobId,
    }) async {
      await environment.database.upsertVideoDownloadSubscription(
        VideoDownloadSubscriptionsCompanion.insert(
          subscriptionId: 'sub-2755',
          resourceProvider: 'nyaa:test-instance',
          mediaKind: 'tv',
          title: 'Show',
          searchQuery: 'Show',
          backendKind: 'embedded',
          fingerprint: _expectedIdentity.fingerprint,
          targetSourceId: Value<int?>(targetSourceId),
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      await environment.database.upsertVideoDownloadSubscriptionItem(
        VideoDownloadSubscriptionItemsCompanion.insert(
          subscriptionId: 'sub-2755',
          logicalItemKey: 's1e1',
          resourceProvider: 'nyaa:test-instance',
          selectedResourceId: 'release-1',
          title: 'Show - 01',
          jobId: Value<String?>(jobId),
          discoveredAt: 1,
          updatedAt: 1,
        ),
      );
    }

    test(
      'managed enqueue downloads straight into the source staging dir',
      () async {
        final _FakeTorrentBackend backend = _FakeTorrentBackend(pauseAdd: true);
        final _PipelineEnvironment environment =
            await _PipelineEnvironment.create(backend: backend);
        addTearDown(environment.close);

        await environment.service.enqueue(environment.enqueueRequest());
        await backend.addEntered.future;

        expect(backend.addSavePaths, <String?>[
          incomingOf(environment.root.path),
        ]);
      },
    );

    test(
      'a job without a usable source falls back to the global download root',
      () async {
        final _FakeTorrentBackend backend = _FakeTorrentBackend(pauseAdd: true);
        final _PipelineEnvironment environment =
            await _PipelineEnvironment.create(backend: backend);
        addTearDown(environment.close);
        final int missingSource = await insertSource(
          environment,
          'gone',
          create: false,
        );
        await environment.insertJob(
          jobId: 'missing-source-job',
          stage: VideoDownloadJobStage.enqueue,
        );
        await environment.database.updateVideoDownloadJob(
          'missing-source-job',
          VideoDownloadJobsCompanion(
            targetSourceId: Value<int?>(missingSource),
          ),
        );

        environment.service.wake();
        await backend.addEntered.future;

        expect(backend.addSavePaths, <String?>[null]);
      },
    );

    test('remote backends receive the path-mapped staging dir', () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(pauseAdd: true);
      late _PipelineEnvironment environment;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        backendResolver: (_) async => VideoDownloadBackendBinding(
          backend: backend,
          identity: _expectedIdentity,
          pathMappings: <VideoDownloadPathMapping>[
            VideoDownloadPathMapping(
              remoteRoot: '/media',
              localRoot: environment.root.path,
            ),
          ],
        ),
      );
      addTearDown(environment.close);

      await environment.service.enqueue(environment.enqueueRequest());
      await backend.addEntered.future;

      expect(backend.addSavePaths, <String?>[
        '/media/.fushi-incoming/fushi-video',
      ]);
    });

    test(
      'a source outside every mapping falls back instead of guessing',
      () async {
        final _FakeTorrentBackend backend = _FakeTorrentBackend(pauseAdd: true);
        final Directory elsewhere = await Directory.systemTemp.createTemp(
          'fushi-pipeline-unmapped-',
        );
        addTearDown(() => elsewhere.delete(recursive: true));
        final _PipelineEnvironment environment =
            await _PipelineEnvironment.create(
              backend: backend,
              backendResolver: (_) async => VideoDownloadBackendBinding(
                backend: backend,
                identity: _expectedIdentity,
                pathMappings: <VideoDownloadPathMapping>[
                  VideoDownloadPathMapping(
                    remoteRoot: '/downloads',
                    localRoot: elsewhere.path,
                  ),
                ],
              ),
            );
        addTearDown(environment.close);

        await environment.service.enqueue(environment.enqueueRequest());
        await backend.addEntered.future;

        expect(backend.addSavePaths, <String?>[null]);
      },
    );

    test('retry rebinds an orphaned job to its subscription source', () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.3)],
      );
      late _PipelineEnvironment environment;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        defaultTargetSourceId: () async => environment.sourceId,
      );
      addTearDown(environment.close);
      final int subscriptionSource = await insertSource(environment, 'series');
      const String jobId = 'orphaned-subscription-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );
      await failJob(environment, jobId, clearTarget: true);
      await insertSubscription(
        environment,
        targetSourceId: subscriptionSource,
        jobId: jobId,
      );

      await environment.service.retryJob(jobId);

      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(jobId))!;
      expect(job.targetSourceId, subscriptionSource);
      expect(job.lifecycle, isNot(VideoDownloadJobLifecycle.needsAttention));
    });

    test(
      'retry falls back to the default source without a subscription',
      () async {
        final _FakeTorrentBackend backend = _FakeTorrentBackend(
          snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.3)],
        );
        late _PipelineEnvironment environment;
        environment = await _PipelineEnvironment.create(
          backend: backend,
          defaultTargetSourceId: () async => environment.sourceId,
        );
        addTearDown(environment.close);
        const String jobId = 'orphaned-manual-job';
        await environment.insertJob(
          jobId: jobId,
          stage: VideoDownloadJobStage.organize,
          withoutTargetSource: true,
        );
        await failJob(environment, jobId);

        await environment.service.retryJob(jobId);

        final VideoDownloadJobRow job = (await environment.database
            .getVideoDownloadJob(jobId))!;
        expect(job.targetSourceId, environment.sourceId);
      },
    );

    test('retry leaves a job whose source is still usable untouched', () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(
        snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.3)],
      );
      late _PipelineEnvironment environment;
      late int other;
      environment = await _PipelineEnvironment.create(
        backend: backend,
        defaultTargetSourceId: () async => other,
      );
      addTearDown(environment.close);
      other = await insertSource(environment, 'other');
      const String jobId = 'healthy-source-job';
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.download,
      );
      await failJob(environment, jobId);

      await environment.service.retryJob(jobId);

      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(jobId))!;
      expect(job.targetSourceId, environment.sourceId);
    });

    test(
      're-enqueueing a torrent revives the orphaned job into the new source',
      () async {
        final _FakeTorrentBackend backend = _FakeTorrentBackend(
          snapshots: <TorrentSnapshot>[_downloadingSnapshot(progress: 0.3)],
        );
        final _PipelineEnvironment environment =
            await _PipelineEnvironment.create(backend: backend);
        addTearDown(environment.close);
        const String oldJobId = 'orphaned-same-hash-job';
        await environment.insertJob(
          jobId: oldJobId,
          stage: VideoDownloadJobStage.download,
        );
        await failJob(environment, oldJobId, clearTarget: true);

        final String jobId = await environment.service.enqueue(
          environment.enqueueRequest(),
        );

        expect(jobId, oldJobId);
        final VideoDownloadJobRow job = (await environment.database
            .getVideoDownloadJob(jobId))!;
        expect(job.targetSourceId, environment.sourceId);
        expect(job.lifecycle, isNot(VideoDownloadJobLifecycle.needsAttention));
        expect(await environment.database.getVideoDownloadJobs(), hasLength(1));
      },
    );

    test('a same-hash job whose source still exists keeps blocking', () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend();
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      const String oldJobId = 'healthy-same-hash-job';
      await environment.insertJob(
        jobId: oldJobId,
        stage: VideoDownloadJobStage.download,
      );
      await failJob(environment, oldJobId);

      // BUG-4270：挡下来的是类型化的「已在队列」并指向旧任务，不是撞唯一索引的
      // 原始数据库异常；旧任务不被偷偷复活。
      await expectLater(
        environment.service.enqueue(environment.enqueueRequest()),
        throwsA(
          isA<VideoDownloadAlreadyQueued>()
              .having(
                (VideoDownloadAlreadyQueued e) => e.existingJobId,
                'existingJobId',
                oldJobId,
              )
              .having(
                (VideoDownloadAlreadyQueued e) => e.existingLifecycle,
                'existingLifecycle',
                VideoDownloadJobLifecycle.needsAttention,
              ),
        ),
      );
      final VideoDownloadJobRow job = (await environment.database
          .getVideoDownloadJob(oldJobId))!;
      expect(job.lifecycle, VideoDownloadJobLifecycle.needsAttention);
      expect(await environment.database.getVideoDownloadJobs(), hasLength(1));
    });

    test(
      'a hash learned at enqueue time takes over an orphaned duplicate',
      () async {
        final _FakeTorrentBackend backend = _FakeTorrentBackend(pauseAdd: true);
        final _PipelineEnvironment environment =
            await _PipelineEnvironment.create(backend: backend);
        addTearDown(environment.close);
        // 新任务的 hash 入队时还不知道（行上没有 torrent_hash），直到物化 payload
        // 才对上旧任务——这正是旧任务把它拦成「already managed」的那条路。先插它
        // 再清 hash，否则与旧任务撞 (fingerprint, torrent_hash) 唯一索引。
        const String newJobId = 'new-owner-job';
        await environment.insertJob(
          jobId: newJobId,
          stage: VideoDownloadJobStage.enqueue,
        );
        await environment.database.updateVideoDownloadJob(
          newJobId,
          const VideoDownloadJobsCompanion(
            torrentHash: Value<String?>(null),
            backendTaskId: Value<String?>(null),
            lifecycle: Value<String>(VideoDownloadJobLifecycle.cancelled),
          ),
        );
        const String oldJobId = 'orphaned-duplicate-job';
        await environment.insertJob(
          jobId: oldJobId,
          stage: VideoDownloadJobStage.download,
        );
        await failJob(environment, oldJobId, clearTarget: true);
        await insertSubscription(
          environment,
          targetSourceId: environment.sourceId,
          jobId: oldJobId,
        );
        await environment.database.updateVideoDownloadJob(
          newJobId,
          const VideoDownloadJobsCompanion(
            lifecycle: Value<String>(VideoDownloadJobLifecycle.active),
          ),
        );

        environment.service.wake();
        await backend.addEntered.future;

        expect(
          await environment.database.getVideoDownloadJob(oldJobId),
          isNull,
        );
        final VideoDownloadJobRow job = (await environment.database
            .getVideoDownloadJob(newJobId))!;
        expect(job.torrentHash, _torrentHash);
        final VideoDownloadSubscriptionItemRow item =
            (await environment.database.getVideoDownloadSubscriptionItems(
              'sub-2755',
            )).single;
        expect(item.jobId, newJobId);
        expect(backend.addSavePaths, <String?>[
          incomingOf(environment.root.path),
        ]);
      },
    );
  });

  group('BUG-4270 re-enqueueing a managed torrent is a domain outcome', () {
    Matcher alreadyQueuedBy(String jobId, String lifecycle) => throwsA(
      isA<VideoDownloadAlreadyQueued>()
          .having(
            (VideoDownloadAlreadyQueued e) => e.existingJobId,
            'existingJobId',
            jobId,
          )
          .having(
            (VideoDownloadAlreadyQueued e) => e.existingLifecycle,
            'existingLifecycle',
            lifecycle,
          ),
    );

    test(
      'an active job for the same torrent is reported, not re-inserted',
      () async {
        final _FakeTorrentBackend backend = _FakeTorrentBackend(pauseAdd: true);
        final _PipelineEnvironment environment =
            await _PipelineEnvironment.create(backend: backend);
        addTearDown(environment.close);
        final String first = await environment.service.enqueue(
          environment.enqueueRequest(),
        );

        await expectLater(
          environment.service.enqueue(environment.enqueueRequest()),
          alreadyQueuedBy(first, VideoDownloadJobLifecycle.active),
        );
        expect(await environment.database.getVideoDownloadJobs(), hasLength(1));
      },
    );

    test('a completed job for the same torrent is reported', () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend();
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      await environment.insertJob(
        jobId: 'done-job',
        stage: VideoDownloadJobStage.scrape,
        lifecycle: VideoDownloadJobLifecycle.completed,
      );

      await expectLater(
        environment.service.enqueue(environment.enqueueRequest()),
        alreadyQueuedBy('done-job', VideoDownloadJobLifecycle.completed),
      );
      expect(await environment.database.getVideoDownloadJobs(), hasLength(1));
    });

    test('the AI acquisition batch counts an already-queued pick instead of '
        'failing the whole submit', () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(pauseAdd: true);
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      await environment.service.enqueue(environment.enqueueRequest());
      final MediaSourceRow source = (await environment.database
          .getMediaSourceById(environment.sourceId))!;

      // 用户原始失败：首条就撞已有任务 → 旧实现 rethrow 出 DriftRemoteException，
      // 会话 failed {"message":"DriftRemoteException"}。
      final VideoAcquisitionDownloadSubmission result =
          await enqueueVideoAcquisitionPicks(
            pipeline: environment.service,
            media: _mediaReference(),
            coverUrl: null,
            picks: <VideoResourceCandidate>[environment.provider.candidate],
            source: source,
            target: _expectedTarget,
            installSubtitles: false,
          );

      expect(result.queued, 0);
      expect(result.alreadyQueued, 1);
      expect(await environment.database.getVideoDownloadJobs(), hasLength(1));
    });

    test('concurrent submits of one torrent create exactly one job', () async {
      final _FakeTorrentBackend backend = _FakeTorrentBackend(pauseAdd: true);
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);

      Future<Object> attempt() => environment.service
          .enqueue(environment.enqueueRequest())
          .then<Object>(
            (String jobId) => jobId,
            onError: (Object error) => error,
          );
      final List<Object> outcomes = await Future.wait(<Future<Object>>[
        attempt(),
        attempt(),
      ]);

      final List<String> created = outcomes.whereType<String>().toList();
      expect(created, hasLength(1), reason: '$outcomes');
      expect(
        outcomes.whereType<VideoDownloadAlreadyQueued>().single.existingJobId,
        created.single,
      );
      expect(await environment.database.getVideoDownloadJobs(), hasLength(1));
    });
  });

  group('BUG-2776 completed seeds leave the engine with their source', () {
    const String orphanHash = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const String absentHash = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    const String stuckHash = 'cccccccccccccccccccccccccccccccccccccccc';
    const String liveHash = 'dddddddddddddddddddddddddddddddddddddddd';
    const String discoveryHash = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
    const String activeHash = 'ffffffffffffffffffffffffffffffffffffffff';

    Future<int> insertSource(_PipelineEnvironment environment, String label) =>
        environment.database.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: label,
            mediaKind: 'video',
            rootPath: p.join(environment.root.path, label),
            createdAt: 1,
          ),
        );

    /// 插一条任务并换成独立 hash（同 fingerprint 下 hash 唯一）。
    Future<void> insertSeed(
      _PipelineEnvironment environment, {
      required String jobId,
      required String hash,
      int? sourceId,
      bool withoutTargetSource = false,
      String organizationPolicy = 'library',
      String lifecycle = VideoDownloadJobLifecycle.completed,
      String stage = VideoDownloadJobStage.import,
    }) async {
      await environment.insertJob(
        jobId: jobId,
        stage: stage,
        lifecycle: lifecycle,
        organizationPolicy: organizationPolicy,
        withoutTargetSource: withoutTargetSource,
      );
      await environment.database.updateVideoDownloadJob(
        jobId,
        VideoDownloadJobsCompanion(
          torrentHash: Value<String?>(hash),
          backendTaskId: Value<String?>(hash),
          targetSourceId: sourceId == null
              ? const Value<int?>.absent()
              : Value<int?>(sourceId),
        ),
      );
    }

    Future<String?> hashOf(
      _PipelineEnvironment environment,
      String jobId,
    ) async =>
        (await environment.database.getVideoDownloadJob(jobId))!.torrentHash;

    test(
      'resume keepIds drop completed jobs whose source was deleted',
      () async {
        final _PipelineEnvironment environment =
            await _PipelineEnvironment.create(backend: _FakeTorrentBackend());
        addTearDown(environment.close);
        final int oldSource = await insertSource(environment, 'old');
        await insertSeed(
          environment,
          jobId: 'orphan',
          hash: orphanHash,
          sourceId: oldSource,
        );
        await insertSeed(environment, jobId: 'live', hash: liveHash);
        await insertSeed(
          environment,
          jobId: 'active-unsourced',
          hash: activeHash,
          withoutTargetSource: true,
          lifecycle: VideoDownloadJobLifecycle.active,
          stage: VideoDownloadJobStage.download,
        );
        await environment.database.deleteMediaSource(oldSource);

        expect(
          await loadEmbeddedTorrentResumeIds(environment.database),
          <String>{liveHash, activeHash},
          reason:
              '来源已删的已完成种子不再续传，否则删掉旧目录后引擎在原处重下；'
              '未完成任务的来源失效由改绑流程处理，不在这里剪掉',
        );
      },
    );

    test(
      'orphaned completed seeds are detached without deleting files',
      () async {
        final _RemovingTorrentBackend backend = _RemovingTorrentBackend(
          failingIds: <String>{absentHash, stuckHash},
          snapshots: <TorrentSnapshot>[
            const TorrentSnapshot(
              hash: stuckHash,
              name: 'Show',
              progress: 1,
              phase: TorrentPhase.seeding,
              rawState: 'uploading',
              savePath: '/old',
              contentPath: '/old/Show',
              amountLeft: 0,
            ),
          ],
        );
        final _PipelineEnvironment environment =
            await _PipelineEnvironment.create(backend: backend);
        addTearDown(environment.close);
        final int oldSource = await insertSource(environment, 'old');
        for (final (String jobId, String hash) in <(String, String)>[
          ('orphan', orphanHash),
          ('absent', absentHash),
          ('stuck', stuckHash),
        ]) {
          await insertSeed(
            environment,
            jobId: jobId,
            hash: hash,
            sourceId: oldSource,
          );
        }
        await insertSeed(environment, jobId: 'live', hash: liveHash);
        await insertSeed(
          environment,
          jobId: 'discovery',
          hash: discoveryHash,
          withoutTargetSource: true,
          organizationPolicy: DiscoveryImportOrganization(
            DiscoveryMediaKind.novel,
          ).stored,
        );
        await environment.database.deleteMediaSource(oldSource);

        final int released = await environment.service
            .releaseOrphanedCompletedSeeds();

        expect(released, 2);
        expect(
          backend.removals,
          unorderedEquals(<(String, bool)>[
            (orphanHash, false),
            (absentHash, false),
            (stuckHash, false),
          ]),
        );
        expect(await hashOf(environment, 'orphan'), isNull);
        expect(
          await hashOf(environment, 'absent'),
          isNull,
          reason: '后端里本来就没有这颗种子，同样算摘掉',
        );
        expect(
          await hashOf(environment, 'stuck'),
          stuckHash,
          reason: '摘除失败且种子仍在后端：保持原样下次再摘',
        );
        expect(await hashOf(environment, 'live'), liveHash);
        expect(await hashOf(environment, 'discovery'), discoveryHash);
        expect(
          await environment.database.getVideoDownloadJob('orphan'),
          isNotNull,
          reason: '只摘种子，任务行与已整理文件保留',
        );
      },
    );

    test(
      'a failed detach only counts as released when the backend confirms '
      'the torrent is gone (old host / held by another device: kept)',
      () async {
        final _RemovingTorrentBackend backend = _RemovingTorrentBackend(
          failingIds: <String>{orphanHash, absentHash, stuckHash},
          presenceOverrides: <String, TorrentPresence>{
            orphanHash: TorrentPresence.unconfirmed,
            stuckHash: TorrentPresence.heldElsewhere,
          },
        );
        final _PipelineEnvironment environment =
            await _PipelineEnvironment.create(backend: backend);
        addTearDown(environment.close);
        final int oldSource = await insertSource(environment, 'old');
        for (final (String jobId, String hash) in <(String, String)>[
          ('unconfirmed', orphanHash),
          ('absent', absentHash),
          ('held', stuckHash),
        ]) {
          await insertSeed(
            environment,
            jobId: jobId,
            hash: hash,
            sourceId: oldSource,
          );
        }
        await environment.database.deleteMediaSource(oldSource);

        expect(await environment.service.releaseOrphanedCompletedSeeds(), 1);
        expect(await hashOf(environment, 'absent'), isNull);
        expect(
          await hashOf(environment, 'unconfirmed'),
          orphanHash,
          reason: '旧 host 列表里没有不等于引擎里没有：种子可能还在做种，不当成已摘',
        );
        expect(
          await hashOf(environment, 'held'),
          stuckHash,
          reason: '引擎里有、只是归别的设备：不当成已摘',
        );
      },
    );

    test('retargeting a subscription detaches its episodes left in the old '
        'source', () async {
      final _RemovingTorrentBackend backend = _RemovingTorrentBackend();
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(backend: backend);
      addTearDown(environment.close);
      final int newSource = await insertSource(environment, 'new');
      await environment.database.upsertVideoDownloadSubscription(
        VideoDownloadSubscriptionsCompanion.insert(
          subscriptionId: 'sub-1',
          resourceProvider: 'nyaa:test-instance',
          mediaKind: 'tv',
          title: 'Show',
          searchQuery: 'Show',
          backendKind: 'embedded',
          fingerprint: _expectedIdentity.fingerprint,
          targetSourceId: Value<int?>(newSource),
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      Future<void> link(String jobId, int episode) =>
          environment.database.upsertVideoDownloadSubscriptionItem(
            VideoDownloadSubscriptionItemsCompanion.insert(
              subscriptionId: 'sub-1',
              logicalItemKey: 's1e$episode',
              resourceProvider: 'nyaa:test-instance',
              selectedResourceId: 'release-$episode',
              title: 'Show - $episode',
              jobId: Value<String?>(jobId),
              discoveredAt: 1,
              updatedAt: 1,
            ),
          );
      await insertSeed(environment, jobId: 'done-old', hash: orphanHash);
      await link('done-old', 1);
      await insertSeed(
        environment,
        jobId: 'done-new',
        hash: liveHash,
        sourceId: newSource,
      );
      await link('done-new', 2);
      await insertSeed(
        environment,
        jobId: 'downloading',
        hash: activeHash,
        lifecycle: VideoDownloadJobLifecycle.active,
        stage: VideoDownloadJobStage.download,
      );
      await link('downloading', 3);
      await insertSeed(environment, jobId: 'unlinked', hash: stuckHash);

      final int released = await environment.service
          .releaseSubscriptionSeedsOutsideTarget('sub-1');

      expect(released, 1);
      expect(backend.removals, <(String, bool)>[(orphanHash, false)]);
      expect(await hashOf(environment, 'done-old'), isNull);
      expect(await hashOf(environment, 'done-new'), liveHash);
      expect(
        await hashOf(environment, 'downloading'),
        activeHash,
        reason: '未完成的集由改绑流程带进新来源，不摘',
      );
      expect(await hashOf(environment, 'unlinked'), stuckHash);
    });
  });

  group('原盘下载整盘落位、按盘入库、刮削按盘作品承接身份（BUG-4245）', () {
    /// 在 [discRoot] 下铺一张能被 [readBlurayDisc] 读出两条标题的盘（两集各 1500
    /// 秒，TV 盘形状）。
    void writeDisc(String discRoot) {
      for (final String dir in <String>['PLAYLIST', 'CLIPINF', 'STREAM']) {
        Directory(p.join(discRoot, 'BDMV', dir)).createSync(recursive: true);
      }
      File(
        p.join(discRoot, 'BDMV', 'index.bdmv'),
      ).writeAsBytesSync(Uint8List.fromList('INDX0200'.codeUnits));
      Directory(p.join(discRoot, 'CERTIFICATE')).createSync(recursive: true);
      File(
        p.join(discRoot, 'CERTIFICATE', 'id.bdmv'),
      ).writeAsBytesSync(Uint8List(16));
      const int start = 45000 * 4;
      const int seconds = 1500;
      for (final (int i, String clip) in <String>['00010', '00011'].indexed) {
        File(
          p.join(discRoot, 'BDMV', 'PLAYLIST', '0000${i + 1}.mpls'),
        ).writeAsBytesSync(
          buildMplsFixture(
            playItems: <FixturePlayItem>[
              FixturePlayItem(
                clipId: clip,
                inTimeTicks: start,
                outTimeTicks: start + 45000 * seconds,
              ),
            ],
            marks: const <FixtureMark>[
              FixtureMark(playItemIndex: 0, timestampTicks: start),
            ],
          ),
        );
        File(
          p.join(discRoot, 'BDMV', 'CLIPINF', '$clip.clpi'),
        ).writeAsBytesSync(
          buildClpiFixture(
            presentationStartTicks: start,
            presentationEndTicks: start + 45000 * seconds,
          ),
        );
        File(
          p.join(discRoot, 'BDMV', 'STREAM', '$clip.m2ts'),
        ).writeAsBytesSync(Uint8List(4096 + i));
      }
    }

    /// 递归列 [root] 下全部文件：种子内相对路径（`/` 分隔）→ 文件。
    Map<String, File> listTree(Directory root) => <String, File>{
      for (final FileSystemEntity entity in root.listSync(recursive: true))
        if (entity is File)
          p.relative(entity.path, from: root.path).replaceAll(r'\', '/'):
              entity,
    };

    test('两卷 BDMV 的 TV 任务：整盘平移、每卷一个盘合集、成员是 .mpls、'
        '刮削按盘作品承接身份、崩溃重放幂等', () async {
      // 种子原样：`MyGO BD/MYGO_1/BDMV/...`、`MyGO BD/MYGO_2/BDMV/...`。
      final Directory staging = await Directory.systemTemp.createTemp(
        'fushi-disc-payload-',
      );
      addTearDown(() => staging.delete(recursive: true));
      writeDisc(p.join(staging.path, 'MyGO BD', 'MYGO_1'));
      writeDisc(p.join(staging.path, 'MyGO BD', 'MYGO_2'));
      final Map<String, File> tree = listTree(staging);
      final List<String> names = tree.keys.toList()..sort();
      final _MaterializingTorrentBackend backend =
          _MaterializingTorrentBackend(<TorrentFileEntry>[
            for (final (int i, String name) in names.indexed)
              TorrentFileEntry(
                name: name,
                size: tree[name]!.lengthSync(),
                progress: 1,
                index: i,
              ),
          ]);
      final _RecordingMetadataProvider recorder = _RecordingMetadataProvider(
        VideoMetadataProviderKind.mal,
      );
      final _PipelineEnvironment environment =
          await _PipelineEnvironment.create(
            backend: backend,
            metadataProvider: recorder,
          );
      addTearDown(environment.close);
      // 后端「落位」：按改名后的相对路径把种子内容放到来源根下（真后端的
      // moveStorage 做的事；fake 只记次数）。
      backend.onMoveStorage = () async {
        for (final MapEntry<int, String> entry in backend.renamed.entries) {
          final File source = tree[names[entry.key]]!;
          final File target = File(
            p.joinAll(<String>[
              environment.root.path,
              ...entry.value.split('/'),
            ]),
          );
          await target.parent.create(recursive: true);
          await source.copy(target.path);
        }
      };
      const String jobId = 'bdmv-two-volume-job';
      // 下载器与本机同视角：保存位置就在来源根下的 incoming。
      final Directory incoming = Directory(
        p.join(environment.root.path, 'incoming'),
      );
      await incoming.create(recursive: true);
      await environment.insertJob(
        jobId: jobId,
        stage: VideoDownloadJobStage.organize,
        observedSavePath: incoming.path,
        identityJson: encodeVideoMediaReference(_confirmedReference()),
      );
      final int now = DateTime.now().millisecondsSinceEpoch;
      for (final (int i, String name) in names.indexed) {
        await environment.database.upsertVideoDownloadJobFile(
          VideoDownloadJobFilesCompanion.insert(
            jobId: jobId,
            backendFileIndex: Value<int?>(i),
            originalRelativePath: name,
            currentRelativePath: name,
            sizeBytes: Value<int?>(tree[name]!.lengthSync()),
            status: const Value<String>(VideoDownloadJobFileStatus.downloaded),
            createdAt: now,
            updatedAt: now,
          ),
        );
      }

      environment.service.wake();
      VideoDownloadJobRow job = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.needsAttention,
      );

      // 修前：'unable to determine episode number: MyGO BD/MYGO_1/BDMV/...m2ts'。
      // 现在一路走到刮削，用确认身份去取作品（记录器在 fetchWork 抛出）。
      expect(job.stage, VideoDownloadJobStage.scrape, reason: job.lastError);
      expect(job.lastError, contains('recorded confirmed lookup'));
      expect(recorder.lookups, isNotEmpty);
      expect(recorder.searchCalls, 0);

      // 整盘平移：每个文件只剥掉发布根前缀，盘内结构与文件名一字不改。
      const String display = 'Show (2026)';
      for (final (int i, String name) in names.indexed) {
        expect(
          backend.renamed[i],
          '$display/${name.substring('MyGO BD/'.length)}',
          reason: name,
        );
      }
      expect(backend.moveStoragePaths, isNotEmpty);
      final List<VideoDownloadJobFileRow> rows = await environment.database
          .getVideoDownloadJobFiles(jobId);
      expect(
        rows.every((VideoDownloadJobFileRow row) => row.kind == 'other'),
        isTrue,
        reason: '盘内文件不是散装视频',
      );
      expect(
        rows.every(
          (VideoDownloadJobFileRow row) =>
              row.status == VideoDownloadJobFileStatus.imported,
        ),
        isTrue,
      );

      // 每卷一个 playlist 盘合集，成员是盘上真实的 .mpls，按标题顺序。
      Future<Map<String, List<String>>> discCollections() async {
        final Map<String, List<String>> result = <String, List<String>>{};
        for (final MediaCollectionRow c
            in await environment.database.getAllMediaCollections()) {
          final List<String> paths = <String>[];
          for (final MediaCollectionItemRow item
              in await environment.database.getCollectionItems(c.id)) {
            paths.add(
              rootRegistry.localPathOrEmpty(
                (await environment.database.getVideoBookByBookUid(
                  item.entryKey,
                ))!.videoPath,
              ),
            );
          }
          result[c.name] = paths;
        }
        return result;
      }

      final Map<String, List<String>> collections = await discCollections();
      expect(collections.keys.toSet(), <String>{'MYGO_1', 'MYGO_2'});
      for (final String volume in <String>['MYGO_1', 'MYGO_2']) {
        expect(collections[volume], <String>[
          p.join(
            environment.root.path,
            display,
            volume,
            'BDMV',
            'PLAYLIST',
            '00001.mpls',
          ),
          p.join(
            environment.root.path,
            display,
            volume,
            'BDMV',
            'PLAYLIST',
            '00002.mpls',
          ),
        ]);
      }
      final List<VideoBookRow> books = await environment.database
          .allVideoBooks();
      expect(books, hasLength(4));
      expect(
        books.every((VideoBookRow b) => b.sourceId == environment.sourceId),
        isTrue,
      );

      // 刮削口径：每卷一部盘作品（不再每条 .mpls 一部），任务身份承接两卷。
      final MediaSourceRow source = (await environment.database
          .getMediaSourceById(environment.sourceId))!;
      final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
        environment.database,
      ).plan(source);
      expect(works, hasLength(2));
      final List<VideoSourceScrapeWork> bound = downloadJobWorks(
        job,
        rows,
        works,
      );
      expect(bound.map((VideoSourceScrapeWork w) => w.title).toSet(), <String>{
        'MYGO_1',
        'MYGO_2',
      });
      expect(
        bound.every((VideoSourceScrapeWork w) => w.members.length == 2),
        isTrue,
      );

      // 崩溃重放：从 organize 重来——已落位的文件被认出，不再改名；入库对齐既有
      // 盘合集，不重复建合集 / 行。
      final int renamesBefore = backend.renameFileCalls;
      await environment.database.updateVideoDownloadJob(
        jobId,
        const VideoDownloadJobsCompanion(
          lifecycle: Value<String>(VideoDownloadJobLifecycle.active),
          stage: Value<String>(VideoDownloadJobStage.organize),
          attemptCount: Value<int>(0),
          nextAttemptAt: Value<int?>(null),
          lastError: Value<String?>(null),
        ),
      );
      environment.service.wake();
      job = await _waitForJob(
        environment.database,
        jobId,
        (VideoDownloadJobRow row) =>
            row.lifecycle == VideoDownloadJobLifecycle.needsAttention &&
            row.stage == VideoDownloadJobStage.scrape,
      );
      expect(backend.renameFileCalls, renamesBefore);
      expect(await discCollections(), collections);
      expect(await environment.database.allVideoBooks(), hasLength(4));
    });
  });
}

/// 与 torrent_metainfo_test 同款的最小 v1 metainfo（单文件 name=test）。
Uint8List _manualV1Metainfo() => Uint8List.fromList(
  utf8.encode(
    'd4:infod6:lengthi1e4:name4:test6:pieces20:aaaaaaaaaaaaaaaaaaaaee',
  ),
);

/// 三文件 v1 合集（TMW Part 这类一颗 torrent 装多卷）。
Uint8List _manualPackMetainfo() => Uint8List.fromList(
  utf8.encode(
    'd4:infod5:filesld6:lengthi1e4:pathl5:a.m4beed6:lengthi1e4:pathl5:'
    'b.m4beed6:lengthi1e4:pathl5:c.m4beee4:name4:pack6:pieces20:'
    'aaaaaaaaaaaaaaaaaaaaee',
  ),
);

String _crowdJob(int i) => 'job-${'$i'.padLeft(2, '0')}';
String _crowdHash(int i) => i.toRadixString(16).padLeft(40, '0');

TorrentSnapshot _downloadingSnapshotOf(String hash) => TorrentSnapshot(
  hash: hash,
  name: hash,
  progress: 0.5,
  phase: TorrentPhase.downloading,
  savePath: '/downloads',
  contentPath: '/downloads/$hash',
  amountLeft: 100,
);

TorrentSnapshot _downloadingSnapshot({required double progress}) =>
    TorrentSnapshot(
      hash: _torrentHash,
      name: 'Show',
      progress: progress,
      phase: TorrentPhase.downloading,
      savePath: '/downloads',
      contentPath: '/downloads/Show',
      amountLeft: 100,
    );

TorrentSnapshot _completeSnapshot() => const TorrentSnapshot(
  hash: _torrentHash,
  name: 'Show',
  progress: 1,
  phase: TorrentPhase.seeding,
  rawState: 'uploading',
  savePath: '/downloads',
  contentPath: '/downloads/Show',
  amountLeft: 0,
);

Future<VideoDownloadJobRow> _waitForJob(
  FushiDatabase database,
  String jobId,
  bool Function(VideoDownloadJobRow row) predicate,
) async {
  VideoDownloadJobRow? found;
  await untilRealAsync(
    () async {
      final VideoDownloadJobRow? row = await database.getVideoDownloadJob(
        jobId,
      );
      if (row != null && predicate(row)) found = row;
      return found != null;
    },
    what: 'job $jobId 到达预期状态',
    interval: const Duration(milliseconds: 10),
  );
  return found!;
}

/// 在「查库已得出结果、管线还没拿到」的那一刻插入动作的库：唤醒撞上一轮收尾的
/// 间隙由此精确复现，不靠等待。
final class _ClaimHookDatabase extends FushiDatabase {
  _ClaimHookDatabase() : super.forTesting(NativeDatabase.memory());

  Future<void> Function(int call, VideoDownloadJobRow? row)? afterClaim;
  int claimCalls = 0;
  int _concurrentClaims = 0;
  int maxConcurrentClaims = 0;
  final List<String> claimed = <String>[];

  /// 读一条任务行、结果还没交给调用方时插入的动作。
  Future<void> Function(int call)? afterGetJob;
  int _getJobCalls = 0;

  @override
  Future<VideoDownloadJobRow?> getVideoDownloadJob(String jobId) async {
    final VideoDownloadJobRow? row = await super.getVideoDownloadJob(jobId);
    final Future<void> Function(int call)? hook = afterGetJob;
    if (hook != null) await hook(++_getJobCalls);
    return row;
  }

  @override
  Future<VideoDownloadJobRow?> claimNextVideoDownloadJob({
    required String workerId,
    required int nowAt,
    int? dueAt,
    required int leaseDurationMs,
  }) async {
    final int call = ++claimCalls;
    _concurrentClaims++;
    if (_concurrentClaims > maxConcurrentClaims) {
      maxConcurrentClaims = _concurrentClaims;
    }
    try {
      final VideoDownloadJobRow? row = await super.claimNextVideoDownloadJob(
        workerId: workerId,
        nowAt: nowAt,
        dueAt: dueAt,
        leaseDurationMs: leaseDurationMs,
      );
      if (row != null) claimed.add(row.jobId);
      await afterClaim?.call(call, row);
      return row;
    } finally {
      _concurrentClaims--;
    }
  }
}

Future<String?> _noCover({
  required String videoPath,
  required String bookUid,
  double atSeconds = 0,
}) async => null;

class _PipelineEnvironment {
  _PipelineEnvironment._({
    required this.database,
    required this.root,
    required this.sourceId,
    required this.backend,
    required this.provider,
    required this.resourceRegistry,
    required this.subtitleRegistry,
    required this.metadataRegistry,
    required this.scrapeCoordinator,
    required this.service,
  });

  final FushiDatabase database;
  final Directory root;
  final int sourceId;
  final _FakeTorrentBackend backend;
  final _FakeResourceProvider provider;
  final VideoResourceRegistry resourceRegistry;
  final VideoSubtitleRegistry? subtitleRegistry;
  final VideoMetadataProviderRegistry metadataRegistry;
  final VideoSourceScrapeCoordinator scrapeCoordinator;
  final VideoDownloadPipelineService service;

  static Future<_PipelineEnvironment> create({
    required _FakeTorrentBackend backend,
    VideoDownloadBackendResolver? backendResolver,
    VideoSubtitleProvider? subtitleProvider,
    VideoDownloadSubtitleLanguageResolver? subtitleLanguageResolver,
    Iterable<String> preferredSubtitleLanguages = const <String>[],
    VideoMetadataProvider? metadataProvider,
    Future<void> Function(VideoDownloadJobRow job)? onBackendTaskAdded,
    Duration leaseDuration = const Duration(minutes: 1),
    Duration pollInterval = const Duration(hours: 1),
    String? candidateMagnetUri,
    UpdateFeedPublisher? updateFeed,
    VideoCoverExtractor? coverExtractor,
    bool Function()? skipDownloadExtras,
    AutomaticSubtitleAligner? subtitleAligner,
    Future<int?> Function()? defaultTargetSourceId,
    DateTime Function()? now,
    FushiDatabase? database,
  }) async {
    database ??= FushiDatabase.forTesting(NativeDatabase.memory());
    final Directory root = await Directory.systemTemp.createTemp(
      'fushi-pipeline-service-',
    );
    final int sourceId = await database.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Managed videos',
        mediaKind: 'video',
        rootPath: root.path,
        createdAt: 1,
      ),
    );
    final _FakeResourceProvider provider = _FakeResourceProvider(
      candidateMagnetUri: candidateMagnetUri,
    );
    final VideoResourceRegistry resourceRegistry = VideoResourceRegistry(
      <VideoResourceProvider>[provider],
    );
    final VideoSubtitleRegistry? subtitleRegistry = subtitleProvider == null
        ? null
        : VideoSubtitleRegistry(<VideoSubtitleProvider>[subtitleProvider]);
    final VideoMetadataProviderRegistry metadataRegistry =
        VideoMetadataProviderRegistry(<VideoMetadataProvider>[
          metadataProvider ?? _UnavailableAniListMetadataProvider(),
        ]);
    final VideoSourceScrapeCoordinator scrapeCoordinator =
        VideoSourceScrapeCoordinator(
          database: database,
          config: const VideoSourceScrapeGlobalConfig(),
          registry: metadataRegistry,
        );
    final VideoDownloadPipelineService service = VideoDownloadPipelineService(
      database: database,
      resourceRegistry: resourceRegistry,
      subtitleRegistry: subtitleRegistry,
      subtitleAligner: subtitleAligner,
      subtitleLanguageResolver: subtitleLanguageResolver,
      preferredSubtitleLanguages: preferredSubtitleLanguages,
      backendResolver:
          backendResolver ??
          (_) async => VideoDownloadBackendBinding(
            backend: backend,
            identity: _expectedIdentity,
          ),
      scrapeCoordinator: scrapeCoordinator,
      hooks: testPipelineHooks(
        embeddedCheckpoint: onBackendTaskAdded,
        updateFeed: updateFeed,
      ),
      workerId: 'pipeline-test-worker',
      pollInterval: pollInterval,
      leaseDuration: leaseDuration,
      // 默认的抽帧会真起一个 ffmpeg 进程：机器一忙，走到入库的用例就卡在进程启动上。
      coverExtractor: coverExtractor ?? _noCover,
      videoCoversDirectory: Directory(p.join(root.path, 'covers')),
      skipDownloadExtras: skipDownloadExtras,
      defaultTargetSourceId: defaultTargetSourceId,
      now: now,
    );
    return _PipelineEnvironment._(
      database: database,
      root: root,
      sourceId: sourceId,
      backend: backend,
      provider: provider,
      resourceRegistry: resourceRegistry,
      subtitleRegistry: subtitleRegistry,
      metadataRegistry: metadataRegistry,
      scrapeCoordinator: scrapeCoordinator,
      service: service,
    );
  }

  VideoDownloadEnqueueRequest enqueueRequest() => VideoDownloadEnqueueRequest(
    media: _mediaReference(),
    resource: provider.candidate,
    backendTarget: _expectedTarget,
    targetSourceId: sourceId,
  );

  Future<void> insertJob({
    required String jobId,
    required String stage,
    bool staleClaim = false,
    String organizationPolicy = 'library',
    String? observedSavePath,
    VideoDownloadSubtitlePolicy subtitlePolicy =
        VideoDownloadSubtitlePolicy.bestEffort,
    bool withoutTargetSource = false,
    String backendKind = 'embedded',
    String lifecycle = VideoDownloadJobLifecycle.active,
    String category = _expectedCategory,
    String? identityJson,
    String? mediaKind,
    String torrentHash = _torrentHash,
    ReleasePayload? releasePayload,
  }) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    // 整理之后的阶段一定带着整理阶段落库的发布载荷（v184）；没指定就按散装。
    final bool materialized =
        !<String>[
          VideoDownloadJobStage.enqueue,
          VideoDownloadJobStage.download,
          VideoDownloadJobStage.organize,
        ].contains(stage) &&
        VideoDownloadOrganization.parse(organizationPolicy).landsInVideoLibrary;
    return database.upsertVideoDownloadJob(
      VideoDownloadJobsCompanion.insert(
        jobId: jobId,
        resourceProvider: 'nyaa:test-instance',
        selectedResourceId: 'release-1',
        magnetUri: Value<String?>('magnet:?xt=urn:btih:$torrentHash'),
        resourceTitle: const Value<String?>('Show S01E01'),
        torrentHash: Value<String?>(torrentHash),
        metadataProvider: const Value<String?>('anilist'),
        externalId: const Value<String?>('100'),
        identityJson: Value<String?>(identityJson),
        mediaKind: mediaKind ?? VideoMetadataMediaKind.tv.name,
        discoveryCategory: Value<String?>(VideoDiscoveryCategory.anime.name),
        title: 'Show',
        year: const Value<int?>(2026),
        season: const Value<int?>(1),
        backendKind: backendKind,
        backendTaskId: Value<String?>(torrentHash),
        backendProfileId: Value<String?>(_expectedIdentity.profileId),
        fingerprint: _expectedIdentity.fingerprint,
        category: Value<String?>(category),
        targetSourceId: Value<int?>(withoutTargetSource ? null : sourceId),
        organizationPolicy: Value<String>(organizationPolicy),
        subtitlePolicy: Value<String>(subtitlePolicy.name),
        observedSavePath: Value<StoredPath?>(
          rootRegistry.toStoredNullable(observedSavePath),
        ),
        lifecycle: Value<String>(lifecycle),
        stage: Value<String>(stage),
        releasePayload: Value<String?>(
          (releasePayload ??
                  (materialized ? const LooseReleasePayload() : null))
              ?.stored,
        ),
        claimedBy: Value<String?>(staleClaim ? 'previous-process' : null),
        claimExpiresAt: Value<int?>(staleClaim ? now - 1 : null),
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  Future<void> insertDownloadedFile({
    required String jobId,
    required String name,
    required int size,
  }) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    return database.upsertVideoDownloadJobFile(
      VideoDownloadJobFilesCompanion.insert(
        jobId: jobId,
        backendFileIndex: const Value<int?>(0),
        originalRelativePath: name,
        currentRelativePath: name,
        sizeBytes: Value<int?>(size),
        status: const Value<String>(VideoDownloadJobFileStatus.downloaded),
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  /// Inserts a file row whose `currentRelativePath` is whatever the backend
  /// reported, without any index or sanitising, exactly like the pipeline does.
  Future<void> insertBackendFile({
    required String jobId,
    required String name,
  }) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    return database.upsertVideoDownloadJobFile(
      VideoDownloadJobFilesCompanion.insert(
        jobId: jobId,
        originalRelativePath: name,
        currentRelativePath: name,
        status: const Value<String>(VideoDownloadJobFileStatus.downloaded),
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  Future<void> close() async {
    backend.releaseAdd();
    await service.dispose();
    resourceRegistry.close();
    subtitleRegistry?.close();
    scrapeCoordinator.close();
    metadataRegistry.close();
    await database.close();
    if (await root.exists()) await root.delete(recursive: true);
  }
}

VideoMediaReference _mediaReference() => VideoMediaReference(
  providerId: 'anilist',
  mediaId: '100',
  mediaKind: VideoMetadataMediaKind.tv,
  discoveryCategory: VideoDiscoveryCategory.anime,
  title: 'Show',
  year: 2026,
  season: 1,
);

class _FakeResourceCandidate extends VideoResourceCandidate {
  _FakeResourceCandidate({String? magnetUri})
    : super(
        providerId: 'nyaa',
        providerInstanceId: 'test-instance',
        remoteId: 'release-1',
        title: 'Show S01E01',
        providerPriority: 0,
        infoHash: _torrentHash,
        magnetUri: magnetUri,
      );
}

/// 在受管来源下放一集已 organize 好的视频并登记文件行（`Show (2026)/Season 01`）。
Future<void> _seedOrganizedEpisode(
  _PipelineEnvironment environment,
  String jobId,
) async {
  final Directory season = Directory(
    p.join(environment.root.path, 'Show (2026)', 'Season 01'),
  );
  await season.create(recursive: true);
  final File video = File(p.join(season.path, 'Show (2026) - S01E02.mkv'));
  await video.writeAsBytes(<int>[0, 1, 2, 3], flush: true);
  final int now = DateTime.now().millisecondsSinceEpoch;
  await environment.database.upsertVideoDownloadJobFile(
    VideoDownloadJobFilesCompanion.insert(
      jobId: jobId,
      backendFileIndex: const Value<int?>(0),
      originalRelativePath: p.basename(video.path),
      currentRelativePath: p.basename(video.path),
      targetRelativePath: Value<String?>(p.basename(video.path)),
      finalAbsolutePath: Value<StoredPath?>(
        rootRegistry.toStoredNullable(video.path),
      ),
      kind: const Value<String>('video'),
      season: const Value<int?>(1),
      episode: const Value<int?>(2),
      sizeBytes: Value<int?>(await video.length()),
      status: const Value<String>(VideoDownloadJobFileStatus.organized),
      createdAt: now,
      updatedAt: now,
    ),
  );
}

class _FakeSubtitleCandidate extends VideoSubtitleCandidate {
  _FakeSubtitleCandidate()
    : super(
        providerId: 'opensubtitles',
        remoteId: 'subtitle-42',
        fileName: 'Show.S01E02.zh.srt',
        language: 'zh-CN',
        providerPriority: 0,
        season: 1,
        episode: 2,
      );
}

/// 出自 Jimaku 条目 4242 的候选（钉选条目内的手动选片）。
class _PinnedEntrySubtitleCandidate extends VideoSubtitleCandidate {
  _PinnedEntrySubtitleCandidate()
    : super(
        providerId: 'jimaku',
        remoteId: '4242:Show - 02.ja.srt',
        fileName: 'Show - 02.ja.srt',
        language: 'ja',
        providerPriority: 0,
        season: 1,
        episode: 2,
        collectionId: '4242',
      );
}

/// 出自 Jimaku 条目 4242 的中文候选（钉 zh 时自动选出的那一条）。
class _PinnedEntryZhSubtitleCandidate extends VideoSubtitleCandidate {
  _PinnedEntryZhSubtitleCandidate()
    : super(
        providerId: 'jimaku',
        remoteId: '4242:Show - 02.zh.srt',
        fileName: 'Show - 02.zh.srt',
        language: 'zh',
        providerPriority: 0,
        season: 1,
        episode: 2,
        collectionId: '4242',
      );
}

class _FakeSubtitleProvider implements VideoSubtitleProvider {
  /// 测试假实现：不发真请求，探测门控取值不影响被测行为。
  @override
  bool get allowsFreeProbeDownload => false;

  _FakeSubtitleProvider({
    required this.bytes,
    this.downloadFileName,
    this.id = 'opensubtitles',
    this.filterByRequestLanguages = false,
    VideoSubtitleCandidate? candidate,
  }) : candidate = candidate ?? _FakeSubtitleCandidate();

  final Uint8List bytes;

  /// true = 像真实来源一样按 `request.languages` 滤候选（按主语言子标签比较，
  /// 空表示不限）。
  final bool filterByRequestLanguages;

  /// 下载后才知道的真实文件名（SubDL 解 zip 的形态）；null = 与候选名相同。
  final String? downloadFileName;
  final VideoSubtitleCandidate candidate;
  int searchCalls = 0;
  int downloadCalls = 0;

  /// 最近一次搜索请求（断言语言硬过滤用）。
  VideoSubtitleSearchRequest? lastRequest;

  /// 来源 id（钉选条目只交给同 id 的来源，见 [VideoSubtitleRegistry]）。
  @override
  final String id;

  @override
  int get priority => 0;

  @override
  Future<ProviderBatchResult<VideoSubtitleCandidate>> search(
    VideoSubtitleSearchRequest request,
  ) async {
    searchCalls += 1;
    lastRequest = request;
    String primary(String language) =>
        language.toLowerCase().split(RegExp('[-_]')).first;
    final bool languageAllowed =
        !filterByRequestLanguages ||
        request.languages.isEmpty ||
        request.languages.map(primary).contains(primary(candidate.language));
    return ProviderBatchResult<VideoSubtitleCandidate>.success(
      <VideoSubtitleCandidate>[if (languageAllowed) candidate],
    );
  }

  @override
  Future<VideoSubtitleDownload> download(
    VideoSubtitleCandidate candidate,
  ) async {
    downloadCalls += 1;
    return VideoSubtitleDownload(
      bytes: bytes,
      fileName: downloadFileName ?? candidate.fileName,
      language: candidate.language,
    );
  }

  @override
  void close() {}
}

class _FakeResourceProvider implements VideoResourceProvider {
  _FakeResourceProvider({String? candidateMagnetUri})
    : candidate = _FakeResourceCandidate(magnetUri: candidateMagnetUri);

  final _FakeResourceCandidate candidate;
  int searchCalls = 0;
  int resolveCalls = 0;

  /// true = 重搜找不回已选条目（条目下架/发布名搜不中），search 返回空成功。
  bool returnEmptySearch = false;

  /// true = 索引器彻底不可达（网络故障/限流/下线），search 直接抛。
  bool failSearch = false;

  @override
  String get id => 'nyaa';

  /// 测试替身不限域：真实域归属是各 provider 自己的内容边界，这里断言的是
  /// 流水线行为，不该再依赖「id 恰好叫 nyaa」这种间接门控。
  @override
  Set<VideoDiscoveryCategory> get categories =>
      const <VideoDiscoveryCategory>{};

  @override
  int get priority => 0;

  @override
  Future<ProviderBatchResult<VideoResourceCandidate>> search(
    VideoResourceSearchRequest request,
  ) async {
    searchCalls += 1;
    if (failSearch) {
      throw const ExternalProviderFailure(
        providerId: 'nyaa',
        operation: 'search',
        kind: ExternalProviderFailureKind.unavailable,
        message: 'indexer is unreachable',
      );
    }
    return ProviderBatchResult<VideoResourceCandidate>.success(
      returnEmptySearch
          ? const <VideoResourceCandidate>[]
          : <VideoResourceCandidate>[candidate],
    );
  }

  @override
  Future<TorrentAddPayload> resolve(VideoResourceCandidate candidate) async {
    resolveCalls += 1;
    return const TorrentMagnetPayload(
      magnetUri: 'magnet:?xt=urn:btih:$_torrentHash',
      torrentId: _torrentHash,
    );
  }

  @override
  void close() {}
}

class _UnavailableAniListMetadataProvider implements VideoMetadataProvider {
  @override
  VideoMetadataProviderKind get providerKind =>
      VideoMetadataProviderKind.anilist;

  @override
  bool get isAvailable => false;

  @override
  Future<List<VideoMetadataWork>> search(VideoMetadataSearchRequest request) =>
      throw UnsupportedError('unavailable provider must not be queried');

  @override
  Future<VideoMetadataWork?> fetchWork(VideoMetadataLookup lookup) =>
      throw UnsupportedError('unavailable provider must not be queried');

  @override
  Future<List<VideoMetadataSeason>> fetchSeasons(VideoMetadataLookup lookup) =>
      throw UnsupportedError('unavailable provider must not be queried');

  @override
  Future<List<VideoMetadataEpisode>> fetchEpisodes(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
  }) => throw UnsupportedError('unavailable provider must not be queried');

  @override
  void close() {}
}

/// 已配置、但每次请求都 504（Jikan 抽风时的真实形态）。
class _GatewayTimeoutMalProvider implements VideoMetadataProvider {
  static const VideoMetadataNetworkException _error =
      VideoMetadataNetworkException(
        'MAL anime/42/full HTTP 504',
        statusCode: 504,
      );

  @override
  VideoMetadataProviderKind get providerKind => VideoMetadataProviderKind.mal;

  @override
  bool get isAvailable => true;

  @override
  Future<List<VideoMetadataWork>> search(VideoMetadataSearchRequest request) =>
      throw _error;

  @override
  Future<VideoMetadataWork?> fetchWork(VideoMetadataLookup lookup) =>
      throw _error;

  @override
  Future<List<VideoMetadataSeason>> fetchSeasons(VideoMetadataLookup lookup) =>
      throw _error;

  @override
  Future<List<VideoMetadataEpisode>> fetchEpisodes(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
  }) => throw _error;

  @override
  void close() {}
}

/// 宣告「本机内置引擎会话」的假后端（详情页网络诊断的判据）。
class _LocalSessionFakeTorrentBackend extends _FakeTorrentBackend {
  _LocalSessionFakeTorrentBackend({super.snapshots});

  @override
  TorrentBackendCapabilities get capabilities => super.capabilities.including(
    TorrentEngineFeature.localSessionDiagnostics,
  );
}

class _FakeTorrentBackend
    with TorrentBackendWithoutOptionalOps
    implements TorrentBackend {
  _FakeTorrentBackend({
    this.snapshots = const <TorrentSnapshot>[],
    this.files = const <TorrentFileEntry>[],
    this.pauseResult = true,
    bool pauseAdd = false,
  }) : _addGate = pauseAdd ? Completer<bool>() : null;

  final List<TorrentSnapshot> snapshots;
  final List<TorrentFileEntry> files;
  final bool pauseResult;
  final Completer<bool>? _addGate;
  final Completer<void> addEntered = Completer<void>();
  Future<void> Function()? beforeAdd;
  int prepareCategoryCalls = 0;
  final List<String> preparedCategories = <String>[];
  int addCalls = 0;
  final List<String?> addSavePaths = <String?>[];
  int listTorrentsCalls = 0;

  /// 列举途中（拉取已开始、还没返回）做的事。
  void Function()? whileListing;
  int listFilesCalls = 0;
  int pauseCalls = 0;
  int resumeCalls = 0;
  int moveStorageCalls = 0;
  int renameFileCalls = 0;
  final List<String> moveStoragePaths = <String>[];
  final List<String> pausedTorrentIds = <String>[];
  final List<String> resumedTorrentIds = <String>[];

  /// 每次 resumeTorrent 时已发生的 listTorrents 次数（HBK-AUDIT-025：批内
  /// 每条恢复看到的都应是同一次枚举）。
  final List<int> listTorrentsCallsAtResume = <int>[];

  @override
  TorrentBackendCapabilities get capabilities =>
      const TorrentBackendCapabilities(<TorrentEngineFeature>{
        TorrentEngineFeature.pause,
      });

  @override
  Future<bool> pauseTorrent(String torrentId) async {
    pauseCalls += 1;
    pausedTorrentIds.add(torrentId);
    return pauseResult;
  }

  @override
  Future<bool> resumeTorrent(String torrentId) async {
    resumeCalls += 1;
    resumedTorrentIds.add(torrentId);
    listTorrentsCallsAtResume.add(listTorrentsCalls);
    return true;
  }

  void releaseAdd([bool accepted = true]) {
    final Completer<bool>? gate = _addGate;
    if (gate != null && !gate.isCompleted) gate.complete(accepted);
  }

  @override
  Future<bool> addTorrent(
    String magnetOrUrl, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async {
    addCalls += 1;
    addSavePaths.add(savePath);
    await beforeAdd?.call();
    if (!addEntered.isCompleted) addEntered.complete();
    return await _addGate?.future ?? true;
  }

  @override
  void close() {}

  @override
  Future<List<TorrentFileEntry>> listFiles(String torrentId) async {
    listFilesCalls += 1;
    return files;
  }

  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async {
    listTorrentsCalls += 1;
    whileListing?.call();
    return snapshots;
  }

  @override
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  ) async {
    moveStorageCalls += 1;
    moveStoragePaths.add(newSavePath);
    return TorrentStorageResult(ok: true, path: newSavePath);
  }

  @override
  Future<bool> prepareCategory(String category) async {
    prepareCategoryCalls += 1;
    preparedCategories.add(category);
    return true;
  }

  @override
  Future<TorrentProbeOutcome> probeConnection() async =>
      const TorrentProbeOutcome.ok('fake');

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) async {
    renameFileCalls += 1;
    return TorrentStorageResult(ok: true, path: newPath);
  }
}

/// 记下每个文件改到的相对路径，并在 moveStorage 时调 [onMoveStorage] 把内容真正
/// 落到来源根下（BUG-4245 原盘入库要读真实的盘文件）。
class _MaterializingTorrentBackend extends _FakeTorrentBackend {
  _MaterializingTorrentBackend(List<TorrentFileEntry> files)
    : super(files: files);

  final Map<int, String> renamed = <int, String>{};
  Future<void> Function()? onMoveStorage;

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) {
    renamed[fileIndex] = newPath;
    return super.renameFile(torrentId, fileIndex, newPath);
  }

  @override
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  ) async {
    await onMoveStorage?.call();
    return super.moveStorage(torrentId, newSavePath);
  }
}

/// 在磁盘上真改名、真挪动、真删除的 fake，对应内置引擎的行为：挪动时目标已存在就
/// 失败，删除按种子当前的文件名和保存位置删（BUG-6799）。
class _OnDiskTorrentBackend extends _FakeTorrentBackend {
  late String savePath;
  final Map<int, String> names = <int, String>{};
  final Map<int, int> sizes = <int, int>{};
  Future<void> Function()? beforeMoveStorage;

  File _file(String root, String name) =>
      File(p.joinAll(<String>[root, ...name.split('/')]));

  @override
  TorrentBackendCapabilities get capabilities =>
      const TorrentBackendCapabilities(<TorrentEngineFeature>{
        TorrentEngineFeature.pause,
        TorrentEngineFeature.removal,
      });

  @override
  Future<List<TorrentFileEntry>> listFiles(String torrentId) async =>
      <TorrentFileEntry>[
        for (final MapEntry<int, String> file in names.entries)
          TorrentFileEntry(
            name: file.value,
            size: sizes[file.key]!,
            progress: 1,
            index: file.key,
          ),
      ];

  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async => <TorrentSnapshot>[
    TorrentSnapshot(
      hash: _torrentHash,
      name: 'Show',
      progress: 1,
      phase: TorrentPhase.seeding,
      savePath: savePath,
      contentPath: savePath,
      amountLeft: 0,
    ),
  ];

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) async {
    final File target = _file(savePath, newPath);
    await target.parent.create(recursive: true);
    await _file(savePath, names[fileIndex]!).rename(target.path);
    names[fileIndex] = newPath;
    return super.renameFile(torrentId, fileIndex, newPath);
  }

  @override
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  ) async {
    await beforeMoveStorage?.call();
    for (final String name in names.values) {
      if (await _file(newSavePath, name).exists()) {
        return const TorrentStorageResult(ok: false, error: 'file exists');
      }
    }
    for (final String name in names.values) {
      final File target = _file(newSavePath, name);
      await target.parent.create(recursive: true);
      await _file(savePath, name).rename(target.path);
    }
    savePath = newSavePath;
    return super.moveStorage(torrentId, newSavePath);
  }

  @override
  Future<bool> removeTorrent(
    String torrentId, {
    bool deleteFiles = false,
  }) async {
    if (deleteFiles) {
      for (final String name in names.values) {
        final File file = _file(savePath, name);
        if (await file.exists()) await file.delete();
      }
    }
    return true;
  }
}

/// 按内置引擎的真实分类规则列种子的 fake：分类 = 「下载根/分类」目录
/// （[DownloadSaveRoots.ownsCategoryPath]，与 `EmbeddedTorrentBackend.listTorrents`
/// 同一判据），不带分类时列全部。
class _DirectoryCategoryTorrentBackend extends _FakeTorrentBackend {
  _DirectoryCategoryTorrentBackend({required this.saveRoots});

  final DownloadSaveRoots saveRoots;
  final List<TorrentSnapshot> _seeded = <TorrentSnapshot>[];

  void seed(TorrentSnapshot snapshot) => _seeded.add(snapshot);

  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async {
    listTorrentsCalls += 1;
    return <TorrentSnapshot>[
      for (final TorrentSnapshot snapshot in _seeded)
        if (category == null ||
            saveRoots.ownsCategoryPath(snapshot.savePath, category))
          snapshot,
    ];
  }
}

/// 带文件优先级能力的 fake：记录每次写入的优先级与被改名的文件序号。
class _FakeDetailTorrentBackend extends _FakeTorrentBackend {
  _FakeDetailTorrentBackend({
    required List<TorrentSnapshot> snapshots,
    required List<TorrentFileEntry> files,
  }) : super(snapshots: snapshots, files: files);

  bool priorityResult = true;
  final Map<int, TorrentFilePriority> priorities = <int, TorrentFilePriority>{};
  final List<int> renamedIndexes = <int>[];

  /// 每次 removeTorrent 的 deleteFiles 参数。
  final List<bool> removeDeleteFiles = <bool>[];

  @override
  Future<bool> removeTorrent(
    String torrentId, {
    bool deleteFiles = false,
  }) async {
    removeDeleteFiles.add(deleteFiles);
    return true;
  }

  @override
  TorrentBackendCapabilities get capabilities =>
      const TorrentBackendCapabilities(<TorrentEngineFeature>{
        TorrentEngineFeature.pause,
        TorrentEngineFeature.detail,
        TorrentEngineFeature.removal,
      });

  @override
  Future<List<TorrentPeerDetail>?> listPeers(String torrentId) async => null;

  @override
  Future<List<TorrentTrackerDetail>?> listTrackers(String torrentId) async =>
      null;

  @override
  Future<List<TorrentFilePriority>?> filePriorities(String torrentId) async =>
      null;

  @override
  Future<bool> setFilePriority(
    String torrentId,
    int fileIndex,
    TorrentFilePriority priority,
  ) async {
    if (!priorityResult) return false;
    priorities[fileIndex] = priority;
    return true;
  }

  @override
  Future<TorrentSessionStatusInfo?> sessionStatus() async => null;

  @override
  Future<TorrentPieceStates?> pieceStates(String torrentId) async => null;

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) {
    renamedIndexes.add(fileIndex);
    return super.renameFile(torrentId, fileIndex, newPath);
  }
}

/// 能以暂停态添加 .torrent 的 fake：单文件选择（CoreAudio/TMW）走这条路。
/// 后端当前持有哪些种子随 add/remove 变化，文件优先级按写入回读。
class _FakePausedMetainfoBackend extends _FakeDetailTorrentBackend {
  _FakePausedMetainfoBackend({required this.fileCount})
    : super(
        snapshots: const <TorrentSnapshot>[],
        files: const <TorrentFileEntry>[],
      );

  @override
  TorrentBackendCapabilities get capabilities =>
      const TorrentBackendCapabilities(<TorrentEngineFeature>{
        TorrentEngineFeature.pause,
        TorrentEngineFeature.detail,
        TorrentEngineFeature.removal,
        TorrentEngineFeature.metainfo,
        TorrentEngineFeature.pausedMetainfo,
      });

  final int fileCount;
  final Set<String> held = <String>{};
  final List<String> pausedAdds = <String>[];

  /// 整颗（非选择性）.torrent 加入：不暂停、不写优先级。
  final List<String> wholeAdds = <String>[];

  @override
  Future<bool> addTorrentMetainfo(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async {
    final String hash = (payload.torrentId ?? '').toLowerCase();
    wholeAdds.add(hash);
    held.add(hash);
    return true;
  }

  @override
  Future<bool> addTorrentMetainfoPaused(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
  }) async {
    final String hash = (payload.torrentId ?? '').toLowerCase();
    pausedAdds.add(hash);
    held.add(hash);
    return true;
  }

  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async => <TorrentSnapshot>[
    for (final String hash in held)
      TorrentSnapshot(
        hash: hash,
        name: 'pack',
        progress: 0.1,
        phase: TorrentPhase.downloading,
        savePath: '/downloads',
        contentPath: '/downloads/pack',
        amountLeft: 100,
      ),
  ];

  @override
  Future<List<TorrentFilePriority>?> filePriorities(String torrentId) async =>
      <TorrentFilePriority>[
        for (int index = 0; index < fileCount; index++)
          priorities[index] ?? TorrentFilePriority.normal,
      ];

  @override
  Future<bool> removeTorrent(
    String torrentId, {
    bool deleteFiles = false,
  }) async {
    held.remove(torrentId.toLowerCase());
    return super.removeTorrent(torrentId, deleteFiles: deleteFiles);
  }
}

/// Records the real coordinator fetch contract without doing network or sidecar IO.
class _RecordingMetadataProvider extends _UnavailableAniListMetadataProvider {
  _RecordingMetadataProvider(this.providerKind);

  @override
  final VideoMetadataProviderKind providerKind;
  final List<VideoMetadataLookup> lookups = <VideoMetadataLookup>[];
  int searchCalls = 0;

  @override
  bool get isAvailable => true;

  @override
  Future<List<VideoMetadataWork>> search(
    VideoMetadataSearchRequest request,
  ) async {
    searchCalls++;
    throw StateError('confirmed identity must not use title search');
  }

  @override
  Future<VideoMetadataWork?> fetchWork(VideoMetadataLookup lookup) async {
    lookups.add(lookup);
    throw StateError('recorded confirmed lookup');
  }
}

/// 记录投递到更新提醒端口的批次（不落库、不发通知）。
class _RecordingUpdateFeed implements UpdateFeedPublisher {
  final List<({UpdateFeedKind kind, List<UpdateFeedDraft> drafts})> batches =
      <({UpdateFeedKind kind, List<UpdateFeedDraft> drafts})>[];

  @override
  Future<void> publishBatch(
    UpdateFeedKind kind,
    List<UpdateFeedDraft> drafts,
  ) async {
    batches.add((kind: kind, drafts: List<UpdateFeedDraft>.of(drafts)));
  }
}

/// 带移除能力的假后端（BUG-2776）：[failingIds] 里的种子摘除返回 false。
class _RemovingTorrentBackend extends _FakeTorrentBackend {
  _RemovingTorrentBackend({
    super.snapshots,
    this.failingIds = const <String>{},
    this.presenceOverrides = const <String, TorrentPresence>{},
  });

  /// 非空时 [torrentPresence] 对这些种子照答（远程引擎的「有、但不归你」/ 旧 host 的
  /// 「说不准」），其余按列表推断。
  final Map<String, TorrentPresence> presenceOverrides;

  @override
  Future<TorrentPresence> torrentPresence(String torrentId) async =>
      presenceOverrides[torrentId] ?? await super.torrentPresence(torrentId);

  @override
  TorrentBackendCapabilities get capabilities =>
      const TorrentBackendCapabilities(<TorrentEngineFeature>{
        TorrentEngineFeature.pause,
        TorrentEngineFeature.removal,
      });

  final Set<String> failingIds;
  final List<(String, bool)> removals = <(String, bool)>[];

  @override
  Future<bool> removeTorrent(
    String torrentId, {
    bool deleteFiles = false,
  }) async {
    removals.add((torrentId, deleteFiles));
    return !failingIds.contains(torrentId);
  }
}

/// 不宣告 [TorrentEngineFeature.removal] 的后端，但仍记下误发的摘除调用——管线的
/// 删除路径吞掉后端异常，不记录的话「越过能力闸门去摘」不会红。
class _UndeclaredRemovalBackend extends _FakeTorrentBackend {
  final List<(String, bool)> removals = <(String, bool)>[];

  @override
  Future<bool> removeTorrent(
    String torrentId, {
    bool deleteFiles = false,
  }) async {
    removals.add((torrentId, deleteFiles));
    return true;
  }
}

/// 可变的假后端（BUG-6359）：[unreachable] 时两个「列」按契约抛
/// [TorrentBackendUnreachable]；[presence] 非 null 时点名查询照答它，否则按 [live] 推断。
class _FlakyTorrentBackend extends _FakeTorrentBackend {
  _FlakyTorrentBackend({super.files}) : super(snapshots: <TorrentSnapshot>[]);

  bool unreachable = false;
  TorrentPresence? presence;

  List<TorrentSnapshot> get live => snapshots;

  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async {
    if (unreachable) {
      listTorrentsCalls += 1;
      throw const TorrentBackendUnreachable('host restarting');
    }
    return super.listTorrents(category: category, hashes: hashes);
  }

  @override
  Future<List<TorrentFileEntry>> listFiles(String torrentId) async {
    if (unreachable) {
      throw const TorrentBackendUnreachable('host restarting');
    }
    return super.listFiles(torrentId);
  }

  @override
  Future<TorrentPresence> torrentPresence(String torrentId) async =>
      presence ?? await super.torrentPresence(torrentId);
}
