import 'package:fushi/src/sync/external_reader_import/external_reader_backup.dart';
import 'package:fushi/src/sync/external_reader_import/hoshi_backup_books.dart'
    show parseExternalReaderDailyRecords, readExternalReaderJson;
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi_engine/sync/ttu_models.dart';
import 'package:path/path.dart' as p;

/// A ッツ per-book file: `<type>_<major>_<minor>_<fields>.<ext>`.
final RegExp _ttuFileName = RegExp(
  r'^(bookdata|progress|statistics|audioBook)_(\d+)_(\d+)_(.+)\.(zip|json)$',
);

/// The only ッツ file schema this reader understands (`dbVersion` 6 of ッツ's
/// export, the same `_1_6_` marker its cloud sync writes).
const String _kSupportedTtuVersion = '1_6';

/// [filesByName] (backup paths with forward slashes) holds ッツ book folders.
bool looksLikeTtuExport(Iterable<String> names) =>
    names.any((String name) => _ttuFileName.hasMatch(p.posix.basename(name)));

/// The books of a ッツ export (`ttu-reader-export-*.zip`) or of its cloud sync
/// folder (`ttu-reader-data/`): one folder per book, named
/// `sanitizeTtuFilename(title)`, holding
///
/// - `bookdata_1_6_<chars>_<lastBookModified>_<lastBookOpen>.zip` — the book
///   (no EPUB: rebuilt at import time, see `rebuildTtuBookAsEpub`);
/// - `progress_1_6_<modified>_<progress>.json` — [TtuProgress];
/// - `statistics_1_6_<…>.json` — a [TtuStatistics] list (one record per day;
///   the day the book was finished carries `completedBook`);
/// - `audioBook_1_6_<modified>_<position>.json` — [TtuAudioBook];
/// - `cover_1_6.<ext>` (ignored: the bookdata zip has the same cover).
///
/// Only the small JSON files are read here; bookdata stays in the backup until
/// the import. Files of another schema version are reported in [unsupported]
/// and skipped.
({List<ExternalReaderBook> books, List<String> unsupported}) readTtuExportBooks(
  Map<String, ExternalReaderBackupEntry> filesByName,
) {
  final Map<String, List<String>> byDirectory = <String, List<String>>{};
  final List<String> unsupported = <String>[];
  for (final String name in filesByName.keys) {
    final RegExpMatch? m = _ttuFileName.firstMatch(p.posix.basename(name));
    if (m == null) continue;
    if ('${m[2]}_${m[3]}' != _kSupportedTtuVersion) {
      unsupported.add(name);
      continue;
    }
    byDirectory.putIfAbsent(p.posix.dirname(name), () => <String>[]).add(name);
  }
  final List<String> directories = byDirectory.keys.toList()..sort();
  final List<ExternalReaderBook> books = <ExternalReaderBook>[];
  for (final String directory in directories) {
    final ExternalReaderBook? book = _readBook(
      directory,
      byDirectory[directory]!,
      filesByName,
    );
    if (book != null) books.add(book);
  }
  return (books: books, unsupported: unsupported);
}

