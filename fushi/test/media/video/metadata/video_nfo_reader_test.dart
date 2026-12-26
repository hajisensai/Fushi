import 'dart:io';

import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_nfo_reader.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'third-party tvshow and episode NFO become structured work data',
    () async {
      final Directory root = await Directory.systemTemp.createTemp('nfo-read-');
      addTearDown(() => root.delete(recursive: true));
      final Directory show = Directory(p.join(root.path, 'Show'))..createSync();
      final String episode = p.join(show.path, 'Show.S02E03.mkv');
      File(episode).writeAsBytesSync(<int>[0]);
      File(p.join(show.path, 'tvshow.nfo')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<tvshow>
  <title>系列标题</title><originaltitle>Original</originaltitle>
  <plot>作品简介 &amp; 详情</plot><year>2024</year><rating>8.6</rating>
  <runtime>24</runtime><mpaa>PG-13</mpaa>
  <uniqueid type="tmdb" default="true">123</uniqueid>
  <genre>Animation</genre><studio>Studio A</studio><country>JP</country>
  <actor><name>声优甲</name><role>角色乙</role><type>voice_actor</type></actor>
</tvshow>''');
      File(p.setExtension(episode, '.nfo')).writeAsStringSync('''
<episodedetails><title>第三集</title><season>2</season><episode>3</episode>
<plot>分集简介</plot><aired>2024-04-01</aired></episodedetails>''');

      final work = await const VideoNfoReader().readForPaths(
        directorySeasons: AssignedDirectorySeasons.none,
        sourceRoot: root.path,
        fallbackTitle: 'fallback',
        videoPaths: <String>[episode],
      );

      expect(work, isNotNull);
      expect(work!.title, '系列标题');
      expect(work.plot, '作品简介 & 详情');
      expect(work.ids.single.value, '123');
      expect(work.studios, <String>['Studio A']);
      expect(work.credits.single.person.name, '声优甲');
      expect(work.credits.single.character?.name, '角色乙');
      expect(work.seasons.single.seasonNumber, 2);
      expect(work.seasons.single.episodes.single.title, '第三集');
    },
  );

  test('分集 NFO 没写季号时取目录名上的季号（BUG-6808）', () async {
    final Directory root = Directory.systemTemp.createTempSync('nfo_dir_');
    addTearDown(() => root.deleteSync(recursive: true));
    final Directory season = Directory(p.join(root.path, 'Show Season 2'))
      ..createSync();
    final String episode = p.join(season.path, '[Sub] Show - 03.mkv');
    File(episode).writeAsBytesSync(<int>[0]);
    File(p.setExtension(episode, '.nfo')).writeAsStringSync(
      '<episodedetails><title>第三集</title><episode>3</episode></episodedetails>',
    );

    final work = await const VideoNfoReader().readForPaths(
      directorySeasons: AssignedDirectorySeasons.none,
      sourceRoot: root.path,
      fallbackTitle: 'fallback',
      videoPaths: <String>[episode],
    );

    expect(work!.seasons.single.seasonNumber, 2);
    expect(work.seasons.single.episodes.single.episodeNumber, 3);
  });

  test(
    'partial episode NFO overrides fields without deleting online episodes',
    () {
      final VideoMetadataWork online = VideoMetadataWork(
        provider: VideoMetadataProviderKind.anidb,
        kind: VideoMetadataMediaKind.tv,
        title: 'Online title',
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 1,
            title: 'Online season 1',
            episodeCount: 2,
            episodes: <VideoMetadataEpisode>[
              VideoMetadataEpisode(
                seasonNumber: 1,
                episodeNumber: 1,
                title: 'Online episode 1',
                plot: 'Online plot',
                runtimeMinutes: 24,
                ids: <VideoMetadataId>[
                  VideoMetadataId(type: 'anidb', value: '101'),
                ],
              ),
              VideoMetadataEpisode(
                seasonNumber: 1,
                episodeNumber: 2,
                title: 'Online episode 2',
              ),
            ],
          ),
          VideoMetadataSeason(
            seasonNumber: 2,
            title: 'Online season 2',
            episodes: <VideoMetadataEpisode>[
              VideoMetadataEpisode(
                seasonNumber: 2,
                episodeNumber: 1,
                title: 'Online season 2 episode 1',
              ),
            ],
          ),
        ],
      );
      final VideoMetadataWork nfo = VideoMetadataWork(
        provider: VideoMetadataProviderKind.local,
        kind: VideoMetadataMediaKind.tv,
        title: 'NFO title',
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 1,
            title: 'Season 1',
            episodeCount: 1,
            episodes: <VideoMetadataEpisode>[
              VideoMetadataEpisode(
                seasonNumber: 1,
                episodeNumber: 1,
                title: 'NFO episode 1',
                plot: 'NFO plot',
                ids: <VideoMetadataId>[
                  VideoMetadataId(type: 'tmdb', value: '201'),
                ],
              ),
            ],
          ),
        ],
      );

      final VideoMetadataWork merged = mergeNfoAuthority(nfo, online);

      expect(merged.seasons, hasLength(2));
      expect(merged.seasons.first.title, 'Online season 1');
      expect(merged.seasons.first.episodeCount, 2);
      expect(merged.seasons.first.episodes, hasLength(2));
      expect(merged.seasons.first.episodes.first.title, 'NFO episode 1');
      expect(merged.seasons.first.episodes.first.plot, 'NFO plot');
      expect(merged.seasons.first.episodes.first.runtimeMinutes, 24);
      expect(
        merged.seasons.first.episodes.first.ids.map(
          (VideoMetadataId id) => id.type,
        ),
        containsAll(<String>['anidb', 'tmdb']),
      );
      expect(merged.seasons.first.episodes[1].title, 'Online episode 2');
      expect(merged.seasons[1].title, 'Online season 2');
    },
  );
}
