import 'dart:math';

import 'package:fushi_engine/sync/ttu_models.dart';

/// ッツ Ebook Reader 兼容的文件名生成/解析/sanitize。
///
/// 文件名格式: `{type}_1_6_{timestamp}_{metrics}.json`
/// 文件夹名: sanitized book title（与 ッツ web 实现一致）。
///
/// 注意：fushi_core 有一份逐字节等价的私有副本（`src/utils/ttu_sanitize.dart`），
/// 供 v38 拆集迁移在 core 内派生视频每集 bookUid（core 不能依赖 app 层）。两份由
/// `video_book_uid_core_parity_test` 守卫；本函数是 app 侧真相源，改了必须同步那份。
String sanitizeTtuFilename(String title) {
  String result = title;
  if (result.endsWith(' ')) {
    result = '${result.substring(0, result.length - 1)}~ttu-spc~';
  }
  if (result.endsWith('.')) {
    result = '${result.substring(0, result.length - 1)}~ttu-dend~';
  }
  result = result.replaceAll('*', '~ttu-star~');
  result = result.replaceAllMapped(
    RegExp(r'[/?\<>\\:|%"]'),
    (match) => match[0]!.codeUnits
        .map((c) => '%${c.toRadixString(16).toUpperCase().padLeft(2, '0')}')
        .join(),
  );
  return result;
}

/// [sanitizeTtuFilename] 的逆：把云端/磁盘上的 sanitized 文件夹名还原成显示标题。
///
/// 两者必须成对使用：云盘远端书的「身份」是 `sanitizeTtuFilename(title)`（= 文件
/// 夹名 = 本地 `EpubBooks.bookKey`），而 UI 与去重都吃 **raw title**，再各自派生
/// key。谁拿文件夹名直接当 title，去重那一侧就会把 `%3A` 再编成 `%253A`（`%` 本身
/// 在 sanitize 的字符集里），本地已有的书在书架上永远多出一张「远端待下载」
/// （BUG-2274）。
///
/// 无损：sanitize 时 `%` 恒被编码成 `%25`，所以这里对 `%XX` 单趟解码不会把原文里的
/// 字面 `%3A` 误解码；`~ttu-*~` 三个哨兵只在结尾/`*` 位置产生，逆序还原即可。
String unsanitizeTtuFilename(String name) => name
    .replaceAll('~ttu-spc~', ' ')
    .replaceAll('~ttu-dend~', '.')
    .replaceAll('~ttu-star~', '*')
    .replaceAllMapped(
      RegExp(r'%([0-9A-Fa-f]{2})'),
      (Match m) => String.fromCharCode(int.parse(m[1]!, radix: 16)),
    );

String progressFileName(int timestampMs, double progress) =>
    'progress_1_6_${timestampMs}_$progress.json';

String audioBookFileName(int timestampMs, double positionSec) =>
    'audioBook_1_6_${timestampMs}_$positionSec.json';

/// The ッツ per-book files that legitimately live ONLY inside a book's folder
/// (`<root>/<sanitizedTitle>/`): the churning progress / statistics / audioBook
/// JSON plus the book cover. Each carries its type followed by the `_1_6` schema
/// marker, then `_` (JSON) or `.` (cover extension).
///
/// A file whose name CONTAINS this marker sitting as a *direct child of the sync
/// root* is spill in one of two shapes seen in the wild:
///  - **bare** `audioBook_1_6_….json` — the old empty-title `ensureBookFolder('')`
///    collapsed `<root>/<''>/` onto the root itself (BUG-619 / TODO-1329 stopped
///    that source);
///  - **title-prefixed** `<title>audioBook_1_6_….json` — a book folderId cached
///    WITHOUT its trailing slash made `folderId + fileName` fuse into
///    `<root>/<title>audioBook_…` (BUG-845; the write source is now fixed at
///    `ensureFolderIdTrailingSlash`).
///
/// Both are orphaned spill; their timestamp filenames churn every export and the
/// single-file `findSyncFileByPrefix` dedup only tracks one, so copies pile up
/// into many (`丢很多份`, TODO-1340). The `type_1_6[._]` marker is specific
/// enough that only Fushi's per-book files carry it, so the pattern is matched
/// ANYWHERE in the name (not just anchored) to also catch the title-prefixed
/// shape. Used to detect and sweep that residue — callers MUST additionally
/// require the entry to be a non-folder direct child of the root (a book's own
/// folder may be named anything, so name alone is not enough).
final RegExp _ttuPerBookFilePattern = RegExp(
  r'(?:progress|statistics|audioBook|cover)_1_6[._]',
);

