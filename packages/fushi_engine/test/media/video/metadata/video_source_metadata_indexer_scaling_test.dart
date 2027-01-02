// #5558 第二步 ②：视频本地索引未变化早退（零表查询、零文件名解析）与规划/计算后台化验证。
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor, Batch, Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/metadata/video_source_metadata_indexer.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/media/video/scraper/filename_parser.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../../support/query_counter.dart';

Future<({int sourceId, List<int> collectionIds})> _seedVideoSource(
  FushiDatabase db,
  Directory root, {
  required int shows,
  required int episodesPerShow,
}) async {
  final int sourceId = await db.insertMediaSource(
    MediaSourcesCompanion.insert(
      label: 'Video Source',
      mediaKind: 'video',
      rootPath: root.path,
      createdAt: 1,
    ),
  );
  final List<int> collectionIds = <int>[];
  for (int s = 0; s < shows; s++) {
    final String showName = 'Show ${(s + 1).toString().padLeft(3, '0')}';
    final int cid = await db.createMediaCollection(
      showName,
      collectionType: 'playlist',
    );
    collectionIds.add(cid);
    final Directory showDir = Directory(p.join(root.path, showName))
      ..createSync(recursive: true);
    await db.batch((Batch b) {
      for (int e = 1; e <= episodesPerShow; e++) {
        final String ep = e.toString().padLeft(2, '0');
        final String path = p.join(
          showDir.path,
          '[Sub] $showName - S01E$ep.mkv',
        );
        File(path).writeAsBytesSync(const <int>[0]);
        final String uid = 'v-$s-$e';
        b.insert(
          db.videoBooks,
          VideoBooksCompanion.insert(
            bookUid: uid,
            title: '$showName - S01E$ep',
            videoPath: rootRegistry.toStored(path),
            sourceId: Value<int?>(sourceId),
          ),
        );
        b.insert(
          db.mediaCollectionItems,
          MediaCollectionItemsCompanion.insert(
            collectionId: cid,
            mediaType: MediaKind.video.dbValue,
            entryKey: uid,
            sortIndex: Value<int>(e),
          ),
        );
      }
    });
  }
  return (sourceId: sourceId, collectionIds: collectionIds);
}

