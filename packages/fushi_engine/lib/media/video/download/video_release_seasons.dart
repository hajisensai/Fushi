import 'package:fushi_engine/media/video/library/release_file_roles.dart';
import 'package:fushi_engine/media/video/scraper/filename_parser.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show ParsedMediaName;
import 'package:fushi_engine/media/video/scraper/title_normalizer.dart';
import 'package:fushi_engine/media/video/scraper/work_names.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';

/// 发布名（种子标题 / 种子里的文件名）说的是第几季。
///
/// 下载之前没有资料可逐集核对，订阅、去重与整理都问这一份，结论才不会互相打架——打架就会把
/// 已有的集再下一遍，或把同一季的文件分到两个目录。这里只管发布名的编号；它对应资料里的哪一季
/// 哪一集由 `VideoEpisodeNumbering` 换算。
///
/// 作品名末尾只有一个裸数字的（`Show 2 - 01` / `Babylon 5 - 01`）分两步，不混在一起：数字是不是
/// 作品名的一部分只看作品的正名（[WorkNames]）；是作品名的就等于没写季号，按用户要的那一季。
class VideoReleaseSeasons {
  const VideoReleaseSeasons({
    this.names = WorkNames.none,
    this.settled = const <(String, int), bool>{},
    this.ownSeason = 1,
  });

  final WorkNames names;

  /// 作品自己是卡片上的第几季（`videoEntrySeasonOf`）。
  final int ownSeason;

  /// 换上一条任务自己的 [settled]。
  VideoReleaseSeasons withSettled(Map<(String, int), bool> settled) =>
      VideoReleaseSeasons(names: names, settled: settled, ownSeason: ownSeason);

  /// 这条任务自己已经落过库的整理意图：(作品名, 末尾数字) → 当时当没当季号。崩溃重放要算出
  /// 同一组目标，所以盖过 [names]。
  final Map<(String, int), bool> settled;

  static (String, int) clueKey(String title, int number) =>
      (TitleNormalizer.normalize(title), number);

  /// 发布名末尾裸数字的 [clueKey]；没有时为 null。
  static (String, int)? clueOf(VideoNameInfo info) =>
      switch (info.trailingSeason) {
        null => null,
        final int number => clueKey(info.series, number),
      };

  /// 发布目录名末尾裸数字的 [clueKey]；没有时为 null。
  static (String, int)? directoryClueOf(String directory) =>
      switch (_trailingNumber(FilenameParser.parse(directory))) {
        final TrailingSeason trailing => clueKey(
          trailing.title,
          trailing.season,
        ),
        null => null,
      };

  static TrailingSeason? _trailingNumber(ParsedMediaName directory) =>
      FilenameParser.takeTrailingNumericSeason(directory.title);

  /// [title] 末尾的 [number] 当不当季号。正名核对不出的看正名里有没有这个数，没有就当季号。
  bool isSeason(String title, int number) =>
      settled[clueKey(title, number)] ??
      names.isSeasonNumber(title, number) ??
      !names.mentions(number);

  /// 名字里有依据的季号；没写、或末尾的数字其实是作品名时为 null。
  int? writtenSeasonOf(VideoNameInfo info) =>
      info.season ??
      switch (info.trailingSeason) {
        final int number when isSeason(info.series, number) => number,
        _ => null,
      };

  /// 名字说的就是作品自己：末尾带着作品名里的数字，或整个就是正名。
  bool namesWork(VideoNameInfo info) => switch (info.trailingSeason) {
    final int number => !isSeason(info.series, number),
    null => names.isTitle(info.series),
  };

  /// 名字里的数字说明了是哪一部：写着第 2 季以后的季号，或带着作品名里的数字。没写的只是照缺省的
  /// 季算；写着第 1 季的与没写一样，不更可靠。
  bool isNumbered(VideoNameInfo info) =>
      info.trailingSeason != null || (info.season ?? 1) > 1;

