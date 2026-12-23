import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:fushi/src/sync/external_reader_import/external_reader_backup.dart';
import 'package:fushi/src/sync/external_reader_import/hoshi_backup_books.dart';
import 'package:fushi/src/sync/external_reader_import/ttu_export_books.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart';
import 'package:path/path.dart' as p;

/// 扫描一份第三方阅读器备份：zip 文件（Hoshi `Books_*.hoshi`、ッツ
/// `ttu-reader-export-*.zip`），或解压 / 从云盘下载下来的同一棵目录。
///
/// 按内容认来源，不看扩展名：有 `metadata.json` 书目录的是 Hoshi，有
/// `bookdata_1_6_*` / `progress_1_6_*` / `statistics_1_6_*` 的是 ッツ。只读中央
/// 目录和各书的小 JSON，书本体留到导入时按条目读取。在后台 isolate 里跑。
Future<ExternalReaderBackup> scanExternalReaderBackup(String path) =>
    runIsolateWithRoots(() => scanExternalReaderBackupSync(path));

/// [scanExternalReaderBackup] 的同步实现（测试与 isolate 共用）。
ExternalReaderBackup scanExternalReaderBackupSync(String path) {
  if (FileSystemEntity.isDirectorySync(path)) {
    return _scan(path, _directoryEntries(Directory(path)));
  }
  final InputFileStream input = InputFileStream(path);
  try {
    final Archive archive;
    try {
      // verify 必须保持 false：true 会把每个条目都解压一遍算 CRC。
      archive = ZipDecoder().decodeBuffer(input);
    } catch (e) {
      throw ExternalReaderBackupFormatException('not a zip archive: $e');
    }
    return _scan(path, <String, ExternalReaderBackupEntry>{
      for (final ArchiveFile file in archive.files)
        if (file.isFile && _keep(_normalizeEntryName(file.name)))
          _normalizeEntryName(file.name): ZipExternalReaderBackupEntry(file),
    });
  } finally {
    input.closeSync();
  }
}

ExternalReaderBackup _scan(
  String path,
  Map<String, ExternalReaderBackupEntry> filesByName,
) {
  final bool isHoshi = filesByName.keys.any(
    (String name) => p.posix.basename(name) == 'metadata.json',
  );
  if (isHoshi) {
    final List<ExternalReaderBook> books = readHoshi(filesByName);
    if (books.isEmpty) {
      throw const ExternalReaderBackupFormatException('no books found');
    }
    return ExternalReaderBackup(
      kind: ExternalReaderBackupKind.hoshi,
      archivePath: path,
      books: books,
    );
  }
  if (looksLikeTtuExport(filesByName.keys)) {
    final ({List<ExternalReaderBook> books, List<String> unsupported}) ttu =
        readTtuExportBooks(filesByName);
    if (ttu.books.isEmpty) {
      throw ExternalReaderBackupFormatException(
        ttu.unsupported.isEmpty
            ? 'no books found'
            : 'unsupported ッツ export version '
                  '(${p.posix.basename(ttu.unsupported.first)})',
      );
    }
    return ExternalReaderBackup(
      kind: ExternalReaderBackupKind.ttu,
      archivePath: path,
      books: ttu.books,
    );
  }
  throw const ExternalReaderBackupFormatException('no books found');
}

Map<String, ExternalReaderBackupEntry> _directoryEntries(Directory root) {
  final Map<String, ExternalReaderBackupEntry> out =
      <String, ExternalReaderBackupEntry>{};
  for (final FileSystemEntity entity in listTreeSync(root.path)) {
    if (entity is! File) continue;
    final String name = _normalizeEntryName(
      p.relative(entity.path, from: root.path),
    );
    if (_keep(name)) out[name] = FileExternalReaderBackupEntry(entity);
  }
  return out;
}

/// 备份里 [entryName] 这个条目的全部字节（后台 isolate）。ッツ 的 bookdata zip
/// 只有几 MB，导入时整个读进内存再解。
Future<Uint8List> readExternalReaderBackupEntry({
  required String archivePath,
  required String entryName,
}) => runIsolateWithRoots(
  () => readExternalReaderBackupEntrySync(
    archivePath: archivePath,
    entryName: entryName,
  ),
);

Uint8List readExternalReaderBackupEntrySync({
  required String archivePath,
  required String entryName,
}) {
  if (FileSystemEntity.isDirectorySync(archivePath)) {
    return _directoryFile(archivePath, entryName).readAsBytesSync();
  }
  final InputFileStream input = InputFileStream(archivePath);
  try {
    return ZipExternalReaderBackupEntry(
      _zipEntry(ZipDecoder().decodeBuffer(input), entryName),
    ).readBytes();
  } finally {
    input.closeSync();
  }
}

/// 把备份里 [entryName] 这个条目落到 [outPath]（后台 isolate）。导入时一本
/// 一本调用：内存峰值是单本 epub 的大小，与 `EpubParser` 读整本进内存同量级。
Future<void> extractExternalReaderBackupEntry({
  required String archivePath,
  required String entryName,
  required String outPath,
}) => runIsolateWithRoots(() {
  File(outPath).parent.createSync(recursive: true);
  if (FileSystemEntity.isDirectorySync(archivePath)) {
    _directoryFile(archivePath, entryName).copySync(outPath);
    return;
  }
  final InputFileStream input = InputFileStream(archivePath);
  try {
    final ArchiveFile match = _zipEntry(
      ZipDecoder().decodeBuffer(input),
      entryName,
    );
    final OutputFileStream output = OutputFileStream(outPath);
    try {
      writeZipEntryStreaming(match, output);
    } finally {
      output.closeSync();
    }
  } finally {
    input.closeSync();
  }
});

ArchiveFile _zipEntry(Archive archive, String entryName) {
  for (final ArchiveFile file in archive.files) {
    if (file.isFile && _normalizeEntryName(file.name) == entryName) return file;
  }
  throw ExternalReaderBackupFormatException('missing entry $entryName');
}

/// [entryName] 在备份目录里对应的文件；名字逃出目录（`..`）按缺条目处理。
File _directoryFile(String root, String entryName) {
  final String full = p.normalize(p.join(root, entryName));
  if (!p.isWithin(p.normalize(root), full) || !File(full).existsSync()) {
    throw ExternalReaderBackupFormatException('missing entry $entryName');
  }
  return File(full);
}

String _normalizeEntryName(String raw) {
  String name = raw.replaceAll('\\', '/');
  while (name.startsWith('/')) {
    name = name.substring(1);
  }
  if (name.endsWith('/')) name = name.substring(0, name.length - 1);
  return name;
}

/// macOS 压缩器塞进来的 `__MACOSX/`、任何以 `.` 开头的段（`.sync.json`、
/// `.DS_Store`）都不是书的数据。
bool _keep(String name) {
  if (name.isEmpty) return false;
  for (final String segment in name.split('/')) {
    if (segment == '__MACOSX' || segment.startsWith('.')) return false;
  }
  return true;
}
