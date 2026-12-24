import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/tracking/media_tracking_repository.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:test/test.dart';

/// 首页追踪快照的读库：视频行只来自 `VideoLibraryProjection`（不再每次整表读视频库），
/// 映射与合集成员各一条查询取齐——查询条数不随映射数、成员数增长；数据变了照常跟上。
final class _Reads extends QueryInterceptor {
  final List<String> statements = <String>[];

  int from(String table) =>
      statements.where((String s) => s.contains('FROM "$table"')).length;

  /// 整表读视频库的条数（按 uid 重读几行的不算）。
  int get wholeVideoLibrary => statements
      .where(
        (String s) =>
            s.contains('FROM "video_book_entries"') && !s.contains('WHERE'),
      )
      .length;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    statements.add(statement);
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  late _Reads reads;
  late FushiDatabase db;
  late MediaTrackingRepository repository;

  setUp(() {
    reads = _Reads();
    db = FushiDatabase.forTesting(NativeDatabase.memory().interceptWith(reads));
    repository = MediaTrackingRepository(db);
  });
  tearDown(() => db.close());

  Future<void> video(String uid, String path) => db.upsertVideoBook(
    VideoBooksCompanion.insert(
      bookUid: uid,
      title: uid,
      videoPath: rootRegistry.toStored(path),
    ),
  );

  Future<int> playlist(String name, Map<String, String> videos) async {
    final int id = await db.createMediaCollection(
      name,
      collectionType: 'playlist',
    );
    for (final MapEntry<String, String> v in videos.entries) {
      await video(v.key, v.value);
      await db.addToCollection(id, MediaKind.video, v.key);
    }
    return id;
  }

  Future<int> link(TrackingMediaType type, String key) async {
    await repository.saveMapping(
      mediaType: type,
      mediaKey: key,
      mediaTitle: key,
      kind: TrackingKind.anime,
      subjectId: 1,
      subjectName: 's',
      progressMode: TrackingProgressMode.episode,
      progressOffset: 1,
    );
    return (await repository.findMapping(mediaType: type, mediaKey: key))!.id;
  }

  Map<String, String> seasons(String tag, int n) => <String, String>{
    for (int s = 1; s <= n; s++) '$tag$s': 'D:/v/$tag S0${s}E01.mkv',
  };

  test('不能发送的关联：多季合集、媒体服务器的视频 / 合集；其余不算', () async {
    final int multi = await playlist('multi', seasons('m', 2));
    final int single = await playlist('single', seasons('s', 1));
    final int server = await playlist('server', <String, String>{
      'item1': 'media-server://item1/Show - S01E01',
      'item2': 'media-server://item2/Show - S02E01',
    });
    final int multiLink = await link(
      TrackingMediaType.videoCollection,
      '$multi',
    );
    await link(TrackingMediaType.videoCollection, '$single');
    final int serverLink = await link(
      TrackingMediaType.videoCollection,
      '$server',
    );
    final int serverVideo = await link(TrackingMediaType.video, 'item1');
    await link(TrackingMediaType.video, 'm1');
    await link(TrackingMediaType.video, 'gone');
    final ({Set<int> all, Set<int> mediaServer}) inert = await repository
        .inertMappingIds();
    expect(inert.mediaServer, <int>{serverLink, serverVideo});
    expect(inert.all, <int>{multiLink, serverLink, serverVideo});
    // 与逐个合集的判据一致。
    expect(await repository.isMultiSeasonVideoCollection(multi), isTrue);
    expect(await repository.isMultiSeasonVideoCollection(single), isFalse);
    expect(
      await repository.isMediaServerLibraryItem(
        TrackingMediaType.videoCollection,
        '$server',
      ),
      isTrue,
    );
  });

  test('查询条数不随关联数 / 成员数增长，视频库不整表读', () async {
    Future<int> cost() async {
      await repository.inertMappingIds(); // 投影就位。
      reads.statements.clear();
      await repository.inertMappingIds();
      await repository.listUnlinkedHistory();
      await repository.loadMediaServerLibraryCoverage();
      expect(reads.wholeVideoLibrary, 0);
      return reads.statements.length;
    }

    final int first = await playlist('first', seasons('a', 2));
    await link(TrackingMediaType.videoCollection, '$first');
    await playlist('srv', <String, String>{
      'srv1': 'media-server://srv1/Show - S01E01',
    });
    final int few = await cost();
    for (int i = 0; i < 8; i++) {
      final int id = await playlist('c$i', seasons('c$i-', 5));
      await link(TrackingMediaType.videoCollection, '$id');
      await video('lone$i', 'D:/v/lone$i.mkv');
      await link(TrackingMediaType.video, 'lone$i');
    }
    expect(await cost(), few);
  });

  test('视频、合集成员、手动分栏变了，下一次就按新的算', () async {
    final int id = await playlist('show', seasons('x', 1));
    final int mapping = await link(TrackingMediaType.videoCollection, '$id');
    Future<Set<int>> inert() async => (await repository.inertMappingIds()).all;
    expect(await inert(), isEmpty);

    await video('x2', 'D:/v/x S02E01.mkv');
    await db.addToCollection(id, MediaKind.video, 'x2');
    expect(await inert(), <int>{mapping}, reason: '合集里多了第二季');

    await db.removeFromCollection(id, MediaKind.video, 'x2');
    expect(await inert(), isEmpty, reason: '第二季移出合集');

    // 不发表更新的写入也要跟上（投影按逐行日志对齐）。
    await db.customStatement(
      "UPDATE video_books SET video_path = 'media-server://x1/x' "
      "WHERE book_uid = 'x1'",
    );
    final ({Set<int> all, Set<int> mediaServer}) after = await repository
        .inertMappingIds();
    expect(after.mediaServer, <int>{mapping});
  });

  test('看完的合集进未关联清单并标出多季；补看状态即时反映', () async {
    final int id = await playlist('show', seasons('y', 2));
    expect(await repository.listUnlinkedHistory(), isEmpty);
    final VideoProgressStore progress = VideoProgressStore.of(db);
    await progress.markCompleted('y1', at: 1);
    final MediaTrackingUnlinkedItem item =
        (await repository.listUnlinkedHistory()).single;
    expect(item.mediaType, TrackingMediaType.videoCollection);
    expect(item.mediaKey, '$id');
    expect(item.multiSeason, isTrue);
    await progress.mergeCompleted('y1', completedAt: null, stampAt: 1 << 40);
    expect(await repository.listUnlinkedHistory(), isEmpty);
  });
}
