import 'package:fushi_engine/media/video/download/video_library_presence.dart'
    show videoEpisodeKey;
import 'package:fushi_engine/media/video/organize/video_filename_organize.dart';
import 'package:fushi_engine/media/video/video_library_naming.dart';
import 'package:test/test.dart';

void main() {
  group('video_library_naming', () {
    test('parse(format(x)) == x for single and multi-episode tokens', () {
      for (final int season in <int>[0, 1, 2, 9, 10, 99, 100, 123]) {
        for (final int episode in <int>[0, 1, 5, 9, 10, 99, 100, 1000]) {
          final String single = videoEpisodeToken(season, episode);
          expect(parseVideoEpisodeToken(single), (
            season: season,
            episode: episode,
            lastEpisode: episode,
          ), reason: single);
          final int last = episode + 3;
          final String range = videoEpisodeToken(
            season,
            episode,
            lastEpisode: last,
          );
          expect(parseVideoEpisodeToken(range), (
            season: season,
            episode: episode,
            lastEpisode: last,
          ), reason: range);
        }
      }
    });

    test('tokens keep the frozen byte layout', () {
      expect(videoEpisodeToken(1, 2), 'S01E02');
      expect(videoEpisodeToken(1, 1, lastEpisode: 2), 'S01E01-E02');
      expect(videoEpisodeToken(1, 3, lastEpisode: 3), 'S01E03');
      expect(videoEpisodeToken(0, 100), 'S00E100');
      expect(videoSeasonDirectoryName(0), 'Season 00');
      expect(videoSeasonDirectoryName(12), 'Season 12');
      expect(videoEpisodeFileStem('Show (2024)', 2, 7), 'Show (2024) - S02E07');
      expect(kVideoLibraryExtrasDirectoryName, 'Extras');
    });

    test('one padded token for display too: no season → E02, season → S01', () {
      expect(videoEpisodeToken(null, 2), 'E02');
      expect(videoEpisodeToken(null, 1, lastEpisode: 2), 'E01-E02');
      expect(videoEpisodeToken(null, 123), 'E123');
      expect(videoSeasonToken(1), 'S01');
      expect(videoSeasonToken(0), 'S00');
      expect(videoFractionalEpisodeToken(3), 'E03');
      expect(videoFractionalEpisodeToken(12.5), 'E12.5');
      expect(
        parseVideoEpisodeToken(videoEpisodeToken(null, 2)),
        isNull,
        reason: '无季号记号不是磁盘文件名形态',
      );
    });

    test('rejects malformed tokens', () {
      for (final String bad in <String>[
        'S1E2',
        's01e02',
        'S01E02-',
        'S01E02-E',
        'S01',
        'E02',
        ' S01E02',
      ]) {
        expect(parseVideoEpisodeToken(bad), isNull, reason: bad);
      }
    });

    test('work directory names stay byte-identical under both rules', () {
      // 新规则（全角替身）与旧规则（`_` 替身 + 去尾部点与空格）各自冻结：已有
      // 用户的磁盘目录名靠它们认，改了就会把同一作品拆进两个目录。
      expect(videoWorkDirectoryName('Re:Re:', 2024), 'Re：Re： (2024)');
      expect(
        videoWorkDirectoryName('Re:Re:', 2024, legacy: true),
        'Re_Re_ (2024)',
      );
      expect(videoWorkDirectoryName('A: B', null), 'A： B');
      expect(videoWorkDirectoryName('A: B', 1, legacy: true), 'A_ B (1)');
      expect(videoWorkDirectoryName('Title. ', null, legacy: true), 'Title');
      expect(videoWorkDirectoryName('\u0001', null), isNull);
      expect(videoWorkDirectoryName(' :: ', null, legacy: true), '__');
    });

    test('library organize and download organizer share one layout', () {
      const VideoFilenameIdentity identity = VideoFilenameIdentity(
        title: 'Re:Zero',
        year: 2016,
        seasonNumber: 2,
        episodeNumbers: <int>[3],
      );
      expect(canonicalVideoDirectorySegments(identity), <String>[
        'Re：Zero (2016)',
        'Season 02',
      ]);
      expect(canonicalVideoFileStem(identity), 'Re：Zero (2016) - S02E03');
    });

    test('episode key is a frozen persistence format, not the naming rule', () {
      expect(videoEpisodeKey(1, 5), 'S01E05');
      expect(videoEpisodeKey(12, 123), 'S12E123');
    });
  });
}
