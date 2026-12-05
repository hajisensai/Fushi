// v184（batch6 N5）：`video_download_jobs.release_payload` 加列 + 存量回填 + 种子身份 /
// 目标来源索引。造一个 183 形状的库（新装库拆掉 v184 的列与索引、user_version 置 183），
// 种下每种形态的任务，升级后逐条核对形态、任务一个不丢、没过整理的保持 NULL。
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

const List<String> _v184Indexes = <String>[
  'idx_video_download_jobs_torrent_hash',
  'idx_video_download_jobs_backend_task_id',
  'idx_video_download_jobs_target_source',
];

Future<void> _job(
  FushiDatabase db,
  String jobId, {
  required String policy,
  required String mediaKind,
  required String stage,
  String lifecycle = VideoDownloadJobLifecycle.active,
}) => db.customStatement(
  'INSERT INTO video_download_jobs (job_id, resource_provider, '
  'selected_resource_id, media_kind, title, backend_kind, fingerprint, '
  'organization_policy, lifecycle, stage, created_at, updated_at) '
  "VALUES (?, 'nyaa', ?, ?, 'T', 'embedded', ?, ?, ?, ?, 1, 1)",
  <Object?>[jobId, jobId, mediaKind, 'fp-$jobId', policy, lifecycle, stage],
);