ExternalReaderBook? _readBook(
  String directory,
  List<String> names,
  Map<String, ExternalReaderBackupEntry> filesByName,
) {
  final List<String> problems = <String>[];
  String type(String name) =>
      _ttuFileName.firstMatch(p.posix.basename(name))![1]!;
  List<String> fields(String name) =>
      _ttuFileName.firstMatch(p.posix.basename(name))![4]!.split('_');

  // bookdata: the newest by lastBookModified (a cloud folder can hold leftovers).
  String? bookdata;
  int bookdataModified = -1;
  int? bookCharacters;
  int? lastOpenAt;
  for (final String name in names.where((String n) => type(n) == 'bookdata')) {
    final List<String> f = fields(name);
    final int modified = f.length > 1 ? int.tryParse(f[1]) ?? 0 : 0;
    if (modified <= bookdataModified) continue;
    bookdata = name;
    bookdataModified = modified;
    bookCharacters = int.tryParse(f.first);
    lastOpenAt = f.length > 2 ? int.tryParse(f[2]) : null;
  }

  TtuProgress? progress;
  for (final String name in names.where((String n) => type(n) == 'progress')) {
    final Object? json = readExternalReaderJson(
      filesByName[name],
      p.posix.basename(name),
      problems,
    );
    if (json is! Map) continue;
    final TtuProgress candidate = TtuProgress.fromJson(
      Map<String, dynamic>.from(json),
    );
    if (progress == null ||
        candidate.lastBookmarkModified > progress.lastBookmarkModified) {
      progress = candidate;
    }
  }

  final List<Object?> rawRecords = <Object?>[];
  for (final String name in names.where(
    (String n) => type(n) == 'statistics',
  )) {
    final Object? json = readExternalReaderJson(
      filesByName[name],
      p.posix.basename(name),
      problems,
    );
    if (json is List) rawRecords.addAll(json);
  }
  final List<TtuStatistics> dailyRecords = parseExternalReaderDailyRecords(
    rawRecords,
  );
  int? completedAt;
  for (final Object? raw in rawRecords) {
    if (raw is! Map) continue;
    final TtuStatistics record = TtuStatistics.fromJson(
      Map<String, dynamic>.from(raw),
    );
    if (!record.marksBookCompleted) continue;
    final int at =
        (record.completedData?['lastStatisticModified'] as num?)?.toInt() ??
        record.lastStatisticModified;
    if (at > 0 && (completedAt == null || at < completedAt)) completedAt = at;
  }

  ExternalReaderAudioPosition? audio;
  for (final String name in names.where((String n) => type(n) == 'audioBook')) {
    final Object? json = readExternalReaderJson(
      filesByName[name],
      p.posix.basename(name),
      problems,
    );
    if (json is! Map) continue;
    final TtuAudioBook book = TtuAudioBook.fromJson(
      Map<String, dynamic>.from(json),
    );
    if (book.playbackPositionSec <= 0) continue;
    if (audio == null || book.lastAudioBookModified > audio.modifiedAt) {
      audio = ExternalReaderAudioPosition(
        positionMs: (book.playbackPositionSec * 1000).round(),
        modifiedAt: book.lastAudioBookModified,
      );
    }
  }

  final String folder = directory == '.' ? '' : p.posix.basename(directory);
  final String title = folder.isNotEmpty
      ? unsanitizeTtuFilename(folder)
      : (dailyRecords.isNotEmpty ? dailyRecords.first.title : '');
  if (title.trim().isEmpty) return null;
  if (bookdata == null &&
      progress == null &&
      dailyRecords.isEmpty &&
      audio == null) {
    return null;
  }

  // ッツ's total characters: exact from the bookdata name; else implied by
  // the progress fraction. Chapter spans come from the bookdata at import time.
  final int sourceTotal =
      bookCharacters ??
      (progress != null && progress.progress > 0
          ? (progress.exploredCharCount / progress.progress).round()
          : 0);
  return ExternalReaderBook(
    directory: directory,
    title: title,
    author: null,
    renamedTitle: null,
    lastAccessAt: lastOpenAt != null && lastOpenAt > 0 ? lastOpenAt : null,
    content: bookdata == null
        ? null
        : ExternalReaderTtuBookContent(bookdata, version: bookdataModified),
    bookmark: progress == null
        ? null
        : ExternalReaderBookmark(
            // ッツ keeps no chapter index: the span is found by character
            // offset (see mapExternalReaderBookmark).
            chapterIndex: -1,
            progress: 0,
            characterCount: progress.exploredCharCount,
            lastModifiedAt: progress.lastBookmarkModified > 0
                ? progress.lastBookmarkModified
                : null,
          ),
    bookInfo: sourceTotal > 0
        ? ExternalReaderBookInfo(
            characterCount: sourceTotal,
            chapters: const <ExternalReaderChapterSpan>[],
          )
        : null,
    sessions: const <ExternalReaderSession>[],
    dailyRecords: dailyRecords,
    isArchived: false,
    problems: problems,
    completedAt: completedAt,
    audioPosition: audio,
  );
}
