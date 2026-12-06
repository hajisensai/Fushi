/// 视频库规范磁盘布局的**唯一真相源**：作品目录名、季目录名、`SxxEyy` 集记号、
/// 分集文件名主干，以及新旧两套非法字符替身。零 IO。
///
/// 下载整理器（`VideoDownloadOrganizer`）、视频库「整理文件名」
/// （`video_filename_organize.dart`）、下载管线的更新提醒标签都只从这里取名字；
/// 改命名规则只改这一个文件，不再靠注释「与某处同一形态」人工对齐。
///
/// 形态：
/// - 电影：`标题 (年份)/标题 (年份).ext`
/// - 剧集：`标题 (年份)/Season 01/标题 (年份) - S01E02.ext`（一个文件绑多集：
///   `S01E01-E02`；特典季 `Season 00`）
/// - 特典 / 花絮：`标题 (年份)/Extras/…`（[kVideoLibraryExtrasDirectoryName]）
///
/// 非法字符替身：默认全角（`Re:` → `Re：`，[fullwidthSafeFileName]）；`legacy` =
/// 旧规则（逐个换成 `_`，再去掉尾部的点与空格），只为旧任务的崩溃重放与已有作品
/// 目录保留，两套规则的输出逐字节冻结（已有用户的磁盘目录名靠它们认）。
///
/// 不在这里：订阅条目 / 任务文件判重用的持久键 `videoEpisodeKey`
/// （video_library_presence.dart）。它与 [videoEpisodeToken] 碰巧同形，但它是冻结
/// 的持久化格式，不能跟着磁盘命名规则变，只共用补零 helper [videoNumberToken]。
library;

import 'package:fushi_engine/utils/misc/safe_file_name.dart';

/// 特典 / 花絮目录名。
const String kVideoLibraryExtrasDirectoryName = 'Extras';

/// 季 / 集号的两位补零记号（`1` → `01`，`123` → `123`）。
String videoNumberToken(int value) => value.toString().padLeft(2, '0');

/// 一个目标路径段的安全化；安全化后为空返回空串，由调用方决定空名怎么处理。
///
/// [legacy] = 旧规则（`_` 替身 + 去尾部点与空格），只为旧任务保留。
String videoLibrarySafeSegment(String value, {bool legacy = false}) => legacy
    ? safeWindowsFileName(value).replaceAll(RegExp(r'[. ]+$'), '').trim()
    : fullwidthSafeFileName(value);

/// 作品目录名（`标题 (年份)`）；标题安全化后为空返回 null。
String? videoWorkDirectoryName(String title, int? year, {bool legacy = false}) {
  final String safe = videoLibrarySafeSegment(title, legacy: legacy);
  if (safe.isEmpty) return null;
  return year == null ? safe : '$safe ($year)';
}

/// 季目录名（`Season 01`，特典季 `Season 00`）。
String videoSeasonDirectoryName(int season) =>
    'Season ${videoNumberToken(season)}';

/// 季记号：`S01`（特典季 `S00`）。只有季、没有集的地方（按季选、季标题）用它。
String videoSeasonToken(int season) => 'S${videoNumberToken(season)}';

/// 集记号——全应用**唯一**的集记号写法，磁盘命名与展示（媒体服务器条目标题、
/// Netflix 书名、在线源、副屏、CLI / 日志）共用：单集 `S01E02`；一个文件绑多集
/// （[lastEpisode] 大于 [episode]）`S01E01-E02`；没有季号（[season] 为 null）
/// `E02` / `E01-E02`。季、集一律至少两位补零，按字符串排序时 `S01E10` 排在
/// `S01E09` 之后。磁盘命名的调用方总有季号，所以磁盘上只出现 `SxxEyy` 形态。
///
/// 在别处手拼集记号会被守卫 `video_download_organization_guard_test.dart` 判红；
/// 唯一例外是冻结的持久键 `videoEpisodeKey`（见文件头）。
String videoEpisodeToken(int? season, int episode, {int? lastEpisode}) {
  final String first =
      '${season == null ? '' : videoSeasonToken(season)}'
      'E${videoNumberToken(episode)}';
  if (lastEpisode == null || lastEpisode == episode) return first;
  return '$first-E${videoNumberToken(lastEpisode)}';
}

/// 集号可能带小数的来源（Mihon 在线源的 `12.5` 话总集篇）的集记号：整数集号同
/// [videoEpisodeToken]（无季号，`E03`），带小数原样写 `E12.5`。
String videoFractionalEpisodeToken(double episode) =>
    episode == episode.roundToDouble()
    ? videoEpisodeToken(null, episode.round())
    : 'E$episode';

/// 分集文件名主干（不含扩展名）：`作品目录名 - S01E02`。
String videoEpisodeFileStem(
  String workDirectoryName,
  int season,
  int episode, {
  int? lastEpisode,
}) =>
    '$workDirectoryName - '
    '${videoEpisodeToken(season, episode, lastEpisode: lastEpisode)}';

/// [videoEpisodeToken] 的逆：解析出的季、首集、末集（单集时末集 = 首集）。
typedef VideoEpisodeTokenParts = ({int season, int episode, int lastEpisode});

final RegExp _episodeTokenPattern = RegExp(
  r'^S(\d{2,})E(\d{2,})(?:-E(\d{2,}))?$',
);

/// 解析 [videoEpisodeToken] 产出的带季号记号（磁盘文件名里的 `SxxEyy`）；不是这个
/// 形态（含补零不足两位、无季号的 `E02`）返回 null。
VideoEpisodeTokenParts? parseVideoEpisodeToken(String token) {
  final RegExpMatch? match = _episodeTokenPattern.firstMatch(token);
  if (match == null) return null;
  final int season = int.parse(match[1]!);
  final int episode = int.parse(match[2]!);
  final String? last = match[3];
  return (
    season: season,
    episode: episode,
    lastEpisode: last == null ? episode : int.parse(last),
  );
}
