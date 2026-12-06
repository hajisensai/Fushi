// `e5/seed`（设计 §3.4）：升级时把「缺封面的本地视频行」一次入列封面作业。
//
// 段排在 `d2/paths` 之后，输入里的 `video_path` 已是 `StoredPath` 文本形态，所以种子直接
// 写 `fushi-root://` / `fushi-src://` / `fushi-ext:` 值（行用原始 SQL 插，不依赖列的运行期
// 类型）。
import 'package:drift/drift.dart' show QueryRow;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_core/src/database/migrations/v183/e5_seed.dart';
import 'package:test/test.dart';

Future<void> _insertVideo(
  FushiDatabase db,
  String uid,
  String path, {
  String? cover,
}) => db.customStatement(
  'INSERT INTO video_books (book_uid, title, video_path, cover_path) '
  'VALUES (?, ?, ?, ?)',
  <Object?>[uid, uid, path, cover],
);

Future<List<Map<String, Object?>>> _jobs(FushiDatabase db) async =>
    <Map<String, Object?>>[
      for (final QueryRow row
          in await db
              .customSelect(
                'SELECT unit_type, unit_uid, job_kind, state, attempts, '
                'input_signature, claimed_by FROM library_enrichment_jobs '
                'ORDER BY unit_uid',
              )
              .get())
        row.data,
    ];

V183SegmentContext _ctx(FushiDatabase db) => V183SegmentContext(
  db: db,
  migrator: db.createMigrator(),
  host: DatabaseHostContext.forTests(),
  segmentId: 'e5/seed',
);

void main() {
  late FushiDatabase db;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.customStatement(
      'INSERT INTO media_sources '
      '(id, label, media_kind, transport, root_path, created_at) '
      "VALUES (1, 'local', 'video', 'local', 'D:/Anime', 1), "
      "(2, 'nas', 'video', 'sftp', '/srv/anime', 1)",
    );
  });

  tearDown(() => db.close());

  test('缺封面的本地视频入列 cover，URL / 网络来源 / 已有封面的不入列', () async {
    await _insertVideo(db, 'rooted', 'fushi-root://documents/videos/a.mkv');
    await _insertVideo(db, 'ext', 'fushi-ext:E:/Rips/b.mkv');
    await _insertVideo(db, 'src-local', 'fushi-src://1/Show/01.mkv');
    await _insertVideo(
      db,
      'empty-cover',
      'fushi-src://1/Show/02.mkv',
      cover: '',
    );
    await _insertVideo(db, 'src-net', 'fushi-src://2/Show/01.mkv');
    await _insertVideo(db, 'src-prefix', 'fushi-src://12/Show/01.mkv');
    await _insertVideo(db, 'url', 'https://example.com/v.m3u8');
    await _insertVideo(
      db,
      'has-cover',
      'fushi-root://documents/videos/c.mkv',
      cover: 'fushi-root://documents/video_covers/has-cover.jpg',
    );

    final V183SegmentContext ctx = _ctx(db);
    await runE5Seed(ctx);

    final List<Map<String, Object?>> jobs = await _jobs(db);
    expect(
      <Object?>[for (final Map<String, Object?> j in jobs) j['unit_uid']],
      <String>['empty-cover', 'ext', 'rooted', 'src-local'],
    );
    for (final Map<String, Object?> job in jobs) {
      expect(job['unit_type'], 'video');
      expect(job['job_kind'], 'cover');
      expect(job['state'], 'pending');
      expect(job['attempts'], 0);
      expect(job['input_signature'], isNull);
      expect(job['claimed_by'], isNull);
    }
    expect(ctx.detail['videoCoverJobs'], 4);
  });

  test('幂等：再跑一遍不重复入列、不动已有作业', () async {
    await _insertVideo(db, 'rooted', 'fushi-root://documents/videos/a.mkv');
    await runE5Seed(_ctx(db));
    await db.customStatement(
      "UPDATE library_enrichment_jobs SET state = 'failed', attempts = 1",
    );
    final V183SegmentContext again = _ctx(db);
    await runE5Seed(again);
    final List<Map<String, Object?>> jobs = await _jobs(db);
    expect(jobs, hasLength(1));
    expect(jobs.single['state'], 'failed');
    expect(again.detail['videoCoverJobs'], 0);
  });

  test('e5/seed 已登记为实现段（不再是 PendingSegment）', () {
    final V183Step step = kV183Steps.singleWhere(
      (V183Step s) => s.id == 'e5/seed',
    );
    expect(step, isA<DbSegment>());
    expect(pendingV183Segments(), isNot(contains('e5/seed (E5)')));
  });
}
