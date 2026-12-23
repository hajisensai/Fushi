// 视频来源首扫按块落库：提交次数、视频行 / 作品 / 刮削投影的查询条数与文件数无关。
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/library_scan/library_scan_host.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/query_counter.dart';

class _Host implements LibraryScanHost {
  static final SourceScanLocks _locks = SourceScanLocks();
  @override
  LibraryHost get host => LibraryHost.app;
  @override
  bool get claimsUnsourcedRows => false;
  @override
  SourceScanActivityPort get activity => _locks;
  @override
  SourceTransportPort get transport => const LocalOnlySourceTransport();
  @override
  Future<void> beforeScan() async {}
  @override
  Future<String?> ensureSourceAccess(SourceLibraryRow source) async => null;
  @override
  String blockedMessage(SourceScanBlock block) => block.wireValue;
  @override
  DelegatedSourceScan? delegatedScanner(SourceLibraryKind kind) => null;
  @override
  PdfImportPort? get pdf => null;
  @override
  PureAudioHandoffPort? get pureAudio => null;
  @override
  Future<void> Function(int, String)? get applyDiscArtwork => null;
  @override
  void onVideoGrouped(List<int> collectionIds) {}
  @override
  String get preferredSubtitleLanguage => '';
  @override
  SourceMissingPrune get prune => const SourceMissingPrune();
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fushi-first-scan-');
    final Directory docs = Directory(p.join(temp.path, 'docs'))..createSync();
    enginePaths = FixedEnginePaths(documents: docs, support: docs, temp: docs);
  });
  tearDown(() async {
    enginePaths = const UninstalledEnginePaths();
    await temp.delete(recursive: true);
  });

  /// 首扫 [shows] 部各 12 集，返回各项计数。
  Future<({int commits, int books, int works, int projections, int writes})>
  firstScan(int shows) async {
    final QueryCounter counter = QueryCounter();
    final FushiDatabase db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
    try {
      final Directory root = Directory(p.join(temp.path, 'v$shows'));
      for (int s = 0; s < shows; s++) {
        final String show = 'Show Q${String.fromCharCode(97 + s)}x';
        for (int e = 1; e <= 12; e++) {
          File(
              p.join(
                root.path,
                show,
                '$show - ${e.toString().padLeft(2, '0')}.mkv',
              ),
            )
            ..createSync(recursive: true)
            ..writeAsStringSync('$show $e');
        }
      }
      final int id = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'v',
          mediaKind: 'video',
          rootPath: root.path,
          createdAt: 1,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(id))!;
      final SourceLibraryScanner scanner = SourceLibraryScanner(
        db,
        host: _Host(),
        transcribeAudiobook: null,
        requestVideoContentFullHash: () {},
      );
      counter.reset();
      expect((await scanner.scan(source)).error, isNull);
      final result = (
        commits: counter.commits,
        books: counter.selectsMatching('FROM "video_book'),
        works: counter.selectsMatching('FROM "video_metadata_'),
        projections: counter.selectsMatching('_scrape_meta"'),
        writes: counter.writes
            .where(
              (String s) =>
                  !s.contains('"media_collection') &&
                  !s.contains('"collection_member_tombstones"'),
            )
            .length,
      );

      final List<VideoBookRow> rows = await db.allVideoBooks();
      expect(rows, hasLength(shows * 12));
      expect(
        rows.map((VideoBookRow r) => r.videoGroupingMode).toSet(),
        <String>{'series'},
      );
      expect(rows.map((VideoBookRow r) => r.sourceId).toSet(), <int>{id});
      expect(await db.getAllVideoMetadataWorks(), hasLength(shows));
      expect(
        (await db.getAllVideoMetadataEpisodes())
            .map((VideoMetadataEpisodeRow e) => e.bookUid)
            .nonNulls
            .toSet(),
        rows.map((VideoBookRow r) => r.bookUid).toSet(),
      );
      expect(await db.getAllVideoScrapeMeta(), hasLength(shows * 12));
      expect(await db.getAllCollectionScrapeMeta(), hasLength(shows));
      return result;
    } finally {
      await db.close();
    }
  }

  test('提交与查询条数按块计，不随文件数涨', () async {
    final small = await firstScan(2);
    final large = await firstScan(12);
    expect(large.works, small.works);
    expect(large.projections, small.projections);
    // 入库满 1 秒也落一次库：机器忙时多出几块，仍远小于 144 个文件各来一次。
    expect(large.commits, lessThan(20));
    expect(large.books, lessThan(72));
    expect(large.writes, lessThan(40));
  });
}
