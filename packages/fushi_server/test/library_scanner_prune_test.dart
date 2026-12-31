import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/library_scanner.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 服务端库扫描的**对账**：手动删掉视频文件后，重扫要回收「行还在、文件没了」的
/// 条目及其刮削资料。
///
/// 现象出处：部署无头服务端扫描入库后，用户手动删掉视频文件，服务端仍保留原条目与
/// 刮削数据——扫描器此前只增不删（`_scanVideos` 只遍历磁盘上现存的文件）。
void main() {
  late Directory tmp;
  late Directory libraryRoot;
  late FushiDatabase db;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_server_prune_');
    libraryRoot = Directory(p.join(tmp.path, 'library'))..createSync();
    final ServerPaths paths = ServerPaths(p.join(tmp.path, 'data'));
    await paths.ensureLayout();
    enginePaths = paths;
    // 生产库走 `applyPragmas`（含 `PRAGMA foreign_keys = ON`），刮削资料靠 FK
    // 级联清掉；内存测试库要显式打开同一个 pragma，否则测不到真行为。
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(
        setup: (db) => db.execute('PRAGMA foreign_keys = ON'),
      ),
    );
  });

  tearDown(() async {
    await db.close();
    enginePaths = const UninstalledEnginePaths();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  Future<ScanSummary> scan({bool prune = true}) =>
      LibraryScanner(
        db: db,
        subtitleLanguage: 'ja',
        pruneMissing: prune,
      ).scanAll(<LibraryRootConfig>[
        LibraryRootConfig(
          id: 'v',
          path: libraryRoot.path,
          kind: SourceLibraryKind.video,
        ),
      ]);

  test('BUG-6425 回收已删除的视频后，旧清单不能在同一轮又把它导回来', () async {
    final File drop = File(p.join(libraryRoot.path, 'drop.mkv'))
      ..writeAsStringSync('drop');
    File(p.join(libraryRoot.path, 'keep.mkv')).writeAsStringSync('keep');
    File(
      p.join(libraryRoot.path, 'favorites.m3u'),
    ).writeAsStringSync('drop.mkv\nkeep.mkv\n');
    final VideoBookRepository repo = VideoBookRepository(db);
    await scan();
    final int id = (await db.getAllMediaCollections())
        .where(
          (MediaCollectionRow c) =>
              c.collectionType == 'playlist' && c.name == 'favorites',
        )
        .single
        .id;
    expect(await db.getCollectionItems(id), hasLength(2));
    drop.deleteSync();
    for (final int pruned in <int>[1, 0]) {
      expect((await scan()).videosPruned, pruned);
      expect((await repo.listAll()).single.bookUid, 'video/keep');
      expect((await db.getCollectionItems(id)).single.entryKey, 'video/keep');
    }
  });

  test('删掉视频文件后重扫：回收该行与挂在其上的刮削资料', () async {
    final String keep = p.join(libraryRoot.path, 'keep.mkv');
    final String drop = p.join(libraryRoot.path, 'drop.mkv');
    File(keep).writeAsStringSync('x');
    File(drop).writeAsStringSync('x');

    final ScanSummary first = await scan();
    expect(first.videosAdded, 2);
    expect(first.videosPruned, 0);

    final VideoBookRepository repo = VideoBookRepository(db);
    final String dropUid = (await repo.findByVideoPath(drop))!.bookUid;
    await db.upsertVideoScrapeMeta(
      VideoScrapeMetaCompanion.insert(
        bookUid: dropUid,
        source: 'tmdb',
        subjectId: '1',
        title: 'dropped',
        scrapedAt: DateTime.now(),
      ),
    );

    File(drop).deleteSync(); // 用户手动删掉视频文件

    final ScanSummary second = await scan();

    expect(second.videosPruned, 1);
    expect(await db.getVideoBookByBookUid(dropUid), isNull);
    expect(await db.getVideoScrapeMeta(dropUid), isNull);
    expect(await repo.findByVideoPath(keep), isNotNull);
  });

  test('pruneMissing: false 时只导入不清理', () async {
    final String drop = p.join(libraryRoot.path, 'drop.mkv');
    File(drop).writeAsStringSync('x');
    await scan();
    File(drop).deleteSync();

    final ScanSummary second = await scan(prune: false);

    expect(second.videosPruned, 0);
    expect(await VideoBookRepository(db).listAll(), hasLength(1));
  });

  test('整库改名 / 搬家：扫描认出搬家，旧行改指新路径（进度与刮削身份保留），不删不重导（BUG-5653）', () async {
    // 与 app 共用引擎扫描器（E1），扫描的视频落库经入库单一入口（E4）：内容指纹认出
    // 「同一个文件换了路径」，旧行原地改指（bookUid 不变），不会出现「旧行全失效 + 新行
    // 等量入库」——那正是对账护栏要防的形态。
    final Directory a = Directory(p.join(libraryRoot.path, 'A'))..createSync();
    for (int i = 0; i < 20; i++) {
      File(p.join(a.path, 'ep$i.mkv')).writeAsStringSync('episode $i');
    }
    final ScanSummary first = await scan();
    expect(first.videosAdded, 20);
    final VideoBookRepository repo = VideoBookRepository(db);
    final String uid0 = (await repo.findByVideoPath(
      p.join(a.path, 'ep0.mkv'),
    ))!.bookUid;
    a.renameSync(p.join(libraryRoot.path, 'B'));

    final ScanSummary second = await scan();

    expect(second.videosAdded, 0);
    expect(second.videosPruned, 0);
    final List<VideoBookRow> rows = await repo.listAll();
    expect(rows, hasLength(20));
    for (final VideoBookRow row in rows) {
      expect(
        p.split(rootRegistry.localPathOrEmpty(row.videoPath)),
        contains('B'),
        reason: rootRegistry.resolveNullable(row.videoPath),
      );
    }
    expect(
      (await repo.findByVideoPath(
        p.join(libraryRoot.path, 'B', 'ep0.mkv'),
      ))?.bookUid,
      uid0,
    );
  });

  test('旧文件整批失效、同轮又进来一批新文件：新行不稀释护栏，旧行保留', () async {
    final Directory a = Directory(p.join(libraryRoot.path, 'A'))..createSync();
    for (int i = 0; i < 20; i++) {
      File(p.join(a.path, 'old$i.mkv')).writeAsStringSync('old $i');
    }
    await scan();
    a.deleteSync(recursive: true);
    final Directory b = Directory(p.join(libraryRoot.path, 'B'))..createSync();
    for (int i = 0; i < 20; i++) {
      File(p.join(b.path, 'new$i.mkv')).writeAsStringSync('new $i');
    }

    final ScanSummary second = await scan();

    // 旧 20 行全失效、新 20 行入库：若把新行算进分母，20/40 刚好不越过 0.5，
    // 旧行会被整批删掉。只按导入前的基线算，20/20 被护栏拦下。
    expect(second.videosAdded, 20);
    expect(second.videosPruned, 0);
    expect(second.pruneSkipped, 1);
    expect(second.pruneNotes.single, contains('exceeds threshold'));
    expect(await VideoBookRepository(db).listAll(), hasLength(40));
  });

  test('库根下的视频全删光（空挂载点形态）→ 不清理并留 note', () async {
    final String only = p.join(libraryRoot.path, 'only.mkv');
    File(only).writeAsStringSync('x');
    await scan();
    File(only).deleteSync();

    final ScanSummary second = await scan();

    expect(second.videosPruned, 0);
    expect(second.pruneNotes.single, contains('no video files'));
    expect(await VideoBookRepository(db).listAll(), hasLength(1));
  });

  test('重扫同一根不产生重复行（去重仍生效）', () async {
    File(p.join(libraryRoot.path, 'a.mkv')).writeAsStringSync('x');

    final ScanSummary first = await scan();
    final ScanSummary second = await scan();

    expect(first.videosAdded, 1);
    expect(second.videosAdded, 0);
    expect(second.videosSkipped, 1);
    expect(await VideoBookRepository(db).listAll(), hasLength(1));
  });

  test('整批换成内容不同的新文件（认不出搬家）：本轮新入库的行不稀释护栏，旧行全部保留', () async {
    // 对账只在「本轮导入前就在库里的行」上算比例（扫描器把导入前基线传给对账）。没有
    // 基线时旧行 20 / 全部 40 = 0.5，刚好不越过阈值，会被整批删掉。
    final Directory a = Directory(p.join(libraryRoot.path, 'A'))..createSync();
    for (int i = 0; i < 20; i++) {
      File(p.join(a.path, 'old$i.mkv')).writeAsStringSync('old episode $i');
    }
    expect((await scan()).videosAdded, 20);
    final List<String> oldPaths = <String>[
      for (final VideoBookRow row in await VideoBookRepository(db).listAll())
        rootRegistry.localPathOrEmpty(row.videoPath),
    ];
    a.deleteSync(recursive: true);
    final Directory b = Directory(p.join(libraryRoot.path, 'B'))..createSync();
    for (int i = 0; i < 20; i++) {
      File(
        p.join(b.path, 'new$i.mkv'),
      ).writeAsStringSync('a re-encoded release, a different file, number $i');
    }

    final ScanSummary second = await scan();

    expect(second.videosAdded, 20);
    expect(second.videosPruned, 0);
    expect(second.pruneSkipped, 1);
    expect(second.pruneNotes.single, contains('exceeds threshold'));
    final Set<String> kept = <String>{
      for (final VideoBookRow row in await VideoBookRepository(db).listAll())
        rootRegistry.localPathOrEmpty(row.videoPath),
    };
    expect(kept, containsAll(oldPaths));
    expect(kept, hasLength(40));
  });
}
