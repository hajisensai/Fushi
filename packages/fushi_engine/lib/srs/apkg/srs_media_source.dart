/// 导入来源里的媒体文件从哪里读：.apkg / .colpkg 文件里的 zip 条目、本机 Anki 的平铺媒体目录，
/// 或（只有测试用的 [SrsAnkiPackage.open]）内存里解开的包。
///
/// 可发送：只带路径 / 条目表 / 字节，不带打开的文件句柄。导入时媒体的读、解压、zstd、哈希在
/// 后台 worker 里做（[SrsMediaLoader]，BUG-5752），worker 自己 [openReader] 开一个同步读取器；
/// 调用方 isolate 上只剩 [read] 这条异步路径，给少量小文件（共享样式）用。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'package:fushi_engine/srs/apkg/anki_collection_snapshot.dart'
    show isSafeAnkiMediaName;
import 'package:fushi_engine/srs/apkg/srs_anki_package.dart';
import 'package:fushi_engine/srs/apkg/srs_zip_file_reader.dart';

/// 媒体条目的来源。条目名见 [SrsAnkiPackage.mediaIndex] 的值。
sealed class SrsMediaSource {
  const SrsMediaSource();

  /// 异步读一个条目的原始字节（可能是 zstd 帧，见 [srsDecodeMediaEntry]）；没有这个条目返回 null。
  Future<Uint8List?> read(String entry);

  /// 同步读取器：只在后台 isolate 里用，用完 [SrsMediaReader.close]。
  SrsMediaReader openReader();
}

/// 同步读条目的读取器（持有文件句柄，不可发送）。
abstract interface class SrsMediaReader {
  /// 同 [SrsMediaSource.read]，同步。
  Uint8List? readSync(String entry);

  void close();
}

/// .apkg / .colpkg 文件里的 zip 条目（[index] 来自中央目录，见 [srsReadZipIndex]）。
final class SrsZipMediaSource extends SrsMediaSource {
  const SrsZipMediaSource(this.path, this.index);

  final String path;
  final Map<String, SrsZipEntry> index;

  @override
  Future<Uint8List?> read(String entry) async {
    final SrsZipEntry? e = index[entry];
    if (e == null) return null;
    try {
      return await srsReadZipEntry(path, e);
    } on SrsZipFormatException catch (err) {
      throw SrsImportException(SrsImportException.corrupt, err.message);
    }
  }

  @override
  SrsMediaReader openReader() => _ZipReader(this);
}

final class _ZipReader implements SrsMediaReader {
  _ZipReader(this._source);

  final SrsZipMediaSource _source;

  /// 第一次读时才开（没有媒体要读的 worker 不占句柄）。
  RandomAccessFile? _raf;

  @override
  Uint8List? readSync(String entry) {
    final SrsZipEntry? e = _source.index[entry];
    if (e == null) return null;
    try {
      return srsReadZipEntrySync(_raf ??= File(_source.path).openSync(), e);
    } on SrsZipFormatException catch (err) {
      throw SrsImportException(SrsImportException.corrupt, err.message);
    }
  }

  @override
  void close() {
    _raf?.closeSync();
    _raf = null;
  }
}

/// 本机 Anki 的平铺媒体目录（`collection.media`），只读；条目名就是文件名。
///
/// 名字必须是单层文件名（[isSafeAnkiMediaName]）：字段里的引用来自来源集合，不能让它读到
/// 媒体目录以外的文件。
final class SrsFolderMediaSource extends SrsMediaSource {
  const SrsFolderMediaSource(this.directory);

  final String directory;

  File? _fileOf(String entry) =>
      isSafeAnkiMediaName(entry) ? File(p.join(directory, entry)) : null;

  @override
  Future<Uint8List?> read(String entry) async {
    final File? f = _fileOf(entry);
    if (f == null || !await f.exists()) return null;
    return f.readAsBytes();
  }

  @override
  SrsMediaReader openReader() => _FolderReader(this);
}

final class _FolderReader implements SrsMediaReader {
  _FolderReader(this._source);

  final SrsFolderMediaSource _source;

  @override
  Uint8List? readSync(String entry) {
    final File? f = _source._fileOf(entry);
    if (f == null || !f.existsSync()) return null;
    return f.readAsBytesSync();
  }

  @override
  void close() {}
}

/// 内存里解开的包（[SrsAnkiPackage.open]，只有测试与小包检查用）：条目名 → 原始字节。
final class SrsMemoryMediaSource extends SrsMediaSource
    implements SrsMediaReader {
  const SrsMemoryMediaSource(this.entries);

  final Map<String, Uint8List> entries;

  @override
  Future<Uint8List?> read(String entry) async => entries[entry];

  @override
  Uint8List? readSync(String entry) => entries[entry];

  @override
  SrsMediaReader openReader() => this;

  @override
  void close() {}
}

/// 条目原始字节 → 媒体文件内容：新格式包里的媒体是 zstd 帧，解开；不是 zstd 帧原样返回。
/// zstd 数据坏了按包损坏报错。[name] 只用于报错信息。
Uint8List srsDecodeMediaEntry(String name, Uint8List raw, SrsZstdDecoder zstd) {
  if (!srsIsZstdFrame(raw)) return raw;
  final Uint8List? out = zstd(raw);
  if (out == null) {
    throw SrsImportException(
      SrsImportException.corrupt,
      'media "$name": invalid zstd data',
    );
  }
  return out;
}
