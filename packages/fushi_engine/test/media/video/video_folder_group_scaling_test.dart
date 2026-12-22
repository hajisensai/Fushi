// 视频归组的复杂度：成员文件名一次归组只解析一次、批量跨边界，查询条数不随散片数增长。
import 'package:drift/drift.dart' show ApplyInterceptor, Batch, Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/scraper/filename_parser.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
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
}
