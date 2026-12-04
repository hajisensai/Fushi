/// 视频库磁盘布局的命名规则：唯一真相源。
///
/// 下载整理器（`VideoDownloadOrganizer`）、库内「整理文件名」
/// （`video_filename_organize.dart`）、下载管线的新集提醒标签、整理审计 / CLI 的
/// 集标签都只问这里，不各自拼 `Season XX` / `SxxEyy` / `标题 (年份)`：
/// - 作品目录：`标题 (年份)`（[videoLibraryWorkDirectoryName]）
/// - 季目录：`Season 01`，特典季 `Season 00`（[videoLibrarySeasonDirectoryName]）
/// - 集文件主干：`标题 (年份) - S01E02`，一个文件绑多集 `S01E01-E02`
///   （[videoLibraryEpisodeFileStem] / [videoLibraryEpisodeToken]）
/// - 特典目录：`Extras`（[kVideoLibraryExtrasDirectoryName]）
///
/// 非法字符替身两套：默认全角（`Re:` → `Re：`，[fullwidthSafeFileName]）；`legacy`
/// 是旧规则（逐个换成 `_`，[safeWindowsFileName]），只为旧任务的崩溃重放与已有作品
/// 目录保留（判据见 `videoOrganizationKeepsLegacyNames`）。两套都决定已有用户的磁盘
/// 目录名，改动必须逐字节兼容旧目录（`video_library_naming_test.dart` 钉住）。
///
/// 不管持久键：订阅条目 / 任务文件判重用的 `videoEpisodeKey`
/// （`video_library_presence.dart`）是冻结的库内键，不随磁盘命名变。
library;

import 'package:fushi_engine/utils/misc/safe_file_name.dart';

/// 特典 / 花絮目录名。
const String kVideoLibraryExtrasDirectoryName = 'Extras';

/// 一个目标路径段的安全化。默认全角替身；[legacy] = 旧的 `_` 替身（再剥掉
/// Windows 不允许的尾部点与空格）。安全化后为空抛 [FormatException]。
String videoLibraryPathSegment(String value, {bool legacy = false}) {
  final String safe = legacy
      ? safeWindowsFileName(value).replaceAll(RegExp(r'[. ]+$'), '').trim()
      : fullwidthSafeFileName(value);
  if (safe.isEmpty) throw const FormatException('empty media title');
  return safe;
}

/// 作品目录名（`标题 (年份)`），标题安全化后为空抛 [FormatException]。
String videoLibraryWorkDirectoryName(
  String title,
  int? year, {
  bool legacy = false,
}) {
  final String safe = videoLibraryPathSegment(title, legacy: legacy);
  return year == null ? safe : '$safe ($year)';
}

/// 季目录名（`Season 01`，特典季 `Season 00`）。
String videoLibrarySeasonDirectoryName(int seasonNumber) =>
    'Season ${_twoDigits(seasonNumber)}';

/// 集号标记：`S01E02`；[lastEpisode] 给出且不同于 [firstEpisode] 时是一段连续集
/// `S01E01-E02`。
String videoLibraryEpisodeToken(
  int seasonNumber,
  int firstEpisode, [
  int? lastEpisode,
]) {
  final String head =
      'S${_twoDigits(seasonNumber)}E${_twoDigits(firstEpisode)}';
  if (lastEpisode == null || lastEpisode == firstEpisode) return head;
  return '$head-E${_twoDigits(lastEpisode)}';
}

/// 集文件主干（不含扩展名）：`<作品目录名> - <集号标记>`。
String videoLibraryEpisodeFileStem(
  String workDirectoryName,
  int seasonNumber,
  int firstEpisode, [
  int? lastEpisode,
]) =>
    '$workDirectoryName - '
    '${videoLibraryEpisodeToken(seasonNumber, firstEpisode, lastEpisode)}';

final RegExp _episodeTokenPattern = RegExp(
  r'^S(\d{2,})E(\d{2,})(?:-E(\d{2,}))?$',
);

/// [videoLibraryEpisodeToken] 的逆：认不出返回 null。单集的 `lastEpisode` 等于
/// `firstEpisode`。
({int seasonNumber, int firstEpisode, int lastEpisode})?
parseVideoLibraryEpisodeToken(String token) {
  final RegExpMatch? match = _episodeTokenPattern.firstMatch(token);
  if (match == null) return null;
  final int first = int.parse(match.group(2)!);
  return (
    seasonNumber: int.parse(match.group(1)!),
    firstEpisode: first,
    lastEpisode: match.group(3) == null ? first : int.parse(match.group(3)!),
  );
}

String _twoDigits(int value) => value.toString().padLeft(2, '0');