  /// 名字写的就是作品自己，按 [requested] 算出来的又正是作品自己那一季（条目 `Show Second Arc`）：
  /// 和 [isNumbered] 的一样可靠。整部剧叫 `Show`、要的是第 2 季时，`Show - 03` 不是。
  bool isOwn(VideoNameInfo info, {int? requested}) =>
      namesWork(info) && seasonOf(info, requested: requested) == ownSeason;

  /// 用户 / 订阅要的第 [requested] 季，对没写季号的 [info] 来说是卡片上的第几季。一季一个条目的
  /// 资料源里，条目自己只有一季，「第 1 季」就是它自己。
  int requestedSeasonOf(VideoNameInfo info, int requested) =>
      requested == 1 && writtenSeasonOf(info) == null && namesWork(info)
      ? ownSeason
      : requested;

  /// 最终按第几季：[writtenSeasonOf]，没有就按 [requested]，再没有：说的就是作品自己的按它自己那
  /// 一季（[ownSeason]）；名字对不上正名的（条目 `Show 2nd Season`，发布 `Show - 05`）按第 1 季。
  int seasonOf(VideoNameInfo info, {int? requested}) {
    if (writtenSeasonOf(info) case final int written) return written;
    if (requested != null) return requestedSeasonOf(info, requested);
    return namesWork(info) ? ownSeason : 1;
  }

  /// 种子里的一个文件放进第几季。整理器落盘、去重算「已有哪一季」都用这一条，两边不会各读各的。
  ///
  /// 依据的先后：文件名写明的 > 所在季目录 [directory]（[directorySeasonsOf]）> 任务要的季
  /// [requested] > 作品自己那一季。
  int placedSeasonOf(VideoNameInfo info, {int? directory, int? requested}) =>
      writtenSeasonOf(info) ??
      directory ??
      seasonOf(info, requested: requested);

  /// 多目录合集包里目录名写着的季号：文件相对路径 → 季号，目录没写的不在里面。[directories] 见
  /// [releaseEpisodeDirectories]，[sharedRoot] 见 [releaseSharedRoot]。
  ///
  /// 正片只在一个目录里的不取：那个目录就是发布根，第几季由任务决定。共享发布根是所有文件共同的
  /// 目录，同样不区分季。
  Map<String, int> directorySeasonsOf(
    Map<String, List<String>> directories, {
    required String? sharedRoot,
  }) {
    if (directories.length < 2) return const <String, int>{};
    final Map<String, int> seasons = <String, int>{};
    for (final List<String> names in directories.values) {
      final List<String> segments = releasePathSegments(names.first);
      if (segments.length < 2) continue;
      final String parent = segments[segments.length - 2];
      if (segments.length == 2 && parent == sharedRoot) continue;
      if (_directorySeason(parent) case final int season) {
        for (final String name in names) {
          seasons[name] = season;
        }
      }
    }
    return seasons;
  }

  /// 目录名里的季号（与 [parseVideoPath] 的目录回落同一判据）。
  int? _directorySeason(String directory) {
    final ParsedMediaName parsed = FilenameParser.parse(directory);
    if (parsed.season case final int season) return season;
    final TrailingSeason? trailing = _trailingNumber(parsed);
    return trailing != null && isSeason(trailing.title, trailing.season)
        ? trailing.season
        : null;
  }
}

/// 种子里认得出集号的正片 [names] 按所在目录分组：小写的目录路径 → 文件相对路径。
Map<String, List<String>> releaseEpisodeDirectories(Iterable<String> names) {
  final Map<String, List<String>> directories = <String, List<String>>{};
  for (final String name in names) {
    final List<String> segments = releasePathSegments(name);
    if (segments.isEmpty) continue;
    if (parseVideoFilename(segments.last).episode == null) continue;
    final String directory = segments
        .sublist(0, segments.length - 1)
        .join('/')
        .toLowerCase();
    (directories[directory] ??= <String>[]).add(name);
  }
  return directories;
}
