// 存储页按条目删自动截帧封面（拍板台 design-arch-b1-cover-anime4k）：只动来源仍是
// autoFrame 的、指针仍指着它的、没有合集等别的行指着同一文件的封面；清指针在库事务里，
// 来源记录按来源撤。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/library/auto_frame_cover_write.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show CoverMeta, CoverOrigin;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Directory coversDir;
  late FushiDatabase db;
  late CoverMetaStore meta;

  Future<String> insertVideoWithCover(String uid) async {
    final File cover = File(p.join(coversDir.path, '$uid.jpg'))
      ..writeAsBytesSync(<int>[1, 2, 3]);
    await db.customStatement(
      'INSERT INTO video_books (book_uid, title, video_path, cover_path) '
      'VALUES (?, ?, ?, ?)',
      <Object?>[
        uid,
        uid,
        rootRegistry.toStored(p.join(tmp.path, '$uid.mkv')).encode(),
        rootRegistry.toStored(cover.path).encode(),
      ],
    );
    return cover.path;
  }

  Future<String?> coverOf(String uid) async => rootRegistry.resolveNullable(
    (await VideoBookRepository(db).getByBookUid(uid))?.coverPath,
  );

  Future<AutoFrameCoverReleaseResult> release(String uid, String path) =>
      releaseAutoFrameVideoCover(
        db,
        bookUid: uid,
        coverPath: path,
        coversDirectory: coversDir,
      );

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_cover_release_');
    coversDir = Directory(p.join(tmp.path, 'video_covers'))..createSync();
    enginePaths = FixedEnginePaths(documents: tmp, support: tmp, temp: tmp);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    meta = CoverMetaStore(coversDir);
  });

  tearDown(() async {
    await db.close();
    CoverMetaStore.debugResetForTesting();
    enginePaths = const UninstalledEnginePaths();
    tmp.deleteSync(recursive: true);
  });

  test('自动截帧封面：清指针、撤来源记录', () async {
    final String cover = await insertVideoWithCover('a');
    await meta.set('a', const CoverMeta(origin: CoverOrigin.autoFrame));

    expect(await release('a', cover), AutoFrameCoverReleaseResult.released);

    expect(await coverOf('a'), isNull);
    expect(await meta.getFresh('a'), isNull);
  });

  test('手动封面 / 没有来源记录的封面一律不动', () async {
    final String manual = await insertVideoWithCover('m');
    await meta.set('m', const CoverMeta(origin: CoverOrigin.manual));
    final String legacy = await insertVideoWithCover('l');

    expect(
      await release('m', manual),
      AutoFrameCoverReleaseResult.notAutoFrame,
    );
    expect(
      await release('l', legacy),
      AutoFrameCoverReleaseResult.notAutoFrame,
    );
    expect(await coverOf('m'), manual);
    expect(await coverOf('l'), legacy);
    expect((await meta.getFresh('m'))!.origin, CoverOrigin.manual);
  });

  test('指针在列出之后换了：不动新指针', () async {
    await insertVideoWithCover('a');
    await meta.set('a', const CoverMeta(origin: CoverOrigin.autoFrame));
    final String stale = p.join(coversDir.path, 'old.jpg');

    expect(
      await release('a', stale),
      AutoFrameCoverReleaseResult.pointerChanged,
    );
    expect(await coverOf('a'), isNotNull);
    expect((await meta.getFresh('a'))!.origin, CoverOrigin.autoFrame);
  });

  test('合集也指着同一个文件：不清视频行的指针（清了也回收不了）', () async {
    final String cover = await insertVideoWithCover('a');
    await meta.set('a', const CoverMeta(origin: CoverOrigin.autoFrame));
    await db.customStatement(
      'INSERT INTO media_collections (name, cover_path, created_at) '
      'VALUES (?, ?, ?)',
      <Object?>['c', rootRegistry.toStored(cover).encode(), 0],
    );

    expect(
      await release('a', cover),
      AutoFrameCoverReleaseResult.referencedElsewhere,
    );
    expect(await coverOf('a'), cover);
  });

  test('刮削资料清理占着维护门时什么都不动', () async {
    final String cover = await insertVideoWithCover('a');
    await meta.set('a', const CoverMeta(origin: CoverOrigin.autoFrame));
    final VideoScrapeOperationLease lease =
        VideoScrapeOperationGate.tryEnterMaintenance()!;
    try {
      expect(
        await release('a', cover),
        AutoFrameCoverReleaseResult.maintenanceActive,
      );
    } finally {
      lease.release();
    }
    expect(await coverOf('a'), cover);
  });
}