bool isTtuPerBookFileName(String fileName) =>
    _ttuPerBookFilePattern.hasMatch(fileName);

String statisticsFileName(List<TtuStatistics> stats) {
  double readingTime = 0;
  int charactersRead = 0;
  int minSpeed = 0;
  int altMinSpeed = 0;
  int maxSpeed = 0;
  int weightedSum = 0;
  int validDays = 0;
  int lastModified = 0;

  for (final stat in stats) {
    readingTime += stat.readingTimeSec;
    charactersRead += stat.charactersRead;
    minSpeed = minSpeed > 0
        ? min(minSpeed, stat.minReadingSpeed)
        : stat.minReadingSpeed;
    altMinSpeed = altMinSpeed > 0
        ? min(altMinSpeed, stat.altMinReadingSpeed)
        : stat.altMinReadingSpeed;
    maxSpeed = max(maxSpeed, stat.lastReadingSpeed);
    weightedSum += stat.readingTimeSec.toInt() * stat.charactersRead;
    lastModified = max(lastModified, stat.lastStatisticModified);
    if (stat.readingTimeSec > 0) validDays++;
  }

  final double avgTime = validDays > 0
      ? (readingTime / validDays).ceilToDouble()
      : 0;
  final double avgWeightedTime = charactersRead > 0
      ? (weightedSum / charactersRead).ceilToDouble()
      : 0;
  final double avgChars = validDays > 0
      ? (charactersRead / validDays).ceilToDouble()
      : 0;
  final double avgWeightedChars = readingTime > 0
      ? (weightedSum / readingTime).ceilToDouble()
      : 0;
  final double lastSpeed = readingTime > 0
      ? (3600.0 * charactersRead / readingTime).ceilToDouble()
      : 0;
  final double avgSpeed = avgTime > 0
      ? (3600 * avgChars / avgTime).ceilToDouble()
      : 0;
  final double avgWeightedSpeed = avgWeightedTime > 0
      ? (3600 * avgWeightedChars / avgWeightedTime).ceilToDouble()
      : 0;

  return 'statistics_1_6_'
      '${lastModified}_'
      '${charactersRead}_'
      '${readingTime}_'
      '${minSpeed}_'
      '${altMinSpeed}_'
      '${lastSpeed.toInt()}_'
      '${maxSpeed}_'
      '${avgTime.toInt()}_'
      '${avgWeightedTime.toInt()}_'
      '${avgChars.toInt()}_'
      '${avgWeightedChars.toInt()}_'
      '${avgSpeed.toInt()}_'
      '${avgWeightedSpeed.toInt()}_'
      'na.json';
}

int? parseProgressTimestamp(String fileName) {
  if (!fileName.startsWith('progress_')) return null;
  final parts = fileName.split('_');
  if (parts.length < 5) return null;
  return int.tryParse(parts[3]);
}

/// 统计文件名（[statisticsFileName]）里的时间戳：文件内各行 `lastStatisticModified` 取大。
int? parseStatisticsTimestamp(String fileName) {
  if (!fileName.startsWith('statistics_')) return null;
  final List<String> parts = fileName.split('_');
  if (parts.length < 5) return null;
  return int.tryParse(parts[3]);
}

/// 从封面文件字节的 magic bytes 推断 MIME type 和扩展名。
({String mimeType, String extension}) detectCoverFormat(List<int> bytes) {
  if (bytes.length >= 4) {
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return (mimeType: 'image/png', extension: 'png');
    }
    if (bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return (mimeType: 'image/gif', extension: 'gif');
    }
    if (bytes[0] == 0x42 && bytes[1] == 0x4D) {
      return (mimeType: 'image/bmp', extension: 'bmp');
    }
    if (bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46) {
      return (mimeType: 'image/webp', extension: 'webp');
    }
  }
  return (mimeType: 'image/jpeg', extension: 'jpeg');
}
