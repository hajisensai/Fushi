import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:fushi/src/sync/external_reader_import/external_reader_backup.dart';
import 'package:fushi_engine/sync/ttu_models.dart';
import 'package:path/path.dart' as p;

/// Hoshi Reader 的 `Books_*.hoshi` 书库备份（纯 zip，或解压后的目录）里的书。
///
/// 书目录的判据是有一份能读的 `metadata.json`；只解析各书的小 JSON（`metadata` /
/// `bookinfo` / `bookmark` / `statistics`），`.epub` 本体留到导入时再按条目抽取，
/// 所以多 GB 的备份也只占用 JSON 那点内存。[filesByName] 的键是备份内的正斜杠路径。
List<ExternalReaderBook> readHoshiBooks(
  Map<String, ExternalReaderBackupEntry> filesByName,
) {
  final List<String> bookDirectories = <String>[
    for (final String name in filesByName.keys)
      if (p.posix.basename(name) == 'metadata.json') p.posix.dirname(name),
  ]..sort();
  return <ExternalReaderBook>[
    for (final String directory in bookDirectories)
      ?_readBook(directory, filesByName),
  ];
}

ExternalReaderBook? _readBook(
  String directory,
  Map<String, ExternalReaderBackupEntry> filesByName,
) {
  final List<String> problems = <String>[];
  String entry(String fileName) =>
      directory == '.' ? fileName : '$directory/$fileName';

  final Object? metadataJson = readExternalReaderJson(
    filesByName[entry('metadata.json')],
    'metadata.json',
    problems,
  );
  if (metadataJson is! Map) {
    // 书目录的判据就是有一份能读的 metadata；读不了的不当书（也可能是 epub
    // 解压树里恰好叫 metadata.json 的别的文件）。
    return null;
  }
  final String folderName = directory == '.' ? '' : p.posix.basename(directory);
  final String? metadataTitle = _nonBlankString(metadataJson['title']);
  final String title = metadataTitle ?? folderName;
  if (title.isEmpty) return null;

  final bool isArchived =
      directory != '.' &&
      p.posix.basename(p.posix.dirname(directory)) == 'statistics_archive';
  // 两种统计形态按顶层类型分流：对象 = iOS 会话 map，数组 = ッツ日记录。
  final Object? statisticsJson = readExternalReaderJson(
    filesByName[entry('statistics.json')],
    'statistics.json',
    problems,
  );

  return ExternalReaderBook(
    directory: directory,
    title: title,
    author: _nonBlankString(metadataJson['author']),
    renamedTitle: _nonBlankString(metadataJson['renamedTitle']),
    lastAccessAt: _appleSecondsToUnixMs(metadataJson['lastAccess']),
    content: isArchived
        ? null
        : _epubContent(
            _findEpubEntry(
              directory: directory,
              declared: _nonBlankString(metadataJson['epub']),
              folderName: folderName,
              filesByName: filesByName,
            ),
          ),
    bookmark: _parseBookmark(
      readExternalReaderJson(
        filesByName[entry('bookmark.json')],
        'bookmark.json',
        problems,
      ),
    ),
    bookInfo: _parseBookInfo(
      readExternalReaderJson(
        filesByName[entry('bookinfo.json')],
        'bookinfo.json',
        problems,
      ),
    ),
    sessions: _parseSessions(statisticsJson),
    dailyRecords: parseExternalReaderDailyRecords(statisticsJson),
    isArchived: isArchived,
    problems: problems,
  );
}

ExternalReaderEpubContent? _epubContent(String? entry) =>
    entry == null ? null : ExternalReaderEpubContent(entry);

/// 读一个 JSON sidecar；读不了 / 不是 JSON 时记进 [problems] 返回 null（只作废
/// 这一个文件，不中断整份备份）。ッツ 形态的书目录共用同一个读法。
Object? readExternalReaderJson(
  ExternalReaderBackupEntry? file,
  String label,
  List<String> problems,
) {
  if (file == null) return null;
  if (file.size > kMaxExternalReaderJsonBytes) {
    problems.add('$label: too large (${file.size} bytes)');
    return null;
  }
  try {
    return jsonDecode(utf8.decode(file.readBytes(), allowMalformed: true));
  } on ArchiveException catch (e) {
    // 条目本身解压失败（备份在传输中损坏）：只作废这一个文件。
    // （ArchiveException 是 FormatException 的子类，必须排在前面。）
    problems.add('$label: unreadable ($e)');
    return null;
  } on FileSystemException catch (e) {
    problems.add('$label: unreadable (${e.message})');
    return null;
  } on FormatException catch (e) {
    problems.add('$label: invalid json (${e.message})');
    return null;
  }
}

/// 本书的原始 epub 条目：优先 `metadata.epub`（iOS 存的是用户当初选的源文件
/// 名），否则目录里唯一的 `*.epub`（Android 恒为 `<folder>.epub`）。
String? _findEpubEntry({
  required String directory,
  required String? declared,
  required String folderName,
  required Map<String, ExternalReaderBackupEntry> filesByName,
}) {
  final String prefix = directory == '.' ? '' : '$directory/';
  if (declared != null) {
    final String candidate = '$prefix${p.posix.basename(declared)}';
    if (filesByName.containsKey(candidate)) return candidate;
  }
  final List<String> direct = <String>[
    for (final String name in filesByName.keys)
      if (name.startsWith(prefix) &&
          !name.substring(prefix.length).contains('/') &&
          name.toLowerCase().endsWith('.epub'))
        name,
  ];
  if (direct.length == 1) return direct.single;
  final String byFolder = '$prefix$folderName.epub';
  if (direct.contains(byFolder)) return byFolder;
  return null;
}

