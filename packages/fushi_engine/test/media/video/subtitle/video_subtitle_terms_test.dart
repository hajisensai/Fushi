import 'package:fushi_engine/media/video/subtitle/subtitle_directory_match.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_source_season.dart';
import 'package:test/test.dart';

/// BUG-6822：播放页 / 遥控 / 服务端搜字幕预填的作品名与季号。
void main() {
  for (final (String path, (int, int)? bound, String series, int? season)
      in <(String, (int, int)?, String, int?)>[
        // 绑在第 1 季的同一集：5 是作品名。
        ('/v/[Sub] Babylon 5 - 01.mkv', (1, 1), 'Babylon 5', 1),
        ('/v/[Sub] Babylon 5 - 01.mkv', (2, 1), 'Babylon 5', 2),
        // 绑在第 2 季：2 是季号。
        ('/v/[Sub] Show 2 - 01.mkv', (2, 1), 'Show', 2),
        // 资料把两季并成一季：绑定用的是另一套编号，季号留空。
        ('/v/[Sub] Show 2 - 01.mkv', (1, 13), 'Show 2', null),
        // 没绑过：不猜。
        ('/v/[Sub] Babylon 5 - 01.mkv', null, 'Babylon 5', null),
        // 目录明写着季号。
        ('/v/Show/Season 2/[Sub] Show 2 - 01.mkv', null, 'Show', 2),
        // 没有末尾裸数字的照旧看文件名，绑定改不了它。
        ('/v/Show S03E02.mkv', (1, 26), 'Show', 3),
        ('/v/[Sub] One Piece - 1100.mkv', (21, 200), 'One Piece', null),
        // 路径只看文件名。
        ('/v/Fate/Zero - 05.mkv', null, 'Zero', null),
      ]) {
    test('$path 绑在 $bound', () {
      expect(videoSubtitleTerms(path, directorySeason: null, bound: bound), (
        series: series,
        season: season,
      ));
    });
  }

  // 媒体服务器、互联来源给的是标题，里面的斜杠是名字的一部分。
  for (final (String title, String series, int? season)
      in <(String, String, int?)>[
        ('Fate/Zero', 'Fate/Zero', null),
        ('Fate/Zero - 05', 'Fate/Zero', null),
        ('Fate/stay night S02E03', 'Fate/stay night', 2),
        ('Ranma 1/2', 'Ranma 1/2', null),
        ('Show 2 - 03', 'Show 2', null),
      ]) {
    test('标题 $title', () {
      expect(videoSubtitleTermsOfTitle(title), (
        series: series,
        season: season,
      ));
    });
  }

  test('路径没写季号，刮削绑在第 1 季：同名字幕配得上，第 5 季的配不上', () {
    SubtitleDirectoryMatch bound(List<String> names) =>
        matchEpisodeSubtitleInDirectory(
          videoPath: '/videos/[Sub] Babylon 5 - 01.mkv',
          fileNames: names,
          langCode: 'ja',
          videoSeason: 1,
          directorySeason: null,
        );
    expect(
      bound(<String>['Babylon 5 - 01.srt']).fileName,
      'Babylon 5 - 01.srt',
    );
    expect(
      bound(<String>['Babylon 5 S05E01.srt']).status,
      SubtitleDirectoryMatchStatus.notFound,
    );
  });
}
