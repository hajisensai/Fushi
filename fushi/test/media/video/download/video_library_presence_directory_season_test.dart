import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/download/video_library_presence.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:test/test.dart';

/// BUG-6818：季号只写在目录上的本地文件，不能被当成第 1 季的集去比对新发布。
void main() {
  late FushiDatabase database;

  setUp(() {
    database = FushiDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() => database.close());

  /// 按 [files]（相对来源根的路径）建库并落一份 [seasons]（季 → 集数）的资料，绑定由
  /// 真实的作品库规则算出。
  Future<VideoLibraryPresence> presenceOf(
    List<String> files,
    Map<int, int> seasons, {
    Map<String, (int, int)> overrides = const <String, (int, int)>{},
  }) async {
    final int sourceId = await database.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Videos',
        mediaKind: 'video',
        rootPath: '/v',
        createdAt: 1,
      ),
    );
    final int collectionId = await database.createMediaCollection(
      'Show',
      collectionType: 'playlist',
    );
    for (final String file in files) {
      await database.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value<String>(file),
          title: Value<String>(file),
          videoPath: Value<StoredPath?>(rootRegistry.toStored('/v/$file')),
          sourceId: Value<int?>(sourceId),
        ),
      );
      await database.addToCollection(collectionId, MediaKind.video, file);
    }
    await VideoMetadataDatabaseStore(database).apply(
      (await VideoSourceWorkPlanner(
        database,
      ).plan((await database.getMediaSourceById(sourceId))!)).single,
      VideoMetadataWork(
        provider: VideoMetadataProviderKind.tmdb,
        kind: VideoMetadataMediaKind.tv,
        title: 'Show',
        ids: const <VideoMetadataId>[
          VideoMetadataId(type: 'tmdb', value: '7', isDefault: true),
        ],
        seasons: <VideoMetadataSeason>[
          for (final MapEntry<int, int> season in seasons.entries)
            VideoMetadataSeason(
              seasonNumber: season.key,
              title: 'Season ${season.key}',
              episodes: <VideoMetadataEpisode>[
                for (int e = 1; e <= season.value; e++)
                  VideoMetadataEpisode(
                    seasonNumber: season.key,
                    episodeNumber: e,
                    title: 'Episode $e',
                  ),
              ],
            ),
        ],
      ),
      episodeOverrides: overrides,
    );
    return resolveVideoLibraryPresence(
      database,
      metadataProvider: 'tmdb',
      externalId: '7',
      mediaKind: VideoMetadataMediaKind.tv,
    );
  }

  String name(int episode) =>
      '[Sub] Show - ${episode.toString().padLeft(2, '0')}.mkv';

  // 第 2 季的目录写法：`Show 2/` 的裸数字、译名目录都要靠刮削的绑定才认得出是第 2 季。
  for (final String season2 in <String>[
    'Show/Season 2',
    'Show Season 2',
    'Show 2',
    '剧名 第2季',
    '剧名 2',
    'Show/Season 2/[1080p]',
  ]) {
    test('第 1 季只有 1..3、$season2/ 有 1..12：新发布的 S01E04 不算已有', () async {
      final VideoLibraryPresence presence = await presenceOf(
        <String>[
          for (int e = 1; e <= 3; e++) 'Show/${name(e)}',
          for (int e = 1; e <= 12; e++) '$season2/${name(e)}',
        ],
        <int, int>{1: 12, 2: 12},
        overrides: <String, (int, int)>{
          for (int e = 1; e <= 12; e++) '$season2/${name(e)}': (2, e),
        },
      );
      expect(presence.highestEpisodeOf(1), 3);
      expect(presence.highestEpisodeOf(2), 12);
      final String? key = presence.episodeNumbering.canonicalKeyOf(1, 4);
      expect(key, 'S01E04');
      expect(presence.managedEpisodeKeys, isNot(contains(key)));
    });
  }

  for (final (String folder, String key) in <(String, String)>[
    ('Show/Season 2', 'S02E05'),
    ('2024年第2季/Show', 'S01E05'),
    ('Part 2/Show', 'S01E05'),
    ('2024 Season 2/Show', 'S01E05'),
  ]) {
    test('没绑上分集的文件按作品自己的目录季号算：$folder → $key', () async {
      final VideoLibraryPresence presence = await presenceOf(
        <String>['Show/${name(1)}', '$folder/${name(5)}'],
        <int, int>{1: 3},
      );
      expect(presence.managedEpisodeKeys, <String>{'S01E01', key});
    });
  }
}
