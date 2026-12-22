import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/absolute_episode_alignment.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:test/test.dart';

VideoBookRow _book(String uid, String name) => VideoBookRow(
  bookUid: uid,
  title: uid,
  videoPath: rootRegistry.toStored('/anime/sequel/$name'),
  lastPositionMs: 0,
  currentEpisode: 0,
);

VideoMetadataSeason _season(int number, int count, {required int offset}) =>
    VideoMetadataSeason(
      seasonNumber: number,
      title: 'Season',
      episodes: <VideoMetadataEpisode>[
        for (int i = 1; i <= count; i++)
          VideoMetadataEpisode(
            seasonNumber: number,
            episodeNumber: i,
            absoluteNumber: i + offset,
            title: 'E$i',
          ),
      ],
    );

void main() {
  setUp(() => rootRegistry.registerRoots(StorageRootTable.none));

  List<VideoBookRow> files(Iterable<int> numbers) => <VideoBookRow>[
    for (final int n in numbers)
      _book('b$n', 'Sequel - ${n.toString().padLeft(2, '0')}.mkv'),
  ];

  test('总集号命名的续作折算成条目内集号', () {
    expect(
      resolveAbsoluteEpisodeOverrides(
        members: files(<int>[26, 27, 37]),
        season: _season(1, 12, offset: 25),
      ),
      <String, (int, int)>{'b26': (1, 1), 'b27': (1, 2), 'b37': (1, 12)},
    );
  });

  test('从 0 起编的条目：00 对到第 1 集', () {
    expect(
      resolveAbsoluteEpisodeOverrides(
        members: files(<int>[0, 1, 12]),
        season: _season(1, 13, offset: -1),
      ),
      <String, (int, int)>{'b0': (1, 1), 'b1': (1, 2), 'b12': (1, 13)},
    );
  });

  test('放得进条目内编号、混用两套编号、季号不同或已有结论的不折算', () {
    final VideoMetadataSeason sequel = _season(1, 25, offset: 12);
    expect(
      resolveAbsoluteEpisodeOverrides(
        members: files(<int>[13, 14]),
        season: sequel,
      ),
      isEmpty,
      reason: '两套编号都说得通',
    );
    expect(
      resolveAbsoluteEpisodeOverrides(
        members: files(<int>[1, 26]),
        season: _season(1, 12, offset: 25),
      ),
      isEmpty,
      reason: '1 不在总集号范围里',
    );
    expect(
      resolveAbsoluteEpisodeOverrides(
        members: files(<int>[26]),
        season: _season(2, 12, offset: 25),
      ),
      isEmpty,
    );
    expect(
      resolveAbsoluteEpisodeOverrides(
        members: files(<int>[26]),
        season: _season(1, 12, offset: 25),
        existingOverrides: const <String, (int, int)>{'b26': (1, 5)},
      ),
      isEmpty,
    );
    expect(
      resolveAbsoluteEpisodeOverrides(
        members: files(<int>[13]),
        season: _season(1, 12, offset: 0),
      ),
      isEmpty,
    );
  });
}
