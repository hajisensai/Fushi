// 视频封面增强（设计 §3.4，取代视频库页的 `_maybeBackfillCovers` + 会话级
// `CoverBackfillLedger` 与服务端扫描里的内联抽帧）：worker + VideoCoverEnrichment 的行为。
import 'dart:io';

import 'package:drift/drift.dart' show QueryRow;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment.dart';
import 'package:fushi_engine/media/video/library/video_library_maintenance.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show CoverMeta, CoverOrigin;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 抽帧替身：记下每次调用；[result] 决定成功（写一张封面）还是失败（null）。
final class _FakeExtractor {
  _FakeExtractor(this.coversDir);

  final Directory coversDir;
  bool succeed = true;
  final List<(String, bool)> calls = <(String, bool)>[];

  Future<String?> call({
    required String videoPath,
    required String bookUid,
    required bool diagnosticOnly,
  }) async {
    calls.add((videoPath, diagnosticOnly));
    if (!succeed) return null;
    final File cover = File(p.join(coversDir.path, '$bookUid.jpg'));
    await cover.writeAsBytes(<int>[1, 2, 3]);
    return cover.path;
  }
}

void main() {
  late Directory tmp;
  late Directory coversDir;
  late FushiDatabase db;
  late _FakeExtractor extractor;
  late LibraryEnrichmentWorker worker;
  late List<EnrichmentCompletion> completions;

  // 裸 SQL 写库内形态（`video_path` / `cover_path` 存 `StoredPath` 文本）。
  Future<void> insertVideo(String uid, String path, {String? cover}) =>
      db.customStatement(
        'INSERT INTO video_books (book_uid, title, video_path, cover_path) '
        'VALUES (?, ?, ?, ?)',
        <Object?>[
          uid,
          uid,
          rootRegistry.toStored(path).encode(),
          rootRegistry.toStoredNullable(cover)?.encode(),
        ],
      );

  Future<String?> coverOf(String uid) async => rootRegistry.resolveNullable(
    (await VideoBookRepository(db).getByBookUid(uid))?.coverPath,
  );

  Future<List<Map<String, Object?>>> jobs() async => <Map<String, Object?>>[
    for (final QueryRow row
        in await db
            .customSelect(
              'SELECT unit_uid, state, input_signature, last_error, attempts '
              'FROM library_enrichment_jobs ORDER BY unit_uid',
            )
            .get())
      row.data,
  ];

  Future<List<Map<String, Object?>>> jobRows() async => <Map<String, Object?>>[
    for (final QueryRow row
        in await db
            .customSelect(
              'SELECT * FROM library_enrichment_jobs ORDER BY job_id',
            )
            .get())
      row.data,
  ];

  File videoFile(String name, {String content = 'video-bytes'}) {
    final File f = File(p.join(tmp.path, name))..writeAsStringSync(content);
    return f;
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_enrichment_');
    coversDir = Directory(p.join(tmp.path, 'video_covers'))..createSync();
    enginePaths = FixedEnginePaths(documents: tmp, support: tmp, temp: tmp);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    extractor = _FakeExtractor(coversDir);
    worker = LibraryEnrichmentWorker(
      db,
      handlers: <EnrichmentHandler>[
        VideoCoverEnrichment(
          db,
          extract: extractor.call,
          coversDirectory: () async => coversDir,
        ),
      ],
      workerId: 'test',
    );
    completions = <EnrichmentCompletion>[];
    worker.completions.listen(completions.add);
  });

  tearDown(() async {
    await worker.stop();
    // 封面 / 指纹对账订阅书库行读缓存：随库撤掉。
    VideoLibraryProjection.release(db);
    await db.close();
    CoverMetaStore.debugResetForTesting();
    enginePaths = const UninstalledEnginePaths();
    tmp.deleteSync(recursive: true);
  });

  test('对账只入列缺封面的本地可抽帧行；做完写封面、删作业、通知 changed', () async {
    final File ep1 = videoFile('ep1.mkv');
    final File withCover = videoFile('ep2.mkv');
    final File existingCover = File(p.join(coversDir.path, 'has.jpg'))
      ..writeAsBytesSync(<int>[9]);
    await insertVideo('ep1', ep1.path);
    await insertVideo('has', withCover.path, cover: existingCover.path);
    await insertVideo('url', 'https://example.com/stream.mp4');
    await insertVideo('manifest', p.join(tmp.path, 'season.m3u8'));

    worker.start();
    await worker.drain();

    expect(extractor.calls, <(String, bool)>[(ep1.path, true)]);
    expect(await coverOf('ep1'), p.join(coversDir.path, 'ep1.jpg'));
    expect(await coverOf('has'), existingCover.path);
    expect(await jobs(), isEmpty);
    expect(completions, hasLength(1));
    final EnrichmentOutcome outcome = completions.single.outcome;
    expect(outcome, isA<EnrichmentDone>());
    expect((outcome as EnrichmentDone).changed, isTrue);
  });

  test('新行落库即对账入列（不靠页面）', () async {
    worker.start();
    await worker.drain();
    final File ep = videoFile('late.mkv');
    final Future<EnrichmentCompletion> done = worker.completions.first;
    // 经 drift 写口落库（发表更新通知），不调 drain：只靠 worker 自己的对账触发。
    await db
        .into(db.videoBooks)
        .insert(
          VideoBooksCompanion.insert(
            bookUid: 'late',
            title: 'late',
            videoPath: rootRegistry.toStored(ep.path),
          ),
        );
    await done.timeout(const Duration(seconds: 20));
    expect(await coverOf('late'), p.join(coversDir.path, 'late.jpg'));
  });

  test('抽不出帧记 failed 连同签名；签名不变不再白烧，文件变了自动再试', () async {
    final File ep = videoFile('hollow.mkv', content: 'a');
    await insertVideo('hollow', ep.path);
    extractor.succeed = false;
    worker.start();
    await worker.drain();
    expect(extractor.calls, hasLength(1));
    List<Map<String, Object?>> rows = await jobs();
    expect(rows.single['state'], 'failed');
    expect(rows.single['last_error'], 'extract-failed');
    final FileStat stat = ep.statSync();
    expect(
      rows.single['input_signature'],
      '${stat.size}:${stat.modified.millisecondsSinceEpoch}|none',
    );

    await worker.drain();
    expect(extractor.calls, hasLength(1), reason: '失败跨对账记住，不再重试');

    // 下载补完 / 换了文件：签名变了 → 复查放回 pending → 再试一次。
    ep.writeAsStringSync('now-a-real-video-with-more-bytes');
    extractor.succeed = true;
    await worker.drain();
    expect(extractor.calls, hasLength(2));
    expect(await coverOf('hollow'), isNotNull);
    rows = await jobs();
    expect(rows, isEmpty);
  });

  test('文件不在：不进抽帧，记 file-missing；文件回来后再试', () async {
    final String path = p.join(tmp.path, 'offline.mkv');
    await insertVideo('offline', path);
    worker.start();
    await worker.drain();
    expect(extractor.calls, isEmpty);
    expect((await jobs()).single['last_error'], 'file-missing');
    expect(
      (await jobs()).single['input_signature'],
      '$kVideoFileMissingSignature|none',
    );

    File(path).writeAsStringSync('back');
    await worker.drain();
    expect(extractor.calls, hasLength(1));
    expect(await jobs(), isEmpty);
  });

  test('用户「重新获取」把失败作业放回队列', () async {
    final File ep = videoFile('retry.mkv');
    await insertVideo('retry', ep.path);
    extractor.succeed = false;
    worker.start();
    await worker.drain();
    extractor.succeed = true;
    expect(
      await LibraryEnrichmentQueue(db).retryFailed(
        unitType: EnrichmentUnitType.video,
        kind: EnrichmentJobKind.cover,
      ),
      1,
    );
    await worker.drain();
    expect(extractor.calls, hasLength(2));
    expect(await coverOf('retry'), isNotNull);
  });

  test('刮削资料清理占着门：作业挡回 pending，门一放接着做', () async {
    final File ep = videoFile('gate.mkv');
    await insertVideo('gate', ep.path);
    final VideoScrapeOperationLease maintenance =
        VideoScrapeOperationGate.tryEnterMaintenance()!;
    worker.start();
    await worker.drain();
    expect(extractor.calls, isEmpty);
    expect((await jobs()).single['state'], 'pending');

    maintenance.release();
    await Future<void>.delayed(Duration.zero);
    await worker.drain();
    expect(extractor.calls, hasLength(1));
    expect(await jobs(), isEmpty);
  });

  test('起动时把上一个进程留下的 running 复位后接着做', () async {
    final File ep = videoFile('crash.mkv');
    await insertVideo('crash', ep.path);
    await db.customStatement(
      'INSERT INTO library_enrichment_jobs (unit_type, unit_uid, job_kind, '
      "state, claimed_by, created_at, updated_at) VALUES ('video', 'crash', "
      "'cover', 'running', 'old-process', 1, 1)",
    );
    worker.start();
    await worker.drain();
    expect(extractor.calls, hasLength(1));
    expect(await jobs(), isEmpty);
  });

  test('单元删了：对账删掉它的作业', () async {
    await insertVideo('gone', p.join(tmp.path, 'gone.mkv'));
    worker.start();
    await worker.drain();
    expect(await jobs(), hasLength(1)); // file-missing
    await db.customStatement("DELETE FROM video_books WHERE book_uid = 'gone'");
    await worker.drain();
    expect(await jobs(), isEmpty);
  });

  test('起动对账：指针非空而文件不在的行（封面目录内外）入列重抽；同名文件在目录里的不算缺', () async {
    final File lostEp = videoFile('lost.mkv');
    final File legacyEp = videoFile('legacy.mkv');
    final File healEp = videoFile('heal.mkv');
    final File fineEp = videoFile('fine.mkv');
    final File fineCover = File(p.join(tmp.path, 'poster.jpg'))
      ..writeAsBytesSync(<int>[7]);
    File(p.join(coversDir.path, 'heal.jpg')).writeAsBytesSync(<int>[5]);
    // 封面目录内、文件没了。
    await insertVideo(
      'lost',
      lostEp.path,
      cover: p.join(coversDir.path, 'lost.jpg'),
    );
    // 数据根迁移遗留的旧绝对路径（目录外、没有 meta 记录）。
    await insertVideo(
      'legacy',
      legacyEp.path,
      cover: p.join(tmp.path, 'old_root', 'video_covers', 'legacy.jpg'),
    );
    // 指针过期但封面目录里有同名文件：封面指针维护自愈，不重抽。
    await insertVideo(
      'heal',
      healEp.path,
      cover: p.join(tmp.path, 'old_root', 'video_covers', 'heal.jpg'),
    );
    // 目录外的封面还在。
    await insertVideo('fine', fineEp.path, cover: fineCover.path);

    worker.start();
    await worker.drain();
    expect(extractor.calls.map(((String, bool) c) => c.$1).toSet(), <String>{
      lostEp.path,
      legacyEp.path,
    });
    expect(await coverOf('lost'), p.join(coversDir.path, 'lost.jpg'));
    expect(await coverOf('legacy'), p.join(coversDir.path, 'legacy.jpg'));
    expect(await coverOf('fine'), fineCover.path);
    expect(await jobs(), isEmpty);
  });

  test('起动之后封面文件被删：书库封面指针维护只发信号，worker 对账入列重抽', () async {
    final File ep = videoFile('gone_cover.mkv');
    final File cover = File(p.join(coversDir.path, 'gone_cover.jpg'))
      ..writeAsBytesSync(<int>[1]);
    await insertVideo('gone_cover', ep.path, cover: cover.path);
    worker.start();
    await worker.drain();
    expect(extractor.calls, isEmpty);

    cover.deleteSync();
    final Future<EnrichmentCompletion> done = worker.completions.first;
    await VideoLibraryMaintenance.of(
      db,
    ).repairMovedCoverPaths(await db.allVideoBooks());
    expect(await jobs(), isEmpty, reason: '封面指针维护不写作业表');
    await done.timeout(const Duration(seconds: 20));
    expect(extractor.calls, <(String, bool)>[(ep.path, true)]);
    expect(cover.existsSync(), isTrue);
  });

  test('封面来源受保护：记成终态 failed（签名带来源），再报不可用不重复入列；来源变了再试', () async {
    final File ep = videoFile('manual.mkv');
    final String manualCover = p.join(coversDir.path, 'manual.jpg');
    await insertVideo('manual', ep.path, cover: manualCover);
    final CoverMetaStore store = CoverMetaStore(coversDir);
    await store.set('manual', const CoverMeta(origin: CoverOrigin.manual));
    worker.start();
    await worker.drain();
    expect(extractor.calls, isEmpty);
    final Map<String, Object?> failed = (await jobs()).single;
    expect(failed['state'], 'failed');
    expect(failed['last_error'], 'protected-origin');
    expect(failed['input_signature'], endsWith('|manual'));

    final List<Map<String, Object?>> before = await jobRows();
    await VideoLibraryMaintenance.of(
      db,
    ).repairMovedCoverPaths(await db.allVideoBooks());
    await worker.drain();
    expect(extractor.calls, isEmpty);
    expect(await jobRows(), before, reason: '终态 failed 挡住重复入列，作业行一个字节没动');

    // 用户清掉手选封面的来源记录：签名变了，下一次对账（drain 显式要一次）复查放回
    // pending，这回准入放行。
    await store.remove('manual');
    await worker.drain();
    expect(extractor.calls, <(String, bool)>[(ep.path, true)]);
    expect(await jobs(), isEmpty);
  });

  test('库内形态是逻辑路径（fushi-root）的行照常抽帧；封面不在的对账也认得（BUG-5788）', () async {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{
        StorageRootId.documents: tmp.path,
      }),
    );
    addTearDown(() => rootRegistry.registerRoots(StorageRootTable.none));
    final File fresh = videoFile('rooted.mkv');
    final File lost = videoFile('rooted_lost.mkv');
    await insertVideo('rooted', fresh.path);
    await insertVideo(
      'rooted_lost',
      lost.path,
      cover: p.join(coversDir.path, 'rooted_lost.jpg'),
    );
    final List<String> stored = <String>[
      for (final QueryRow row
          in await db
              .customSelect('SELECT video_path, cover_path FROM video_books')
              .get()) ...<String>[
        row.read<String>('video_path'),
        ?row.read<String?>('cover_path'),
      ],
    ];
    expect(stored, everyElement(startsWith(StoredPath.rootPrefix)));

    worker.start();
    await worker.drain();
    expect(extractor.calls.map(((String, bool) c) => c.$1).toSet(), <String>{
      fresh.path,
      lost.path,
    });
    expect(await coverOf('rooted'), p.join(coversDir.path, 'rooted.jpg'));
    expect(await jobs(), isEmpty);
  });

  test('逻辑路径在本宿主解析不了：记 file-missing，不当成流静默放过（BUG-5788）', () async {
    await db.customStatement(
      'INSERT INTO video_books (book_uid, title, video_path) VALUES (?, ?, ?)',
      <Object?>['gone_src', 'gone_src', '${StoredPath.sourcePrefix}999/ep.mkv'],
    );
    worker.start();
    await worker.drain();
    expect(extractor.calls, isEmpty);
    expect((await jobs()).single['last_error'], 'file-missing');
  });

  test('封面增强不做同步文件 IO（app 上跑在 UI isolate，视频常在网络盘）', () {
    final String source = File(
      'lib/media/library_enrichment/video_cover_enrichment.dart',
    ).readAsStringSync();
    expect(source, isNot(matches(RegExp(r'\b\w+Sync\('))));
  });
}
