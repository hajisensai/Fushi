// BUG-6277：一个目录里放着同一系列的多部剧场版（`[Fabre-RAW] Doraemon Movie 01 (1980)
// [1080p].mkv` … `Movie 30 (2010)`），入库被并成一部剧的分集、刮削认成 TV 本体、
// `Movie NN` 成了第 NN 集。「电影提示下的序号不是集号」只在解析层判一次。
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/tracking/media_tracking_repository.dart'
    show videoEpisodeNumberForTracking;
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_engine/media/video/video_folder_group_coordinator.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const List<(int, int)> _movies = <(int, int)>[
  (1, 1980),
  (2, 1981),
  (3, 1982),
  (9, 1988),
  (10, 1989),
  (25, 2004),
  (30, 2010),
];

String _movieName((int, int) m) =>
    '[Fabre-RAW] Doraemon Movie ${m.$1.toString().padLeft(2, '0')} '
    '(${m.$2}) [1080p].mkv';

void main() {
  test('解析：电影提示下的序号进 movieOrdinal，不是集号', () {
    final VideoNameInfo info = parseVideoFilename(_movieName((1, 1980)));
    expect(info.isMovieHint, isTrue);
    expect(info.episode, isNull);
    expect(info.movieOrdinal, 1);
    expect(info.year, 1980);
    expect(info.series, 'Doraemon');
    expect(videoGroupingSeries(info), 'Doraemon (1980)');
    // 显式指令照旧优先。
    expect(parseVideoFilename('Doraemon Movie 01 {[e=3]}.mkv').episode, 3);
    // 普通剧集文件不受影响。
    final VideoNameInfo tv = parseVideoFilename('[Grp] Show - 05 [1080p].mkv');
    expect(
      (tv.episode, tv.isMovieHint, videoGroupingSeries(tv)),
      (5, false, 'Show'),
    );
  });

  test('进度追踪：剧场版标题不按第 N 集上报', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    for (final (String uid, String title) v in <(String, String)>[
      ('video/m', '[Fabre-RAW] Doraemon Movie 25 (2004) [1080p]'),
      ('video/e', '[Grp] Doraemon - 25 [1080p]'),
    ]) {
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value<String>(v.$1),
          title: Value<String>(v.$2),
          videoPath: Value<StoredPath?>(
            rootRegistry.toStored('/v/${v.$2}.mkv'),
          ),
        ),
      );
    }
    expect(
      videoEpisodeNumberForTracking(
        (await db.getVideoBookByBookUid('video/m'))!,
      ),
      isNull,
    );
    expect(
      videoEpisodeNumberForTracking(
        (await db.getVideoBookByBookUid('video/e'))!,
      ),
      25,
    );
  });

  test('归组：同目录 N 部剧场版是 N 个单片，不是一部剧；混放的剧集照旧成组', () {
    const String dir = r'W:\映画ドラえもん のび太の日本誕生';
    final List<String> paths = <String>[
      for (final (int, int) m in _movies) '$dir\\${_movieName(m)}',
      for (int i = 1; i <= 3; i++) '$dir\\[Grp] Doraemon - 0$i [1080p].mkv',
    ];
    final List<VideoGroup> groups = groupVideosIntoPlaylists(paths);
    final List<VideoGroup> movies = groups
        .where((VideoGroup g) => g.series != 'Doraemon')
        .toList();
    expect(movies, hasLength(_movies.length));
    expect(movies.every((VideoGroup g) => !g.isPlaylist), isTrue);
    expect(movies.map((VideoGroup g) => g.series).toSet(), <String>{
      for (final (int, int) m in _movies) 'Doraemon (${m.$2})',
    });
    final VideoGroup tv = groups.singleWhere(
      (VideoGroup g) => g.series == 'Doraemon',
    );
    expect(tv.episodes.map((VideoEpisode e) => e.episode), <int>[1, 2, 3]);
    // 显示集号：剧场版没有集号（兄弟差分也不把剧场版序号读回集号）。
    expect(
      parsedEpisodeNumbersOf(<String>[
        for (final (int, int) m in _movies) '$dir\\${_movieName(m)}',
      ]),
      everyElement(isNull),
    );
  });

  group('入库与刮削计划', () {
    late FushiDatabase db;
    late Directory temp;

    setUp(() async {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      temp = await Directory.systemTemp.createTemp('fushi-movie-series-');
    });

    tearDown(() async {
      await db.close();
      try {
        await temp.delete(recursive: true);
      } on FileSystemException {
        // Windows 上偶发句柄占用；临时目录留给系统清。
      }
    });

    Future<(int, List<String>)> seed() async {
      final int sourceId = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'w',
          mediaKind: 'video',
          rootPath: temp.path,
          createdAt: 1,
        ),
      );
      final List<String> paths = <String>[];
      for (final (int, int) m in _movies) {
        final String path = p.join(
          temp.path,
          '映画ドラえもん のび太の日本誕生',
          _movieName(m),
        );
        paths.add(path);
        await db.upsertVideoBook(
          VideoBooksCompanion(
            bookUid: Value<String>('video/m${m.$1}'),
            title: Value<String>(p.basenameWithoutExtension(path)),
            videoPath: Value<StoredPath?>(rootRegistry.toStored(path)),
            sourceId: Value<int?>(sourceId),
          ),
        );
      }
      return (sourceId, paths);
    }

    test('文件夹归组不为剧场版建合集；刮削计划一部电影一个作品', () async {
      final (int sourceId, List<String> paths) = await seed();
      final VideoFolderGroupSummary summary = await VideoFolderGroupCoordinator(
        database: db,
        repository: VideoBookRepository(db),
      ).groupPaths(videoPaths: paths, sourceId: sourceId);
      expect(summary.createdCollectionIds, isEmpty);

      final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;
      final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
        db,
      ).plan(source);
      expect(works, hasLength(_movies.length));
      expect(works.every((VideoSourceScrapeWork w) => !w.isEpisodic), isTrue);
    });

    test('存量：修前被并成一个合集的剧场版，刮削计划照样拆成一部一个作品', () async {
      final (int sourceId, List<String> _) = await seed();
      final int collection = await db.createMediaCollection(
        'Doraemon',
        collectionType: 'playlist',
      );
      for (final (int, int) m in _movies) {
        await db.addToCollection(collection, MediaKind.video, 'video/m${m.$1}');
      }
      final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;
      final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
        db,
      ).plan(source);
      expect(works, hasLength(_movies.length));
      expect(
        works.every((VideoSourceScrapeWork w) => w.members.length == 1),
        isTrue,
      );
    });
  });
}
