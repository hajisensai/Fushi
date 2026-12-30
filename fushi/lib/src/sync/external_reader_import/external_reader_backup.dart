import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:fushi_engine/sync/ttu_models.dart';

/// 只用于选文件。Hoshi 两种后缀共用同一套按内容识别的扫描逻辑。
const Set<String> kExternalReaderBackupExtensions = <String>{
  'hoshi',
  'hoshi_b',
  'zip',
};

/// 第三方阅读器备份的来源种类。以后再接别家时在这里加值，而不是另起一套模型。
enum ExternalReaderBackupKind {
  /// Hoshi Reader（iOS / Android 共用同一书库备份格式）。
  hoshi,

  /// ッツ Ebook Reader 的导出 zip（`ttu-reader-export-*.zip`），或它的云同步
  /// 文件夹（`ttu-reader-data/`，下载 / 解压后的目录）：每书一个文件夹，里面是
  /// `bookdata_1_6_*.zip` / `progress_1_6_*.json` / `statistics_1_6_*.json`。
  ttu,
}

/// Hoshi 的时间戳（`metadata.lastAccess` / `bookmark.lastModified`）是 Apple
/// 纪元秒（2001-01-01 UTC 起，Swift `JSONEncoder` 对 `Date` 的默认编码；Android
/// 版刻意对齐同一口径），与 unix 纪元差这么多秒。
const int kAppleReferenceEpochOffsetSeconds = 978307200;

/// 单个 JSON sidecar 的读入上限。统计 / 书签 / bookinfo 正常都在 KB–MB 量级，
/// 超过这个数不是正常备份，按坏文件处理而不是整块读进内存。
const int kMaxExternalReaderJsonBytes = 64 * 1024 * 1024;

/// `yyyy-MM-dd`（补零）。统计读取面按字典序比较 dateKey、`statDateKeyToDay`
/// 遇到非法键会抛，所以不合这个形状的日记录一律丢弃。
final RegExp kExternalReaderDateKeyPattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

/// 备份里的一个文件，zip 条目与解压后目录里的文件同一个读法（备份既可以是 zip，
/// 也可以是用户解压 / 从云盘下载下来的文件夹）。
abstract interface class ExternalReaderBackupEntry {
  /// 解压后的字节数（文件夹里就是文件大小）。
  int get size;

  /// 读出全部字节。zip 条目坏了抛 [ArchiveException]，文件读不了抛
  /// [FileSystemException]。
  Uint8List readBytes();
}

class ZipExternalReaderBackupEntry implements ExternalReaderBackupEntry {
  const ZipExternalReaderBackupEntry(this.file);

  final ArchiveFile file;

  @override
  int get size => file.size;

  @override
  Uint8List readBytes() {
    final Object content = file.content as Object;
    return content is Uint8List
        ? content
        : Uint8List.fromList(content as List<int>);
  }
}

class FileExternalReaderBackupEntry implements ExternalReaderBackupEntry {
  const FileExternalReaderBackupEntry(this.file);

  final File file;

  @override
  int get size => file.lengthSync();

  @override
  Uint8List readBytes() => file.readAsBytesSync();
}

/// Hoshi 的书签：`chapterIndex` 是 spine 下标，`progress` 是章内 0..1，
/// `characterCount` 是全书绝对字符偏移（≈ ッツ `exploredCharCount`）。
class ExternalReaderBookmark {
  const ExternalReaderBookmark({
    required this.chapterIndex,
    required this.progress,
    required this.characterCount,
    required this.lastModifiedAt,
  });

  final int chapterIndex;
  final double progress;
  final int characterCount;

  /// unix 毫秒；Hoshi 没写 `lastModified` 时为 null。
  final int? lastModifiedAt;
}

/// `bookinfo.json` 里的一章：键是 manifest 路径（相对 OPF 目录），`currentTotal`
/// 是本章起点的全书字符偏移。
class ExternalReaderChapterSpan {
  const ExternalReaderChapterSpan({
    required this.manifestPath,
    required this.spineIndex,
    required this.currentTotal,
    required this.chapterCount,
    this.manifestId,
  });

  final String manifestPath;

  /// 原书 OPF manifest 里这一章的 id（ッツ 的 section 键 `ttu-<id>` 去掉前缀）。
  /// 比路径更稳：ッツ 不记原路径，库里的原版 EPUB 仍按 id 对得上。Hoshi 不给，null。
  final String? manifestId;
  final int? spineIndex;
  final int currentTotal;
  final int chapterCount;
}

class ExternalReaderBookInfo {
  const ExternalReaderBookInfo({
    required this.characterCount,
    required this.chapters,
  });

  final int characterCount;
  final List<ExternalReaderChapterSpan> chapters;
}