void main() {
  test('小库规划：VideoSourceWorkPlanner 批量跨 FFI，不做逐文件单次解析', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    final Directory root = await Directory.systemTemp.createTemp(
      'video_planner_batch_',
    );
    addTearDown(() async {
      await db.close();
      if (root.existsSync()) await root.delete(recursive: true);
    });
    final ({int sourceId, List<int> collectionIds}) seeded =
        await _seedVideoSource(db, root, shows: 4, episodesPerShow: 5);
    final SourceLibraryRow source = (await db.getMediaSourceById(
      seeded.sourceId,
    ))!;

    final int batchesBefore = FilenameParser.debugParseBatches;
    final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
      db,
    ).plan(source);
    expect(works, hasLength(4));
    expect(
      FilenameParser.debugParseBatches - batchesBefore,
      lessThanOrEqualTo(3),
      reason: '20 个视频成员应整批跨 FFI，不得逐个调用 parseVideoFilename',
    );
  });

  test('大库规划与建档：重解析挪至后台 isolate，主 isolate 零文件名规则跨边界', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    final Directory root = await Directory.systemTemp.createTemp(
      'video_indexer_bg_',
    );
    addTearDown(() async {
      await db.close();
      if (root.existsSync()) await root.delete(recursive: true);
    });
    final ({int sourceId, List<int> collectionIds}) seeded =
        await _seedVideoSource(db, root, shows: 40, episodesPerShow: 6);
    final SourceLibraryRow source = (await db.getMediaSourceById(
      seeded.sourceId,
    ))!;

    final int planBatchesBefore = FilenameParser.debugParseBatches;
    final List<VideoSourceScrapeWork> planned = await VideoSourceWorkPlanner(
      db,
    ).plan(source);
    expect(planned, hasLength(40));
    expect(
      FilenameParser.debugParseBatches - planBatchesBefore,
      0,
      reason: '240 个视频的规划解析应在后台 isolate 执行，不阻塞主 isolate',
    );

    final int indexBatchesBefore = FilenameParser.debugParseBatches;
    expect(await VideoSourceMetadataIndexer(db).index(source), isTrue);
    expect(
      FilenameParser.debugParseBatches - indexBatchesBefore,
      0,
      reason: '首轮建档的规划与占位分集解析应在后台 isolate 执行',
    );
    expect(await db.getAllVideoMetadataWorks(), hasLength(40));
  });

  test('视频资料未变时跳过重算，NFO 修改、库内变更或外部连接写入后立即失效', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'video_indexer_skip_',
    );
    final File dbFile = File(p.join(root.path, 'test.sqlite'));
    final QueryCounter counter = QueryCounter();
    final FushiDatabase db = FushiDatabase.forTesting(
      NativeDatabase(dbFile).interceptWith(counter),
    );
    addTearDown(() async {
      await db.close();
      if (root.existsSync()) await root.delete(recursive: true);
    });
    final ({int sourceId, List<int> collectionIds}) seeded =
        await _seedVideoSource(db, root, shows: 10, episodesPerShow: 4);
    final SourceLibraryRow source = (await db.getMediaSourceById(
      seeded.sourceId,
    ))!;
    final VideoSourceMetadataIndexer indexer = VideoSourceMetadataIndexer(db);

    // 1. 首轮建档（有写库）→ 第二轮收敛确认无变化 → 第三轮命中稳态跳过。
    expect(await indexer.index(source), isTrue);
    expect(await indexer.index(source), isFalse);

    counter.reset();
    final int batchesBefore = FilenameParser.debugParseBatches;
    expect(await indexer.index(source), isFalse);
    expect(counter.writes, isEmpty);
    expect(
      counter.selectsMatching('FROM "video_book_entries"'),
      0,
      reason: '库表未变时不得重复整表读取视频与合集做规划',
    );
    expect(
      counter.roundTrips,
      lessThanOrEqualTo(1),
      reason: '稳态未变只需 PRAGMA data_version 核对外部写入',
    );
    expect(FilenameParser.debugParseBatches - batchesBefore, 0);

    // 2. 磁盘上新增外部 NFO（库表未变）：必须检出并写入新标题。
    final int firstCollection = seeded.collectionIds.first;
    final VideoMetadataWorkRow beforeNfo = (await db
        .getVideoMetadataWorkByCollection(firstCollection))!;
    await db.setVideoMetadataWorkUpdatedAt(beforeNfo.id, 1);
    expect(await indexer.index(source), isFalse); // 更新 updatedAt 后重新收敛

    final File tvshowNfo = File(p.join(root.path, 'Show 001', 'tvshow.nfo'));
    await tvshowNfo.writeAsString(
      '<tvshow><title>Edited NFO Title</title></tvshow>',
    );
    expect(await indexer.index(source), isTrue);
    expect(
      (await db.getVideoMetadataWorkByCollection(firstCollection))!.title,
      'Edited NFO Title',
    );

    // 3. 库内删除一条作品行（Drift tableUpdates）：立即失效并补回。
    await indexer.index(source); // 收敛
    await (db.delete(
      db.videoMetadataWorks,
    )..where((t) => t.collectionId.equals(seeded.collectionIds.last))).go();
    expect(await indexer.index(source), isTrue);
    expect(
      await db.getVideoMetadataWorkByCollection(seeded.collectionIds.last),
      isNotNull,
    );

    // 4. 外部连接直接修改同一份 SQLite 文件（不触发本连接 tableUpdates，但推进 data_version）。
    expect(await indexer.index(source), isFalse); // 收敛
    final FushiDatabase other = FushiDatabase.forTesting(
      NativeDatabase(dbFile),
    );
    try {
      await (other.delete(
        other.videoMetadataWorks,
      )..where((t) => t.collectionId.equals(seeded.collectionIds[1]))).go();
    } finally {
      await other.close();
    }
    expect(await indexer.index(source), isTrue);
    expect(
      await db.getVideoMetadataWorkByCollection(seeded.collectionIds[1]),
      isNotNull,
    );
  });

  test('透传 scannedNfoPaths：无 NFO 时零磁盘探测，有新 NFO 时立即识别写入', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'video_indexer_scanned_nfo_',
    );
    final QueryCounter counter = QueryCounter();
    final FushiDatabase db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
    addTearDown(() async {
      await db.close();
      if (root.existsSync()) await root.delete(recursive: true);
    });
    final ({int sourceId, List<int> collectionIds}) seeded =
        await _seedVideoSource(db, root, shows: 5, episodesPerShow: 4);
    final SourceLibraryRow source = (await db.getMediaSourceById(
      seeded.sourceId,
    ))!;
    final VideoSourceMetadataIndexer indexer = VideoSourceMetadataIndexer(db);

    expect(
      await indexer.index(source, scannedNfoPaths: const <String>[]),
      isTrue,
    );
    expect(
      await indexer.index(source, scannedNfoPaths: const <String>[]),
      isFalse,
    );

    counter.reset();
    expect(
      await indexer.index(source, scannedNfoPaths: const <String>[]),
      isFalse,
    );
    expect(counter.roundTrips, lessThanOrEqualTo(1));

    // 传入扫描发现的 NFO 路径：即使库表无变动也要读入并更新作品标题。
    final int firstCollection = seeded.collectionIds.first;
    final VideoMetadataWorkRow before = (await db
        .getVideoMetadataWorkByCollection(firstCollection))!;
    await db.setVideoMetadataWorkUpdatedAt(before.id, 1);
    expect(
      await indexer.index(source, scannedNfoPaths: const <String>[]),
      isFalse,
    );

    final File tvshowNfo = File(p.join(root.path, 'Show 001', 'tvshow.nfo'));
    await tvshowNfo.writeAsString(
      '<tvshow><title>Scanned NFO Title</title></tvshow>',
    );
    expect(
      await indexer.index(source, scannedNfoPaths: <String>[tvshowNfo.path]),
      isTrue,
    );
    expect(
      (await db.getVideoMetadataWorkByCollection(firstCollection))!.title,
      'Scanned NFO Title',
    );
  });

  test('扫描清单列完之后才落盘的 NFO：首次建档照样读到，不被占位资料永久盖住', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'video_indexer_late_nfo_',
    );
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() async {
      await db.close();
      if (root.existsSync()) await root.delete(recursive: true);
    });
    final ({int sourceId, List<int> collectionIds}) seeded =
        await _seedVideoSource(db, root, shows: 3, episodesPerShow: 2);
    final SourceLibraryRow source = (await db.getMediaSourceById(
      seeded.sourceId,
    ))!;
    final VideoSourceMetadataIndexer indexer = VideoSourceMetadataIndexer(db);
    Future<void> writeNfo(int show) => File(
      p.join(root.path, 'Show 00$show', 'tvshow.nfo'),
    ).writeAsString('<tvshow><title>NFO $show</title></tvshow>');
    Future<String> title(int show) async =>
        (await db.getVideoMetadataWorkByCollection(
          seeded.collectionIds[show - 1],
        ))!.title;

    // 清单是空的，索引时盘上已经有了。
    await writeNfo(1);
    expect(
      await indexer.index(source, scannedNfoPaths: const <String>[]),
      isTrue,
    );
    expect(await title(1), 'NFO 1');
    expect(await title(2), 'Show 002');

    // 已建档与新作品混在一块、清单里只有别的作品的 NFO：新作品仍现探磁盘。
    await (db.delete(
      db.videoMetadataWorks,
    )..where((t) => t.collectionId.equals(seeded.collectionIds[2]))).go();
    await writeNfo(3);
    expect(
      await indexer.index(
        source,
        scannedNfoPaths: <String>[p.join(root.path, 'Show 001', 'tvshow.nfo')],
      ),
      isTrue,
    );
    expect(await title(3), 'NFO 3');
    expect(await title(1), 'NFO 1');
  });
}