Future<void> _file(
  FushiDatabase db,
  String jobId,
  String path, {
  required String kind,
  int? episode,
  bool target = true,
  bool placed = true,
}) => db.customStatement(
  'INSERT INTO video_download_job_files (job_id, original_relative_path, '
  'current_relative_path, target_relative_path, final_absolute_path, kind, '
  'season, episode, created_at, updated_at) '
  'VALUES (?, ?, ?, ?, ?, ?, ?, ?, 1, 1)',
  <Object?>[
    jobId,
    'src/$path',
    'src/$path',
    target ? path : null,
    placed ? '/lib/$path' : null,
    kind,
    episode == null ? null : 1,
    episode,
  ],
);

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v184_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('v183 → v184：已过整理的任务按文件行回填形态，其余保持 NULL', () async {
    final FushiDatabase seed = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    // 散装剧集。
    await _job(
      seed,
      'loose-tv',
      policy: 'library',
      mediaKind: 'tv',
      stage: VideoDownloadJobStage.import,
    );
    await _file(
      seed,
      'loose-tv',
      'Show/Season 01/E01.mkv',
      kind: 'video',
      episode: 1,
    );
    await _file(
      seed,
      'loose-tv',
      'Show/Season 01/E02.mkv',
      kind: 'video',
      episode: 2,
    );
    // 剧集包夹带并列作品（video + 无集号）。
    await _job(
      seed,
      'sibling',
      policy: 'library',
      mediaKind: 'tv',
      stage: VideoDownloadJobStage.subtitle,
    );
    await _file(
      seed,
      'sibling',
      'Show/Season 01/E01.mkv',
      kind: 'video',
      episode: 1,
    );
    await _file(seed, 'sibling', 'Show/Sequel/01.mkv', kind: 'video');
    // 只有原盘。
    await _job(
      seed,
      'disc',
      policy: 'library',
      mediaKind: 'movie',
      stage: VideoDownloadJobStage.import,
    );
    await _file(
      seed,
      'disc',
      'Work (2020)/BD/BDMV/PLAYLIST/00001.mpls',
      kind: 'other',
    );
    await _file(
      seed,
      'disc',
      'Work (2020)/BD/BDMV/STREAM/00001.m2ts',
      kind: 'other',
    );
    // 一颗种子多部电影（已完成，停在 scrape）。
    await _job(
      seed,
      'pack',
      policy: 'library',
      mediaKind: 'movie',
      stage: VideoDownloadJobStage.scrape,
      lifecycle: VideoDownloadJobLifecycle.completed,
    );
    await _file(seed, 'pack', 'Movie (2020)/Movie (2020).mkv', kind: 'video');
    await _file(seed, 'pack', 'Movie (2020)/Movie 2.mkv', kind: 'video');
    // 旧计划：原地核对，没有目标路径；多部电影是合集，「video + 无集号」不算并列作品。
    await _job(
      seed,
      'legacy-pack',
      policy: 'legacy',
      mediaKind: 'movie',
      stage: VideoDownloadJobStage.import,
    );
    await _file(seed, 'legacy-pack', 'a.mkv', kind: 'video', target: false);
    await _file(seed, 'legacy-pack', 'b.mkv', kind: 'video', target: false);
    await _job(
      seed,
      'legacy-tv',
      policy: 'legacy',
      mediaKind: 'tv',
      stage: VideoDownloadJobStage.scrape,
      lifecycle: VideoDownloadJobLifecycle.completed,
    );
    await _file(seed, 'legacy-tv', 'show.mkv', kind: 'video', target: false);
    // 受管任务停在 organize、整理意图已写：崩溃重放不重算计划，要回填。
    await _job(
      seed,
      'organize-intent',
      policy: 'library',
      mediaKind: 'tv',
      stage: VideoDownloadJobStage.organize,
      lifecycle: VideoDownloadJobLifecycle.needsAttention,
    );
    await _file(
      seed,
      'organize-intent',
      'Show/Season 01/E01.mkv',
      kind: 'video',
      episode: 1,
    );
    // 没过整理 / 不落视频库：保持 NULL。
    await _job(
      seed,
      'organize-no-intent',
      policy: 'library',
      mediaKind: 'tv',
      stage: VideoDownloadJobStage.organize,
    );
    await _file(
      seed,
      'organize-no-intent',
      'raw.mkv',
      kind: 'other',
      target: false,
      placed: false,
    );
    await _job(
      seed,
      'downloading',
      policy: 'library',
      mediaKind: 'tv',
      stage: VideoDownloadJobStage.download,
    );
    await _job(
      seed,
      'discovery',
      policy: 'discovery-book',
      mediaKind: 'book',
      stage: VideoDownloadJobStage.import,
    );
    await _file(seed, 'discovery', 'book.epub', kind: 'other');
    for (final String index in _v184Indexes) {
      await seed.customStatement('DROP INDEX "$index"');
    }
    await seed.customStatement(
      'ALTER TABLE video_download_jobs DROP COLUMN release_payload',
    );
    await seed.customStatement('PRAGMA user_version = 183');
    await seed.close();

    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    addTearDown(db.close);
    expect(
      (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
        'user_version',
      ),
      kFushiDbSchemaVersion,
    );
    final Map<String, String?> payloads = <String, String?>{
      for (final VideoDownloadJobRow job in await db.getVideoDownloadJobs())
        job.jobId: job.releasePayload,
    };
    expect(payloads, <String, String?>{
      'loose-tv': 'loose',
      'sibling': 'siblingWorks',
      'disc': 'disc',
      'pack': 'collectionPack',
      'legacy-pack': 'collectionPack',
      'legacy-tv': 'loose',
      'organize-intent': 'loose',
      'organize-no-intent': null,
      'downloading': null,
      'discovery': null,
    });
    // 文件行一条不少。
    expect(
      (await db
              .customSelect(
                'SELECT count(*) AS n FROM video_download_job_files',
              )
              .getSingle())
          .read<int>('n'),
      14,
    );
    final Set<String> indexes = <String>{
      for (final QueryRow row
          in await db
              .customSelect(
                "SELECT name FROM sqlite_master WHERE type = 'index' "
                "AND tbl_name = 'video_download_jobs'",
              )
              .get())
        row.read<String>('name'),
    };
    expect(indexes, containsAll(_v184Indexes));
  });

  test('定向查询：按指纹 / 种子身份（大小写不敏感）/ 目标来源 / id', () async {
    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    addTearDown(db.close);
    for (final String id in <String>['a', 'b', 'c']) {
      await _job(
        db,
        id,
        policy: 'library',
        mediaKind: 'tv',
        stage: VideoDownloadJobStage.download,
      );
    }
    await db.customStatement(
      "UPDATE video_download_jobs SET torrent_hash = 'ABCDEF', "
      "fingerprint = 'shared' WHERE job_id = 'a'",
    );
    await db.customStatement(
      "UPDATE video_download_jobs SET backend_task_id = 'xyz', "
      "fingerprint = 'shared' WHERE job_id = 'b'",
    );
    List<String> ids(List<VideoDownloadJobRow> rows) =>
        rows.map((VideoDownloadJobRow r) => r.jobId).toList()..sort();
    expect(ids(await db.getVideoDownloadJobsByFingerprint('shared')), <String>[
      'a',
      'b',
    ]);
    expect(
      ids(
        await db.getVideoDownloadJobsByTorrentIds(<String>[' abcdef ', 'XYZ']),
      ),
      <String>['a', 'b'],
    );
    expect(await db.getVideoDownloadJobsByTorrentIds(<String>['']), isEmpty);
    expect(
      ids(await db.getVideoDownloadJobsByIds(<String>['c', 'a', 'zz'])),
      <String>['a', 'c'],
    );
    await db.customStatement(
      "UPDATE video_download_jobs SET lifecycle = 'completed' WHERE job_id = 'c'",
    );
    expect(
      ids(await db.getCompletedVideoDownloadJobsOutsideSources(<int>{1})),
      <String>['c'],
    );
  });
}