/// iOS 版 `statistics.json` 的一次阅读会话（会话 map 形态）。
class ExternalReaderSession {
  const ExternalReaderSession({
    required this.id,
    required this.modifiedAt,
    required this.startedAt,
    required this.endedAt,
    required this.charactersRead,
    required this.readingTimeSec,
  });

  final String id;

  /// unix 毫秒；缺失为 0。
  final int modifiedAt;
  final int startedAt;
  final int endedAt;
  final int charactersRead;
  final double readingTimeSec;
}

/// 一本书的内容在备份里的哪个条目、是什么形态。
sealed class ExternalReaderBookContent {
  const ExternalReaderBookContent(this.entryName);

  /// 备份内路径（正斜杠）。
  final String entryName;
}

/// 原始 `.epub`（Hoshi）：原样交给 EPUB 导入器。
final class ExternalReaderEpubContent extends ExternalReaderBookContent {
  const ExternalReaderEpubContent(super.entryName);
}

/// ッツ 的 `bookdata_*.zip`：ッツ 不保留原 EPUB，导入时由
/// `rebuildTtuBookAsEpub` 按它存的整书 HTML 重建成 EPUB 再导入。
final class ExternalReaderTtuBookContent extends ExternalReaderBookContent {
  const ExternalReaderTtuBookContent(super.entryName, {required this.version});

  /// 文件名里的 `lastBookModified`（unix 毫秒），进重建书的 `dc:identifier`。
  final int version;
}

/// 有声书播放位置（ッツ `audioBook_1_6_*.json`）。备份里没有音频本身，只有
/// 位置：以后给这本书挂上同一份有声书时从这里接着听。
class ExternalReaderAudioPosition {
  const ExternalReaderAudioPosition({
    required this.positionMs,
    required this.modifiedAt,
  });

  final int positionMs;

  /// unix 毫秒；落地按「来源更新才写」比较。
  final int modifiedAt;
}

/// 备份里的一本书（或 `statistics_archive/` 里一本已删书的统计）。
class ExternalReaderBook {
  const ExternalReaderBook({
    required this.directory,
    required this.title,
    required this.author,
    required this.renamedTitle,
    required this.lastAccessAt,
    required this.content,
    required this.bookmark,
    required this.bookInfo,
    required this.sessions,
    required this.dailyRecords,
    required this.isArchived,
    required this.problems,
    this.completedAt,
    this.audioPosition,
  });

  /// zip 内的目录路径（正斜杠、无尾斜杠），报告与定位用。
  final String directory;

  /// Hoshi 记录的原始书名（`metadata.title`，缺失时退回目录名）。
  final String title;
  final String? author;
  final String? renamedTitle;

  /// unix 毫秒；缺失为 null。
  final int? lastAccessAt;

  /// 书内容所在的条目；已删书 / 只有统计的书 / 老版本解压树形态为 null。
  final ExternalReaderBookContent? content;
  final ExternalReaderBookmark? bookmark;
  final ExternalReaderBookInfo? bookInfo;

  /// iOS 会话形态统计（已剔除 `value: null` 的删除标记）。
  final List<ExternalReaderSession> sessions;

  /// ッツ日记录形态统计（Android / 旧 iOS），已按 dateKey 去重（取
  /// `lastStatisticModified` 大者）。
  final List<TtuStatistics> dailyRecords;

  /// 来自 `statistics_archive/`：Hoshi 里已删掉的书，只剩统计。
  final bool isArchived;

  /// 读这本书时遇到的非致命问题（坏 JSON 等），进导入报告。
  final List<String> problems;

  /// 来源明确记下「读完」的时刻（unix 毫秒）：ッツ 统计里 `completedBook` 那条的
  /// `lastStatisticModified`。Hoshi 不记，null（Hoshi 的读完由书签位置推）。
  final int? completedAt;

  final ExternalReaderAudioPosition? audioPosition;

  /// 导入时要由 ッツ 存档重建（库里没有这本时才真的重建）。
  bool get isTtuRebuild => content is ExternalReaderTtuBookContent;

  bool get hasStatistics => sessions.isNotEmpty || dailyRecords.isNotEmpty;
}

class ExternalReaderBackup {
  const ExternalReaderBackup({
    required this.kind,
    required this.archivePath,
    required this.books,
  });

  final ExternalReaderBackupKind kind;

  /// 备份 zip 的路径，或解压后的备份文件夹的路径。
  final String archivePath;
  final List<ExternalReaderBook> books;
}

/// 备份文件本身读不了（不是 zip / 里面一本书都没有）。
class ExternalReaderBackupFormatException implements Exception {
  const ExternalReaderBackupFormatException(this.message);

  final String message;

  @override
  String toString() => 'ExternalReaderBackupFormatException($message)';
}
