// 视频封面增强（设计 §3.4，取代视频库页的 `_maybeBackfillCovers` + 会话级
// `CoverBackfillLedger` 与服务端扫描里的内联抽帧）：worker + VideoCoverEnrichment 的行为。
import 'dart:io';

import 'package:drift/drift.dart' show QueryRow;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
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

  Future<void> insertVideo(String uid, String path, {String? cover}) =>
      db.customStatement(
        'INSERT INTO video_books (book_uid, title, video_path, cover_path) '
        'VALUES (?, ?, ?, ?)',
        <Object?>[uid, uid, path, cover],
      );

  Future<String?> coverOf(String uid) async =>
      (await VideoBookRepository(db).getByBookUid(uid))?.coverPath;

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

  File videoFile(String name, {String content = 'video-bytes'}) {
    final File f = File(p.join(tmp.path, name))..writeAsStringSync(content);
    return f;
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_enrichment_');
    coversDir = Directory(p.join(tmp.path, 'video_covers'))..createSync();
    enginePaths = FixedEnginePaths(
      documents: tmp.path,
      support: tmp.path,
      temp: tmp.path,
    );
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
    await db.close();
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
            videoPath: ep.path,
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
      '${stat.size}:${stat.modified.millisecondsSinceEpoch}',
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
      kVideoFileMissingSignature,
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
      await worker.retryFailed(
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

  test('封面目录里的封面文件没了：书架列出时发现并入列重抽', () async {
    final File ep = videoFile('lost.mkv');
    final String lostCover = p.join(coversDir.path, 'lost.jpg');
    await insertVideo('lost', ep.path, cover: lostCover);
    worker.start();
    await worker.drain();
    expect(extractor.calls, isEmpty, reason: '指针非空：对账不看文件');

    await VideoBookRepository(db).listForShelf();
    await worker.drain();
    expect(extractor.calls, <(String, bool)>[(ep.path, true)]);
    expect(File(lostCover).existsSync(), isTrue);
  });

  test('封面增强不做同步文件 IO（app 上跑在 UI isolate，视频常在网络盘）', () {
    final String source = File(
      'lib/media/library_enrichment/video_cover_enrichment.dart',
    ).readAsStringSync();
    expect(source, isNot(matches(RegExp(r'\b\w+Sync\('))));
  });
}
