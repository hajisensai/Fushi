// 视频归组的复杂度：成员文件名一次归组只解析一次、批量跨边界，查询条数不随散片数增长。
import 'package:drift/drift.dart' show ApplyInterceptor, Batch, Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/scraper/filename_parser.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_engine/media/video/video_folder_group_coordinator.dart';
import 'package:test/test.dart';

import '../../support/query_counter.dart';

/// 不含数字的片名：两位字母编号，各自成一个系列。
String _word(int i) =>
    'Q${String.fromCharCodes(<int>[97 + i ~/ 26, 97 + i % 26])}lm';

void main() {
  const int playlists = 20;
  const int episodes = 12;
  const int members = playlists * episodes;

  Future<({int batches, int names, int selects, int bookReads})> regroup(
    int loose,
  ) async {
    final QueryCounter counter = QueryCounter();
    final FushiDatabase db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
    try {
      final List<String> movies = <String>[
        for (int i = 0; i < loose; i++) '/m/${_word(i)} (2019) [1080p].mkv',
      ];
      int n = 0;
      Future<void> addRows(List<String> paths, {int? collectionId}) =>
          db.batch((Batch b) {
            for (final String path in paths) {
              final String uid = 'v${n++}';
              b.insert(
                db.videoBooks,
                VideoBooksCompanion.insert(
                  bookUid: uid,
                  title: path,
                  videoPath: rootRegistry.toStored(path),
                  importedAt: const Value<int?>(1),
                ),
              );
              if (collectionId == null) continue;
              b.insert(
                db.mediaCollectionItems,
                MediaCollectionItemsCompanion.insert(
                  collectionId: collectionId,
                  mediaType: MediaKind.video.dbValue,
                  entryKey: uid,
                  sortIndex: Value<int>(n),
                ),
              );
            }
          });
      await addRows(movies);
      for (int k = 0; k < playlists; k++) {
        await addRows(
          <String>[
            for (int e = 1; e <= episodes; e++)
              '/m/s$k/Series ${_word(600 + k)} - '
                  '${e.toString().padLeft(2, '0')}.mkv',
          ],
          collectionId: await db.createMediaCollection(
            'Series ${_word(600 + k)}',
            collectionType: 'playlist',
          ),
        );
      }
      Future<void> run() => VideoFolderGroupCoordinator(
        database: db,
        repository: VideoBookRepository(db),
      ).groupPaths(videoPaths: movies);
      await run();
      counter.reset();
      final int batches = FilenameParser.debugParseBatches;
      final int names = FilenameParser.debugParsedNames;
      await run();
      expect(counter.writes, isEmpty);
      return (
        batches: FilenameParser.debugParseBatches - batches,
        names: FilenameParser.debugParsedNames - names,
        selects: counter.selects.length,
        bookReads: counter.selectsMatching('FROM "video_book_entries"'),
      );
    } finally {
      await db.close();
    }
  }

  /// 首次归组 [shows] 个系列 / 目录的往返数据库次数。
  Future<int> firstGrouping(int shows, String groupingMode) async {
    final QueryCounter counter = QueryCounter();
    final FushiDatabase db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
    try {
      final List<String> paths = <String>[
        for (int s = 0; s < shows; s++)
          for (int e = 1; e <= 3; e++)
            '/m/Show ${_word(s)}/Show ${_word(s)} - 0$e.mkv',
        for (int s = 0; s < shows; s++)
          for (int e = 1; e <= 3; e++)
            '/m/flat ${_word(s)}/Flat ${_word(s)} - 0$e.mkv',
      ];
      await db.batch((Batch b) {
        for (final String path in paths) {
          b.insert(
            db.videoBooks,
            VideoBooksCompanion.insert(
              bookUid: path,
              title: path,
              videoPath: rootRegistry.toStored(path),
            ),
          );
        }
      });
      await db.getAllMediaCollections();
      counter.reset();
      final VideoFolderGroupSummary summary =
          await VideoFolderGroupCoordinator(
            database: db,
            repository: VideoBookRepository(db),
          ).groupPaths(
            videoPaths: paths,
            groupingMode: groupingMode,
            sourceRoot: '/m',
          );
      final int trips = counter.roundTrips;
      expect(summary.createdCollectionIds, hasLength(2 * shows));
      expect(await db.getAllCollectionItems(), hasLength(paths.length));
      return trips;
    } finally {
      await db.close();
    }
  }

  for (final String mode in <String>['series', 'folder']) {
    test('首次归组（$mode）：建合集、加成员、定顺序的往返次数与合集数无关', () async {
      expect(await firstGrouping(40, mode), await firstGrouping(4, mode));
    });
  }

  test('某个系列写不进去：前面的留着、抛出；修好后重跑补齐，不建重复合集', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final List<String> paths = <String>[
      for (int s = 0; s < 6; s++)
        for (int e = 1; e <= 3; e++) '/m/Show ${_word(s)} - 0$e.mkv',
    ];
    await db.batch((Batch b) {
      for (final String path in paths) {
        b.insert(
          db.videoBooks,
          VideoBooksCompanion.insert(
            bookUid: path,
            title: path,
            videoPath: rootRegistry.toStored(path),
          ),
        );
      }
    });
    Future<VideoFolderGroupSummary> run() => VideoFolderGroupCoordinator(
      database: db,
      repository: VideoBookRepository(db),
    ).groupPaths(videoPaths: paths);
    await db.customStatement(
      'CREATE TRIGGER broken BEFORE INSERT ON media_collections '
      "WHEN NEW.name = 'Show ${_word(3)}' "
      "BEGIN SELECT RAISE(ABORT, 'broken'); END",
    );
    await expectLater(run(), throwsA(anything));
    expect(
      (await db.getAllMediaCollections()).map((MediaCollectionRow c) => c.name),
      <String>[for (int s = 0; s < 3; s++) 'Show ${_word(s)}'],
    );
    await db.customStatement('DROP TRIGGER broken');
    expect((await run()).createdCollectionIds, hasLength(3));
    expect(
      (await db.getAllMediaCollections()).map((MediaCollectionRow c) => c.name),
      <String>[for (int s = 0; s < 6; s++) 'Show ${_word(s)}'],
    );
    expect(await db.getAllCollectionItems(), hasLength(paths.length));
  });

  test('散片翻倍只多解析散片自己；合集成员不随组数重复解析，视频表只读一次', () async {
    final result = await regroup(40);
    final doubled = await regroup(80);

    expect(result.selects, doubled.selects, reason: '查询条数与散片数无关');
    expect(result.bookReads, 1, reason: '没有回填就不整表读第二遍');
    expect(
      doubled.names - result.names,
      lessThan(40 * 6),
      reason: '多出来的 40 部散片各解析常数次，与 $members 个合集成员无关',
    );
    expect(result.names, lessThan(members + 40 * 6));
    expect(result.batches, lessThan(40 * 6), reason: '合集成员整批跨一次 FFI');
  });

  test('全部视频已在播放列表里时，重扫跳过 groupVideosIntoPlaylists（零解析）', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final List<String> paths = <String>[
      for (int s = 0; s < playlists; s++)
        for (int e = 1; e <= episodes; e++)
          '/m/s$s/Series ${_word(600 + s)} - '
              '${e.toString().padLeft(2, '0')}.mkv',
    ];
    await db.batch((Batch b) {
      for (final String path in paths) {
        b.insert(
          db.videoBooks,
          VideoBooksCompanion.insert(
            bookUid: path,
            title: path,
            videoPath: rootRegistry.toStored(path),
          ),
        );
      }
    });
    final VideoFolderGroupCoordinator coordinator = VideoFolderGroupCoordinator(
      database: db,
      repository: VideoBookRepository(db),
    );
    final VideoFolderGroupSummary first = await coordinator.groupPaths(
      videoPaths: paths,
    );
    expect(first.createdCollectionIds, hasLength(playlists));

    final int batchesBefore = FilenameParser.debugParseBatches;
    final int namesBefore = FilenameParser.debugParsedNames;
    final VideoFolderGroupSummary rescan = await coordinator.groupPaths(
      videoPaths: paths,
    );
    expect(rescan.createdCollectionIds, isEmpty);
    expect(rescan.updatedCollectionIds, isEmpty);
    expect(
      FilenameParser.debugParseBatches - batchesBefore,
      0,
      reason: '所有视频均已在播放列表中，重扫不得再调用文件名规则引擎',
    );
    expect(FilenameParser.debugParsedNames - namesBefore, 0);
  });

  test('增量重扫保留含散片目录的同目录兄弟差分（BUG-2369），并跳过其余已归组目录', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final List<String> otherPaths = <String>[
      for (int s = 0; s < 10; s++)
        for (int e = 1; e <= 12; e++)
          '/m/s$s/Series ${_word(500 + s)} - '
              '${e.toString().padLeft(2, '0')}.mkv',
    ];
    const List<String> initialUnpadded = <String>[
      '/m/Chuunibyou/Chuunibyou 10.mkv',
      '/m/Chuunibyou/Chuunibyou 11.mkv',
    ];
    await db.batch((Batch b) {
      for (final String path in <String>[...otherPaths, ...initialUnpadded]) {
        b.insert(
          db.videoBooks,
          VideoBooksCompanion.insert(
            bookUid: path,
            title: path,
            videoPath: rootRegistry.toStored(path),
          ),
        );
      }
    });
    final VideoFolderGroupCoordinator coordinator = VideoFolderGroupCoordinator(
      database: db,
      repository: VideoBookRepository(db),
    );
    await coordinator.groupPaths(
      videoPaths: <String>[...otherPaths, ...initialUnpadded],
    );
    final MediaCollectionRow chuuni = (await db.getAllMediaCollections())
        .singleWhere((MediaCollectionRow c) => c.name == 'Chuunibyou');

    // 新增单数字未补零分集：必须依靠同目录已有兄弟 10/11 差分定号，归入原合集并排首位。
    const String newEp = '/m/Chuunibyou/Chuunibyou 2.mkv';
    await db
        .into(db.videoBooks)
        .insert(
          VideoBooksCompanion.insert(
            bookUid: newEp,
            title: newEp,
            videoPath: rootRegistry.toStored(newEp),
          ),
        );

    final int batchesBefore = FilenameParser.debugParseBatches;
    final int namesBefore = FilenameParser.debugParsedNames;
    final VideoFolderGroupSummary incremental = await coordinator.groupPaths(
      videoPaths: <String>[...otherPaths, ...initialUnpadded, newEp],
      createdVideoPaths: const <String>[newEp],
    );
    expect(incremental.createdCollectionIds, isEmpty);
    expect(incremental.updatedCollectionIds, <int>[chuuni.id]);
    expect(
      (await db.getCollectionItems(
        chuuni.id,
      )).map((MediaCollectionItemRow row) => row.entryKey).toList(),
      <String>[
        '/m/Chuunibyou/Chuunibyou 10.mkv',
        '/m/Chuunibyou/Chuunibyou 11.mkv',
        '/m/Chuunibyou/Chuunibyou 2.mkv',
      ],
    );
    // 批量解析：groupVideosIntoPlaylists 只解析含散片目录（3 个文件 + 1 个公共前缀），
    // 加上 _PlaylistSeriesIndex 一次整批解析已有成员，不该出现逐文件 O(N) 跨边界。
    expect(
      FilenameParser.debugParseBatches - batchesBefore,
      lessThanOrEqualTo(5),
      reason: '增量重扫只对含散片目录与索引做批量 FFI，不得逐文件解析',
    );
    expect(
      FilenameParser.debugParsedNames - namesBefore,
      lessThan(otherPaths.length + 20),
      reason: '已归组的 10 个目录不得再进入 groupVideosIntoPlaylists',
    );
  });

  test('groupVideosIntoPlaylists 对多系列批量跨 FFI，不做逐文件重复解析', () {
    final List<String> paths = <String>[
      for (int s = 0; s < playlists; s++)
        for (int e = 1; e <= episodes; e++)
          '/m/s$s/Series ${_word(400 + s)} - '
              '${e.toString().padLeft(2, '0')}.mkv',
    ];
    final int batchesBefore = FilenameParser.debugParseBatches;
    final int namesBefore = FilenameParser.debugParsedNames;
    final List<VideoGroup> groups = groupVideosIntoPlaylists(paths);
    expect(groups, hasLength(playlists));
    expect(
      FilenameParser.debugParseBatches - batchesBefore,
      lessThanOrEqualTo(2),
      reason: '整批路径应在一次 FFI 批次内解析完毕，避免 O(N) 次跨边界',
    );
    expect(FilenameParser.debugParsedNames - namesBefore, paths.length);
  });
}