ExternalReaderBookmark? _parseBookmark(Object? json) {
  if (json is! Map) return null;
  final num? chapterIndex = _asNum(json['chapterIndex']);
  final num? characterCount = _asNum(json['characterCount']);
  if (chapterIndex == null || characterCount == null) return null;
  return ExternalReaderBookmark(
    chapterIndex: chapterIndex.toInt(),
    progress: (_asNum(json['progress']) ?? 0).toDouble(),
    characterCount: characterCount.toInt(),
    lastModifiedAt: _appleSecondsToUnixMs(json['lastModified']),
  );
}

ExternalReaderBookInfo? _parseBookInfo(Object? json) {
  if (json is! Map) return null;
  final Object? chapterInfo = json['chapterInfo'];
  final List<ExternalReaderChapterSpan> chapters =
      <ExternalReaderChapterSpan>[];
  if (chapterInfo is Map) {
    for (final MapEntry<Object?, Object?> e in chapterInfo.entries) {
      final Object? key = e.key;
      final Object? value = e.value;
      if (key is! String || value is! Map) continue;
      final num? currentTotal = _asNum(value['currentTotal']);
      final num? chapterCount = _asNum(value['chapterCount']);
      if (currentTotal == null || chapterCount == null) continue;
      chapters.add(
        ExternalReaderChapterSpan(
          manifestPath: key,
          spineIndex: _asNum(value['spineIndex'])?.toInt(),
          currentTotal: currentTotal.toInt(),
          chapterCount: chapterCount.toInt(),
        ),
      );
    }
  }
  chapters.sort(
    (ExternalReaderChapterSpan a, ExternalReaderChapterSpan b) =>
        a.currentTotal.compareTo(b.currentTotal),
  );
  return ExternalReaderBookInfo(
    characterCount: (_asNum(json['characterCount']) ?? 0).toInt(),
    chapters: chapters,
  );
}

/// iOS 会话 map：`{uuid: {modified, value: {startedAt, endedAt, charactersRead,
/// readingTime} | null}}`。`value == null` 是 Hoshi 的删除标记，跳过。
List<ExternalReaderSession> _parseSessions(Object? json) {
  if (json is! Map) return const <ExternalReaderSession>[];
  final List<ExternalReaderSession> sessions = <ExternalReaderSession>[];
  for (final MapEntry<Object?, Object?> e in json.entries) {
    final Object? id = e.key;
    final Object? wrapper = e.value;
    if (id is! String || id.isEmpty || wrapper is! Map) continue;
    final Object? value = wrapper['value'];
    if (value is! Map) continue;
    final num? startedAt = _asNum(value['startedAt']);
    final num? endedAt = _asNum(value['endedAt']);
    if (startedAt == null || endedAt == null || startedAt <= 0) continue;
    sessions.add(
      ExternalReaderSession(
        id: id,
        modifiedAt: (_asNum(wrapper['modified']) ?? 0).toInt(),
        startedAt: startedAt.toInt(),
        endedAt: endedAt.toInt(),
        charactersRead: (_asNum(value['charactersRead']) ?? 0).toInt(),
        readingTimeSec: (_asNum(value['readingTime']) ?? 0).toDouble(),
      ),
    );
  }
  sessions.sort(
    (ExternalReaderSession a, ExternalReaderSession b) =>
        a.startedAt.compareTo(b.startedAt),
  );
  return sessions;
}

/// ッツ日记录数组。逐元素容错（坏元素 / 非法 dateKey 跳过，不整份作废），同一
/// dateKey 多条取 `lastStatisticModified` 大者（与 Hoshi Android 的读取口径一致）。
List<TtuStatistics> parseExternalReaderDailyRecords(Object? json) {
  if (json is! List) return const <TtuStatistics>[];
  final Map<String, TtuStatistics> byDate = <String, TtuStatistics>{};
  for (final Object? item in json) {
    if (item is! Map) continue;
    final TtuStatistics record = TtuStatistics.fromJson(
      Map<String, dynamic>.from(item),
    );
    if (!kExternalReaderDateKeyPattern.hasMatch(record.dateKey)) continue;
    final TtuStatistics? existing = byDate[record.dateKey];
    if (existing == null ||
        record.lastStatisticModified > existing.lastStatisticModified) {
      byDate[record.dateKey] = record;
    }
  }
  final List<String> keys = byDate.keys.toList()..sort();
  return <TtuStatistics>[for (final String k in keys) byDate[k]!];
}

int? _appleSecondsToUnixMs(Object? value) {
  final num? seconds = _asNum(value);
  if (seconds == null || seconds <= 0) return null;
  return ((seconds + kAppleReferenceEpochOffsetSeconds) * 1000).round();
}

num? _asNum(Object? value) => value is num ? value : null;

String? _nonBlankString(Object? value) {
  if (value is! String) return null;
  final String trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}
