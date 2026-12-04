// 视频库磁盘命名规则的单一实现（batch4 N5，`video_library_naming.dart`）。
//
// 这些名字决定已有用户的磁盘目录：下载整理器与库内「整理文件名」都从这里取，
// 新旧两套替身规则都必须逐字节复现既有目录名。
import 'package:fushi_engine/media/video/organize/video_filename_organize.dart';
import 'package:fushi_engine/media/video/video_library_naming.dart';
import 'package:test/test.dart';

void main() {
  test('作品目录名：全角替身与旧 `_` 替身逐字节复现既有目录', () {
    expect(
      videoLibraryWorkDirectoryName('Re:Zero? <Ex>', 2016),
      'Re：Zero？ ＜Ex＞ (2016)',
    );
    expect(
      videoLibraryWorkDirectoryName('Re:Zero? <Ex>', 2016, legacy: true),
      'Re_Zero_ _Ex_ (2016)',
    );
    expect(videoLibraryWorkDirectoryName('Title. ', null), 'Title');
    expect(
      videoLibraryWorkDirectoryName('Title. ', null, legacy: true),
      'Title',
    );
    expect(
      () => videoLibraryWorkDirectoryName(' :: ', null, legacy: true),
      throwsFormatException,
    );
    expect(
      () => videoLibraryWorkDirectoryName('\u0001', null),
      throwsFormatException,
    );
  });

  test('季目录、集号标记、集文件主干', () {
    expect(videoLibrarySeasonDirectoryName(1), 'Season 01');
    expect(videoLibrarySeasonDirectoryName(0), 'Season 00');
    expect(videoLibrarySeasonDirectoryName(123), 'Season 123');
    expect(videoLibraryEpisodeToken(1, 3), 'S01E03');
    expect(videoLibraryEpisodeToken(2, 3, 3), 'S02E03');
    expect(videoLibraryEpisodeToken(1, 1, 2), 'S01E01-E02');
    expect(videoLibraryEpisodeToken(10, 100), 'S10E100');
    expect(
      videoLibraryEpisodeFileStem('Show (2024)', 1, 2),
      'Show (2024) - S01E02',
    );
    expect(kVideoLibraryExtrasDirectoryName, 'Extras');
  });

  test('集号标记往返：parse(format(x)) == x', () {
    for (final (int season, int first, int last) in <(int, int, int)>[
      (0, 1, 1),
      (1, 1, 1),
      (1, 9, 12),
      (12, 100, 101),
      (3, 7, 7),
    ]) {
      final String token = videoLibraryEpisodeToken(season, first, last);
      expect(parseVideoLibraryEpisodeToken(token), (
        seasonNumber: season,
        firstEpisode: first,
        lastEpisode: last,
      ), reason: token);
    }
    expect(parseVideoLibraryEpisodeToken('S1E1'), isNull);
    expect(parseVideoLibraryEpisodeToken('Season 01'), isNull);
    expect(parseVideoLibraryEpisodeToken('S01E02 '), isNull);
  });

  test('库内整理的规范名与下载整理器取同一份规则', () {
    const VideoFilenameIdentity episode = VideoFilenameIdentity(
      title: 'Re:Zero',
      year: 2016,
      seasonNumber: 1,
      episodeNumbers: <int>[2, 1],
    );
    expect(canonicalVideoWorkDirectoryName(episode), 'Re：Zero (2016)');
    expect(canonicalVideoDirectorySegments(episode), <String>[
      'Re：Zero (2016)',
      'Season 01',
    ]);
    expect(
      canonicalVideoFileStem(episode),
      videoLibraryEpisodeFileStem(
        videoLibraryWorkDirectoryName('Re:Zero', 2016),
        1,
        1,
        2,
      ),
    );
    expect(
      canonicalVideoWorkDirectoryName(const VideoFilenameIdentity(title: ' ')),
      isNull,
    );
  });
}
