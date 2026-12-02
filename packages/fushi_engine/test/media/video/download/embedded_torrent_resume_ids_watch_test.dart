// BUG-5692：内置引擎保留登记里 downloadJobs 这一类持有者的变更信号是「保留集合本身」，
// 不是整张任务表。下载中的任务每轮都写行（进度 / 观察到的落盘路径 / 租约），这些写入不改变
// 哪些行持有哪颗种子，不能一路传到宿主去重推登记。
import 'dart:async';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:test/test.dart';

const String _hash = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

VideoDownloadJobRow _job({
  double stageProgress = 0,
  String lifecycle = VideoDownloadJobLifecycle.active,
  int? targetSourceId,
}) => VideoDownloadJobRow(
  jobId: 'job-1',
  resourceProvider: 'nyaa:default',
  selectedResourceId: 'resource',
  magnetUri: null,
  resourceTitle: null,
  torrentHash: _hash,
  metadataProvider: null,
  externalId: null,
  mediaKind: 'tv',
  discoveryCategory: null,
  title: 'title',
  year: null,
  season: null,
  coverUrl: null,
  backendKind: 'embedded',
  backendTaskId: _hash,
  backendProfileId: 'default',
  fingerprint: 'embedded-test',
  category: 'fushi-video',
  targetSourceId: targetSourceId,
  collectionId: null,
  organizationPolicy: 'library',
  subtitlePolicy: 'bestEffort',
  observedSavePath: null,
  targetRelativeRoot: null,
  lifecycle: lifecycle,
  stage: VideoDownloadJobStage.download,
  stageProgress: stageProgress,
  priority: 0,
  attemptCount: 0,
  maxAttempts: 3,
  nextAttemptAt: null,
  claimedBy: null,
  claimExpiresAt: null,
  lastError: null,
  createdAt: 1,
  updatedAt: 2,
  completedAt: null,
);

void main() {
  late FushiDatabase db;

  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  test('集合真变了才发：进度写入不发，任务进出保留集合才发', () async {
    final List<Set<String>> emitted = <Set<String>>[];
    final StreamSubscription<Set<String>> sub = watchEmbeddedTorrentResumeIds(
      db,
    ).listen(emitted.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(emitted, <Set<String>>[<String>{}], reason: '两张表各交一次快照后发首个集合');

    await db.upsertVideoDownloadJob(_job().toCompanion(false));
    await pumpEventQueue();
    expect(emitted.last, <String>{_hash});
    expect(emitted, hasLength(2));

    // 下载中每轮的进度写入：任务表变了，保留集合没变。
    for (final double progress in <double>[0.25, 0.5, 0.75]) {
      await db.upsertVideoDownloadJob(
        _job(stageProgress: progress).toCompanion(false),
      );
      await pumpEventQueue();
    }
    expect(emitted, hasLength(2), reason: '进度写入不改变集合，不该通知宿主');

    await db.upsertVideoDownloadJob(
      _job(lifecycle: VideoDownloadJobLifecycle.cancelled).toCompanion(false),
    );
    await pumpEventQueue();
    expect(emitted, hasLength(3));
    expect(emitted.last, isEmpty);
  });

  test('BUG-2776：已完成任务的来源被删，发出不含它的集合', () async {
    final int sourceId = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Anime',
        mediaKind: 'video',
        rootPath: '/library/anime',
        createdAt: 1,
      ),
    );
    await db.upsertVideoDownloadJob(
      _job(
        lifecycle: VideoDownloadJobLifecycle.completed,
        targetSourceId: sourceId,
      ).toCompanion(false),
    );
    final List<Set<String>> emitted = <Set<String>>[];
    final StreamSubscription<Set<String>> sub = watchEmbeddedTorrentResumeIds(
      db,
    ).listen(emitted.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(emitted, <Set<String>>[
      <String>{_hash},
    ], reason: '来源在：完成的受管任务继续做种');

    await db.deleteMediaSource(sourceId);
    await pumpEventQueue();
    expect(emitted, hasLength(2), reason: '删来源改变了保留集合，必须通知宿主');
    expect(emitted.last, isEmpty, reason: '来源已删的完成种子不再保留');
    expect(emitted.last, await loadEmbeddedTorrentResumeIds(db));
  });

  test('与 loadEmbeddedTorrentResumeIds 同一判据', () async {
    await db.upsertVideoDownloadJob(_job().toCompanion(false));
    final Set<String> first = await watchEmbeddedTorrentResumeIds(db).first;
    expect(first, await loadEmbeddedTorrentResumeIds(db));
  });
}
