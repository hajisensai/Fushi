// 视频内容指纹增强（设计 §3.4，取代视频库页 initState 里的
// `backfillContentFingerprintsOncePerProcess`）：worker + VideoFingerprintEnrichment 的行为。
import 'dart:io';

import 'package:drift/drift.dart' show QueryRow;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/video_content_fingerprint.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late FushiDatabase db;
  late LibraryEnrichmentWorker worker;
  late List<String> computed;
  late int upgradeRequests;
  bool computeSucceeds = true;

  // 裸 SQL 写库内形态（`video_path` 存 `StoredPath` 文本）。
  Future<void> insertVideo(String uid, String path) => db.customStatement(
    'INSERT INTO video_books (book_uid, title, video_path) VALUES (?, ?, ?)',
    <Object?>[uid, uid, rootRegistry.toStored(path).encode()],
  );

  Future<Map<String, VideoContentFingerprintRow>> fingerprints() =>
      db.allVideoContentFingerprints();

  Future<List<Map<String, Object?>>> jobs() async => <Map<String, Object?>>[
    for (final QueryRow row
        in await db
            .customSelect(
              'SELECT unit_uid, job_kind, state, last_error '
              "FROM library_enrichment_jobs WHERE job_kind = 'fingerprint' "
              'ORDER BY unit_uid',
            )
            .get())
      row.data,
  ];

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_fp_enrichment_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    computed = <String>[];
    upgradeRequests = 0;
    computeSucceeds = true;
    worker = LibraryEnrichmentWorker(
      db,
      handlers: <EnrichmentHandler>[
        VideoFingerprintEnrichment(
          db,
          compute: (String path) async {
            computed.add(path);
            if (!computeSucceeds) return null;
            final FileStat stat = await File(path).stat();
            return VideoContentFingerprint(
              sizeBytes: stat.size,
              modifiedAtMs: stat.modified.millisecondsSinceEpoch,
              value: 'osh:${stat.size}',
            );
          },
          requestFullHashUpgrade: () => upgradeRequests++,
        ),
      ],
      workerId: 'test',
    );
  });

  tearDown(() async {
    await worker.stop();
    // 封面 / 指纹对账订阅书库行读缓存：随库撤掉。
    VideoLibraryProjection.release(db);
    await db.close();
    tmp.deleteSync(recursive: true);
  });

  test('没有指纹的本地文件行入列并记下指纹；URL / 播放列表行不入列', () async {
    final File ep = File(p.join(tmp.path, 'ep.mkv'))..writeAsStringSync('xx');
    await insertVideo('ep', ep.path);
    await insertVideo('url', 'https://example.com/ep.mp4');
    worker.start();
    await worker.drain();
    expect(computed, <String>[ep.path]);
    expect((await fingerprints()).keys, <String>['ep']);
    expect(await jobs(), isEmpty);
    expect(upgradeRequests, greaterThanOrEqualTo(2), reason: '起动一次 + 记下采样指纹一次');
  });

  test('库内形态是逻辑路径（fushi-root）的行照常解析、算指纹（BUG-5788）', () async {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{
        StorageRootId.documents: tmp.path,
      }),
    );
    addTearDown(() => rootRegistry.registerRoots(StorageRootTable.none));
    final File ep = File(p.join(tmp.path, 'rooted.mkv'))
      ..writeAsStringSync('xx');
    await insertVideo('rooted', ep.path);
    final String stored =
        (await db
                .customSelect(
                  "SELECT video_path FROM video_books WHERE book_uid = 'rooted'",
                )
                .getSingle())
            .read<String>('video_path');
    expect(stored, startsWith(StoredPath.rootPrefix));
    worker.start();
    await worker.drain();
    expect(computed, <String>[ep.path]);
    expect((await fingerprints()).keys, <String>['rooted']);
  });

  test('逻辑路径在本宿主解析不了：记 file-missing，不当成流静默放过（BUG-5788）', () async {
    await db.customStatement(
      'INSERT INTO video_books (book_uid, title, video_path) VALUES (?, ?, ?)',
      <Object?>['gone', 'gone', '${StoredPath.sourcePrefix}999/ep.mkv'],
    );
    worker.start();
    await worker.drain();
    expect(computed, isEmpty);
    expect((await jobs()).single['last_error'], 'file-missing');
  });

  test('已有指纹（扫描当场记的）不重算', () async {
    final File ep = File(p.join(tmp.path, 'scanned.mkv'))
      ..writeAsStringSync('xx');
    await insertVideo('scanned', ep.path);
    await recordVideoContentFingerprint(
      db,
      'scanned',
      const VideoContentFingerprint(
        sizeBytes: 2,
        modifiedAtMs: 1,
        value: 'sha256:abc',
      ),
    );
    worker.start();
    await worker.drain();
    expect(computed, isEmpty);
  });

  test('算不出（还在下载）记 failed；文件变了自动再算', () async {
    final File ep = File(p.join(tmp.path, 'dl.mkv'))..writeAsStringSync('a');
    await insertVideo('dl', ep.path);
    computeSucceeds = false;
    worker.start();
    await worker.drain();
    expect((await jobs()).single['last_error'], 'fingerprint-unavailable');
    await worker.drain();
    expect(computed, hasLength(1), reason: '签名不变不重算');

    ep.writeAsStringSync('download-finished');
    computeSucceeds = true;
    await worker.drain();
    expect(computed, hasLength(2));
    expect((await fingerprints()).keys, <String>['dl']);
  });

  test('文件不在：不读盘，记 file-missing', () async {
    await insertVideo('off', p.join(tmp.path, 'offline.mkv'));
    worker.start();
    await worker.drain();
    expect(computed, isEmpty);
    expect((await jobs()).single['last_error'], 'file-missing');
  });

  test('视频行删了：对账清掉它的指纹与作业', () async {
    final File ep = File(p.join(tmp.path, 'del.mkv'))..writeAsStringSync('x');
    await insertVideo('del', ep.path);
    worker.start();
    await worker.drain();
    expect((await fingerprints()).keys, <String>['del']);
    await db.customStatement("DELETE FROM video_books WHERE book_uid = 'del'");
    await worker.drain();
    expect(await fingerprints(), isEmpty);
  });
}
