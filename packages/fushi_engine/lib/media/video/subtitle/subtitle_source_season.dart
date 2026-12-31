/// 字幕候选「属于第几季」的**来源事实**（HBK-AUDIT-049）。
///
/// 检索请求里的季号是调用方的**意图**（「我要第二季」），不是字幕的事实。Jimaku /
/// AJATT 曾把请求季号原样抄成每个候选的季号：文本回退搜到的第一季条目、文件名写着
/// `S01E01` 的字幕，都被标成第二季，批量再优先信这份标签，第一季字幕就被写进第二季。
///
/// 这里只认来源自己能证明的季号：文件名里的季号，或来源条目的身份（AniList id 已与
/// 请求的作品对上 = 这个条目就是请求的那一季；条目名写着唯一季号）。都证明不了就是
/// null，交给批量按「季号未知」处理，而不是拿意图冒充事实。
library;

import 'package:fushi_engine/media/video/jimaku_client.dart'
    show detectSubtitleLanguage;
import 'package:fushi_engine/media/video/season_marker_parser.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:path/path.dart' as p;

const Set<String> _kStrippedSubtitleExtensions = <String>{
  'srt',
  'ass',
  'ssa',
  'vtt',
  'zip',
  'rar',
  '7z',
};

/// 字幕文件名（含整季包名）里写明的季号：`Show S02E01.ja.srt` → 2；没写为 null。
/// 先剥扩展名与语言后缀，免得 `.ja` 之类干扰解析。纯函数。
///
/// 作品名末尾的裸数字不算写明（`Babylon 5 - 01`），见 [subtitleFileNameSeasonClue]。
int? subtitleFileNameSeason(String fileName) {
  final int? season = _subtitleNameInfo(fileName)?.season;
  return season != null && season > 0 ? season : null;
}

/// 字幕文件名里作品名末尾的裸数字（`Show 2 - 01.srt` → 2）：可能是季号，也可能是作品名的一
/// 部分，只在没有更确定的说法时采纳。纯函数。
int? subtitleFileNameSeasonClue(String fileName) =>
    _subtitleNameInfo(fileName)?.trailingSeason;

/// 这些视频的文件名末尾那个裸数字里，已知是作品名一部分的：文件名写着 `Babylon 5 - 01`，而
/// 视频已确定不在第 5 季。同名的字幕文件名里也就不是季号。纯函数。
Set<int> subtitleNameNumbers(
  Iterable<(String videoPath, int? season)> videos,
) => <int>{
  for (final (String videoPath, int? season) in videos)
    if (season != null)
      if (parseVideoFilename(p.basename(videoPath)).trailingSeason
          case final int number when number != season)
        number,
};

/// 在线搜字幕预填的作品名与季号。
typedef VideoSubtitleTerms = ({String series, int? season});

/// 本地视频 [videoPath] 搜字幕用的作品名与季号。[bound] 是刮削绑到的 (季, 集)，没绑过为 null。
/// [directorySeason] 是用户给所在目录指定的季号（`assignedDirectorySeasonsOf`），压过其余；没有
/// 为 null。纯函数。
///
/// 作品名末尾的裸数字是不是季号看绑定：绑在那一季的就是；绑在别的季的同一集，说明数字是作品
/// 名（`Babylon 5 - 01` 在第 1 季），名字要带着它搜。没绑过、或集号对不上（资料另有一套编号）
/// 时季号留空，名字照样带着数字，免得搜到去掉数字的另一部。
VideoSubtitleTerms videoSubtitleTerms(
  String videoPath, {
  required int? directorySeason,
  (int, int)? bound,
}) {
  final VideoNameInfo info = parseVideoFilename(p.basename(videoPath));
  return _subtitleTermsOf(
    info,
    season:
        directorySeason ??
        (info.trailingSeason == null
            ? null
            : localEpisodeOfPath(
                    videoPath,
                    directorySeason: null,
                  )?.statedSeason ??
                  (bound != null && bound.$2 == info.episode
                      ? bound.$1
                      : null)),
  );
}

/// 来源给的标题 [title]（媒体服务器、互联来源的视频没有本机路径）搜字幕用的作品名与季号。标题不是
/// 路径，里面的斜杠是名字的一部分（`Fate/Zero`）。纯函数。
VideoSubtitleTerms videoSubtitleTermsOfTitle(String title) =>
    _subtitleTermsOf(parseVideoFilename(title), season: null);

/// [season] 是名字以外说得出的季号。作品名末尾的裸数字与它相同才是季号，否则连着名字一起搜。
VideoSubtitleTerms _subtitleTermsOf(
  VideoNameInfo info, {
  required int? season,
}) => switch (info.trailingSeason) {
  null => (series: info.series, season: season ?? info.season),
  final int number => (
    series: season == number ? info.series : info.numberedSeries,
    season: season,
  ),
};

VideoNameInfo? _subtitleNameInfo(String fileName) {
  String stem = p.basename(fileName.trim());
  if (stem.isEmpty) return null;
  final int dot = stem.lastIndexOf('.');
  if (dot > 0) {
    final String ext = stem.substring(dot + 1).toLowerCase();
    if (_kStrippedSubtitleExtensions.contains(ext)) {
      stem = stem.substring(0, dot);
    }
  }
  final int dot2 = stem.lastIndexOf('.');
  if (dot2 > 0) {
    final String tail = stem.substring(dot2 + 1);
    if (detectSubtitleLanguage('_.$tail.srt') != null) {
      stem = stem.substring(0, dot2);
    }
  }
  return parseVideoFilename(stem);
}

/// 来源条目（Jimaku / AJATT 一个条目 = 一部作品的一季）层面的季号事实。纯函数。
///
/// - [identityConfirmed]：条目的 AniList id 与请求作品的 AniList id 相等。AniList 与
///   Jimaku 都按季各登记一个条目，id 对上即「这个条目就是请求的那一季」，此时
///   [requestedSeason] 才能当事实用。
/// - 否则看条目名（[entryNames]）里**唯一**的季度记号（「2nd Season」「第2期」）。
/// - 都没有 → null（季号未知）。
int? subtitleSourceEntrySeason({
  required bool identityConfirmed,
  required int? requestedSeason,
  Iterable<String?> entryNames = const <String?>[],
}) {
  if (identityConfirmed && requestedSeason != null && requestedSeason > 0) {
    return requestedSeason;
  }
  final Set<int> marked = <int>{
    for (final String? name in entryNames)
      if (name != null && name.trim().isNotEmpty)
        ...detectVideoSeasonsInText(name),
  };
  return marked.length == 1 ? marked.single : null;
}

/// 单个字幕文件的季号事实：文件名写明的季号优先（比条目更具体），否则用条目层面的
/// 季号（[subtitleSourceEntrySeason]），再没有才采纳文件名末尾的裸数字。纯函数。
int? subtitleSourceFileSeason({
  required String fileName,
  required int? entrySeason,
}) =>
    subtitleFileNameSeason(fileName) ??
    entrySeason ??
    subtitleFileNameSeasonClue(fileName);
