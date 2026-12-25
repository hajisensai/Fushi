/// zip 读写的原生 zlib 通道：解压与压缩都走 `dart:io` 的 [ZLibCodec]
/// （`raw: true` = 无 zlib/gzip 头，正是 zip 条目的编码），按 4 MB 分块流式。
///
/// 为什么不用 archive 3.6.1 自带的路径：
/// - `Inflate.stream(raw, OutputFileStream)`（以及 `ArchiveFile.decompress(out)`）
///   是纯 Dart，每个 LZ77 回溯引用都要经 `OutputFileStream.subset` 去 flush +
///   seek + 读文件，实测 1.13 MB/s。
/// - `ArchiveFile.writeContent(out)` / `.content` 虽然在 IO 平台上用的是原生
///   zlib，但会把**整个条目**解压进内存（`ZipFile.content` → `inflateBuffer`）
///   才落盘，几百 MB 的条目在移动端直接 OOM。
/// - `ZipEncoder` / `ZipFileEncoder`（level ≠ STORE）用纯 Dart `Deflate`，并且
///   先把整个文件 `toUint8List()` 再压缩。
/// - `ZipFileEncoder.addFile(..., STORE)` 虽然真流式，但 CRC-32 由 archive 自己的
///   纯 Dart `getCrc32` 逐字节算；[addFileStored] 换成 Rust 的 [ffcCrc32FileSync]。
///
/// 本文件的函数只消费条目的原始压缩窗口 [ArchiveFile.rawContent]，内存峰值是
/// 一个读块（解压），或一个读块 + 至多 [kNativeZipInMemoryDeflateBytes] 的压缩结果（压缩；
/// 更大的文件把压缩结果流式写进临时文件，再从临时文件流式拷进 zip）。
library;

import 'dart:convert' show utf8;
import 'dart:io'
    show
        Directory,
        File,
        FileMode,
        FileSystemEntity,
        FileSystemException,
        RandomAccessFile;
import 'dart:io' as io show ZLibCodec, ZLibOption;
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_core/fushi_core.dart'
    show fnv1a32Hex, scratchSessionDirectory;
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:fushi_engine/utils/misc/atomic_text_file.dart'
    show replaceFileAtomicallySync;
import 'package:path/path.dart' as p;

/// 读 / 写的分块大小：每块的堆峰值。
const int kNativeZipChunkBytes = 4 * 1024 * 1024;

/// [addFileNativeDeflate] 在内存里攒压缩结果的上限（按源文件大小判）：不超过它的文件压缩结果
/// 直接留在内存（小文件不值得落临时文件）；更大的把压缩结果流式写进临时文件，内存峰值有界。
const int kNativeZipInMemoryDeflateBytes = 16 * 1024 * 1024;

/// 已经是压缩格式的扩展名：再 deflate 只浪费 CPU，直接 STORE。
const Set<String> kAlreadyCompressedExtensions = <String>{
  '.jpg', '.jpeg', '.png', '.webp', '.gif', '.avif', '.heic', '.jxl', //
  '.mp3', '.m4a', '.m4b', '.aac', '.ogg', '.oga', '.opus', '.flac', //
  '.mp4', '.m4v', '.mkv', '.webm', //
  '.zip', '.gz', '.7z', '.rar', '.xz', '.bz2', '.zst', '.cbz', '.epub', //
  '.woff', '.woff2',
};

/// 把 [raw] 从头读完，按 [kNativeZipChunkBytes] 分块交给 [onChunk]。
///
/// 读前先 `reset()`：条目的原始窗口可能已被读过（例如先 `.content` 再落盘），
/// 不复位会从中间开始读出截断的数据。
void forEachRawZipChunk(
  InputStreamBase raw,
  void Function(Uint8List bytes) onChunk,
) {
  raw.reset();
  final int total = raw.length;
  int read = 0;
  while (read < total) {
    final int want = (total - read) < kNativeZipChunkBytes
        ? (total - read)
        : kNativeZipChunkBytes;
    final Uint8List bytes = raw.readBytes(want).toUint8List();
    if (bytes.isEmpty) break;
    onChunk(bytes);
    read += bytes.length;
  }
}

/// 用原生 zlib 解压原始 DEFLATE 流 [raw]，每产出一块解压数据调用一次 [onChunk]。
///
/// 压缩数据损坏时 `dart:io` 抛 [FormatException]；但**截断**的流（缺尾块）
/// `dart:io` 不报错、只产出前半段（实测），所以条目级的完整性由
/// [writeZipEntryStreaming] 按中央目录记录的解压后大小核对。
void inflateRawDeflate(
  InputStreamBase raw,
  void Function(List<int> chunk) onChunk,
) {
  final Sink<List<int>> inflater = io.ZLibCodec(
    raw: true,
  ).decoder.startChunkedConversion(_CallbackSink(onChunk));
  forEachRawZipChunk(raw, inflater.add);
  inflater.close();
}

/// 把一个 zip 条目流式写进 [out]，返回写出的解压后字节数。
///
/// - STORE：原始窗口即解压后数据，分块拷贝；
/// - DEFLATE：[inflateRawDeflate] 原生分块解压；
/// - 其它（bzip2 等，本仓自己的包不产出）：退回 archive 的 `writeContent`，
///   正确但会整条目入内存。
///
/// [onBytes] 每写出一块回报该块的（解压后）字节数，供进度条持续推进。
///
/// [verifyCrc32] 为 true 时边写边用 Rust 的 [ffcCrc32] 续算（每块一次 FFI），写完与
/// 条目头的 CRC-32 核对，不符抛 [FormatException]——等价于 archive 的
/// `verify: true`，但不必先把条目整个解进内存。
///
/// 不能用 `ArchiveFile.decompress(out)`：`ZipDecoder` 解出的条目 `_content` 是
/// `ZipFile`（非 null），`decompress(out)` 直接 no-op、写出 0 字节。
int writeZipEntryStreaming(
  ArchiveFile file,
  OutputStreamBase out, {
  void Function(int bytes)? onBytes,
  bool verifyCrc32 = false,
  ZipExtractionCap? cap,
}) {
  final InputStreamBase? raw = file.rawContent;
  final bool streamable =
      raw != null &&
      (file.compressionType == ArchiveFile.STORE ||
          file.compressionType == ArchiveFile.DEFLATE);
  if (cap != null) {
    // 退回 archive `writeContent` 的那条路会把整条解进内存、且只受声明大小约束，
    // 封顶无从谈起：带上限时不收（与漫画 ZIP 分支对未知压缩方法的处理一致）。
    if (!streamable) {
      throw FormatException(
        'zip entry ${file.name}: unsupported compression method '
        '${file.compressionType}',
      );
    }
    cap._checkDeclared(file);
  }
  int written = 0;
  int crc = 0;
  void write(List<int> chunk) {
    if (chunk.isEmpty) return;
    // 先查上限再写：超限的那一块不落盘，炸弹在越过声明大小 / 上限的那一片当场中止，
    // 而不是解完再按大小不符报错（那时磁盘可能已经写满）。
    cap?._checkProduced(file, written + chunk.length);
    if (verifyCrc32) crc = ffcCrc32(chunk, crc);
    out.writeBytes(chunk);
    written += chunk.length;
    onBytes?.call(chunk.length);
  }

  if (raw != null && file.compressionType == ArchiveFile.STORE) {
    forEachRawZipChunk(raw, write);
    _checkEntrySize(file, written);
  } else if (raw != null && file.compressionType == ArchiveFile.DEFLATE) {
    inflateRawDeflate(raw, write);
    _checkEntrySize(file, written);
  } else {
    final Object? content = file.content;
    if (verifyCrc32 && content is List<int>) crc = ffcCrc32(content, crc);
    file.writeContent(out);
    written = file.size;
    onBytes?.call(file.size);
  }
  if (verifyCrc32 && crc != file.crc32) {
    throw FormatException('Invalid CRC for file in archive: ${file.name}');
  }
  cap?._expandedBytes += written;
  return written;
}

/// 按**实际解出**的字节给一次解压封顶（可选，默认不封顶）。
///
/// 一个实例对应一次解压（跨条目累计）：
/// * 条目声明大小超过 [maxEntryBytes]、或累计声明超过 [maxTotalBytes]，开解之前就拒；
/// * 解的过程中，实际字节一越过该条目的声明大小就按损坏中止（[FormatException]）——
///   声明可以谎报，没有这一条，1 KB 声明的条目能先往盘上写几 GB 再被大小核对拦下；
/// * 实际字节越过 [maxEntryBytes] / [maxTotalBytes] 抛 [ZipExtractionLimitException]。
///
/// 漫画导入的纯图 EPUB 分支用它，与 ZIP 分支（`MangaArchiveExtractionLimits`）同一
/// 套口径；小说导入与同步包不传，行为不变。
class ZipExtractionCap {
  ZipExtractionCap({required this.maxTotalBytes, required this.maxEntryBytes});

  /// 这次解压所有条目实际解出字节的总和上限。
  final int maxTotalBytes;

  /// 单个条目实际解出字节的上限。
  final int maxEntryBytes;

  int _expandedBytes = 0;

  /// 到目前为止已经完整解出的字节数。
  int get expandedBytes => _expandedBytes;

  void _checkDeclared(ArchiveFile file) {
    if (file.size > maxEntryBytes) {
      throw ZipExtractionLimitException(
        'zip entry ${file.name} declares ${file.size} bytes, '
        'limit $maxEntryBytes',
      );
    }
    if (_expandedBytes + file.size > maxTotalBytes) {
      throw ZipExtractionLimitException(
        'zip expands beyond $maxTotalBytes bytes',
      );
    }
  }

  void _checkProduced(ArchiveFile file, int produced) {
    if (produced > file.size) {
      throw FormatException(
        'zip entry ${file.name}: expands beyond its declared '
        '${file.size} bytes',
      );
    }
    if (produced > maxEntryBytes) {
      throw ZipExtractionLimitException(
        'zip entry ${file.name} expands beyond $maxEntryBytes bytes',
      );
    }
    if (_expandedBytes + produced > maxTotalBytes) {
      throw ZipExtractionLimitException(
        'zip expands beyond $maxTotalBytes bytes',
      );
    }
  }
}

/// [ZipExtractionCap] 的上限被突破。不是 [FormatException]：包本身未必坏，只是超出了
/// 调用方愿意解出的量，调用方要把它和「损坏」分开报。
class ZipExtractionLimitException implements Exception {
  const ZipExtractionLimitException(this.message);

  final String message;

  @override
  String toString() => 'ZipExtractionLimitException: $message';
}

/// 写出字节数必须等于条目头记录的解压后大小：截断的 DEFLATE 流 `dart:io` 不报错，
/// 不核对就会把半截文件当成功落盘。
void _checkEntrySize(ArchiveFile file, int written) {
  if (written != file.size) {
    throw FormatException(
      'zip entry ${file.name}: wrote $written bytes, header says ${file.size}',
    );
  }
}

/// [destPath] 还没解完时内容所在的同目录暂存文件。名字固定（同一个目标每次都一样）：上次
/// 解到一半进程被杀留下的那份会被下一次覆盖，几 GB 的残留不会越积越多。只取短哈希、不接在
/// 原名后面：原名已经接近文件名长度上限时，加后缀就建不出来了。
String zipEntryStagingPath(String destPath) => p.join(
  p.dirname(destPath),
  '.part-${fnv1a32Hex(utf8.encode(p.basename(destPath)))}',
);

/// 把 [file] 流式解压到磁盘 [destPath]（父目录自动创建）。返回写出的字节数。
///
/// 先写 [zipEntryStagingPath]，写完、核对过大小才改名成 [destPath]：中途出错或进程被杀时
/// [destPath] 保持原样（不存在，或仍是旧文件）。直接写最终路径会留下半截文件，而「同名已
/// 存在就跳过」的恢复 / 续传把它当成好的，坏文件从此修不好（BUG-6481）。
int extractZipEntryToFile(
  ArchiveFile file,
  String destPath, {
  void Function(int bytes)? onBytes,
  bool verifyCrc32 = false,
  ZipExtractionCap? cap,
}) {
  File(destPath).parent.createSync(recursive: true);
  final File staged = File(zipEntryStagingPath(destPath));
  try {
    final OutputFileStream out = OutputFileStream(staged.path);
    final int written;
    try {
      written = writeZipEntryStreaming(
        file,
        out,
        onBytes: onBytes,
        verifyCrc32: verifyCrc32,
        cap: cap,
      );
    } finally {
      out.closeSync();
    }
    replaceFileAtomicallySync(staged, File(destPath));
    return written;
  } on Object {
    try {
      if (staged.existsSync()) staged.deleteSync();
    } on FileSystemException {
      // 删不掉就留着，下次解同一个目标会覆盖它；要抛出去的是上面真正的错误。
    }
    rethrow;
  }
}

/// [entryName] 落在 [outputDir] 下的目标路径；越界（zip-slip）返回 null。
String? zipEntryOutputPath(String outputDir, String entryName) {
  final String target = p.normalize(p.join(outputDir, p.normalize(entryName)));
  if (!p.isWithin(p.canonicalize(outputDir), p.canonicalize(target))) {
    return null;
  }
  return target;
}

/// 读 zip 的中央目录（[ZipDecoder.decodeBuffer]）；坏包一律抛 [FormatException]。
///
/// 目录里缺一段 / 有乱字节时，archive 按乱掉的偏移去切缓冲，抛的是 [RangeError]。它是 Error：按 [Exception]
/// 收坏文件的调用方（逐本导入、扫描、代下载）接不住，一个坏包就停下整批。这一步只有纯 Dart 解析，没有原生调用，
/// [RangeError] 只能来自文件内容；别的 Error 照旧上抛。
Archive decodeZip(InputStreamBase input, {ZipDecoder? decoder}) {
  try {
    return (decoder ?? ZipDecoder()).decodeBuffer(input);
  } on RangeError catch (e, stack) {
    Error.throwWithStackTrace(
      FormatException('Corrupt zip directory: $e'),
      stack,
    );
  }
}

/// 把磁盘上的 zip [zipPath] 整包流式解到 [outputDir]：只读中央目录，条目逐个
/// 原生解压落盘，任何时刻只有一个读块在内存里。
///
/// 与 archive 的 `extractFileToDisk` 对齐的语义：只写常规文件（目录按需创建）、
/// 越出 [outputDir] 的条目跳过；不还原符号链接（本仓的导入源都不需要，且符号链接
/// 是 zip-slip 的另一条路）。
void extractZipFileToDirectory(
  String zipPath,
  String outputDir, {
  bool verifyCrc32 = false,
}) {
  Directory(outputDir).createSync(recursive: true);
  final InputFileStream input = InputFileStream(zipPath);
  try {
    final Archive archive = decodeZip(input);
    for (final ArchiveFile file in archive.files) {
      final String? target = zipEntryOutputPath(outputDir, file.name);
      if (target == null) continue;
      if (!file.isFile) {
        Directory(target).createSync(recursive: true);
        continue;
      }
      if (file.isSymbolicLink) continue;
      extractZipEntryToFile(file, target, verifyCrc32: verifyCrc32);
    }
  } finally {
    input.closeSync();
  }
}

/// 内存里的 [bytes] 用原生 zlib deflate 成 zip 条目，交给 `ZipEncoder` 时原样
/// 透传（`isCompressed && rawContent != null` 分支），不再走纯 Dart `Deflate`。
///
/// 压缩后不变小（含空内容）时返回 STORE 条目。
ArchiveFile nativeDeflatedArchiveFile(
  String name,
  List<int> bytes, {
  int level = io.ZLibOption.defaultLevel,
}) {
  if (bytes.isEmpty) {
    return ArchiveFile(name, 0, Uint8List(0))..compress = false;
  }
  final List<int> compressed = io.ZLibCodec(
    raw: true,
    level: level,
  ).encode(bytes);
  if (compressed.length >= bytes.length) {
    return ArchiveFile(name, bytes.length, bytes)..compress = false;
  }
  // 传 InputStream 而不是 List：List 会被同时当成 `_content`（解压后内容），
  // 之后谁读 `.content` 都会拿到压缩字节。
  return ArchiveFile(
    name,
    bytes.length,
    InputStream(compressed),
    ArchiveFile.DEFLATE,
  )..crc32 = ffcCrc32(bytes);
}

/// 把磁盘文件 [file] 以 [name] 加进 [encoder]：原生 deflate 分块读文件、增量算 CRC。
///
/// 内存峰值有界：不超过 [kNativeZipInMemoryDeflateBytes] 的文件压缩结果留在内存；更大的
/// 文件把压缩结果分块写进临时文件（[tempDirectory]，缺省本进程会话目录），再由 archive 从
/// 临时文件分块拷进 zip——以前整份压缩结果攒在 `BytesBuilder` 里、`takeBytes` 再拷一份，
/// 几百 MB 的条目在手机上能把 app 挤爆。
///
/// 已是压缩格式（[kAlreadyCompressedExtensions]）或压缩后不变小的文件走 STORE，
/// STORE 走 [addFileStored]（真流式、不整文件入内存）。
void addFileNativeDeflate(
  ZipFileEncoder encoder,
  File file,
  String name, {
  int level = io.ZLibOption.defaultLevel,
  String? tempDirectory,
}) {
  final int size = file.lengthSync();
  if (size == 0 ||
      kAlreadyCompressedExtensions.contains(p.extension(name).toLowerCase())) {
    addFileStored(encoder, file, name);
    return;
  }

  int deflateInto(void Function(List<int> chunk) sink) {
    final Sink<List<int>> deflater = io.ZLibCodec(
      raw: true,
      level: level,
    ).encoder.startChunkedConversion(_CallbackSink(sink));
    int crc = 0;
    final RandomAccessFile raf = file.openSync();
    try {
      while (true) {
        final Uint8List chunk = raf.readSync(kNativeZipChunkBytes);
        if (chunk.isEmpty) break;
        crc = ffcCrc32(chunk, crc);
        deflater.add(chunk);
      }
    } finally {
      raf.closeSync();
    }
    deflater.close();
    return crc;
  }

  ArchiveFile deflatedEntry(InputStreamBase compressed, int crc) =>
      ArchiveFile(name, size, compressed, ArchiveFile.DEFLATE)
        ..crc32 = crc
        ..lastModTime = file.lastModifiedSync().millisecondsSinceEpoch ~/ 1000
        ..mode = file.statSync().mode;

  if (size <= kNativeZipInMemoryDeflateBytes) {
    final BytesBuilder compressed = BytesBuilder(copy: false);
    final int crc = deflateInto(compressed.add);
    if (compressed.length >= size) {
      addFileStored(encoder, file, name);
      return;
    }
    encoder.addArchiveFile(
      deflatedEntry(InputStream(compressed.takeBytes()), crc),
    );
    return;
  }

  final Directory scratchParent = tempDirectory == null
      ? scratchSessionDirectory()
      : Directory(tempDirectory);
  final Directory tmpDir = scratchParent.createTempSync('fushi_deflate_');
  try {
    final File tmp = File(p.join(tmpDir.path, 'entry.deflate'));
    final RandomAccessFile out = tmp.openSync(mode: FileMode.writeOnly);
    int compressedBytes = 0;
    final int crc;
    try {
      crc = deflateInto((List<int> chunk) {
        out.writeFromSync(chunk);
        compressedBytes += chunk.length;
      });
    } finally {
      out.closeSync();
    }
    if (compressedBytes >= size) {
      addFileStored(encoder, file, name);
      return;
    }
    final InputFileStream stream = InputFileStream(tmp.path);
    try {
      // addArchiveFile 写完即关条目的流（autoClose）；finally 再关一次无害。
      encoder.addArchiveFile(deflatedEntry(stream, crc));
    } finally {
      stream.closeSync();
    }
  } finally {
    try {
      tmpDir.deleteSync(recursive: true);
    } on Object {
      // 临时目录删不掉只占空间（系统临时目录会被清理），不让它盖过真正的结果。
    }
  }
}

/// [ZipFileEncoder.addFile]`(file, name, ZipFileEncoder.STORE)` 的替代：先按
/// [kNativeZipChunkBytes] 分块读一遍文件、用 Rust 的 [ffcCrc32] 增量算 CRC，再交给
/// archive 真流式拷贝进 zip（条目已带 CRC，archive 不会再用纯 Dart 重算）。
/// 内存峰值 = 一个读块，不整文件入内存；条目元数据（mtime / mode）与 archive 原写法一致。
void addFileStored(ZipFileEncoder encoder, File file, String name) {
  final int crc = _fileCrc32(file);
  final InputFileStream stream = InputFileStream(file.path);
  try {
    final ArchiveFile entry =
        ArchiveFile.stream(name, file.lengthSync(), stream)
          ..compress = false
          ..crc32 = crc
          ..lastModTime = file.lastModifiedSync().millisecondsSinceEpoch ~/ 1000
          ..mode = file.statSync().mode;
    encoder.addArchiveFile(entry);
  } finally {
    stream.closeSync();
  }
}

/// 整个文件的 CRC-32：读盘与计算都在 Rust 里（`ffcCrc32FileSync`），不在 Dart 里逐块
/// `readIntoSync`——那样整段磁盘读期间挡住整个 isolate group 的 GC（BUG-5088）。
int _fileCrc32(File file) => ffcCrc32FileSync(file.path);

/// [ZipFileEncoder.addDirectory] 的原生 zlib 版：同样的条目集合与命名（含目录
/// 条目、`includeDirName` 语义），文件内容走 [addFileNativeDeflate]。
void addDirectoryNativeDeflate(
  ZipFileEncoder encoder,
  Directory dir, {
  bool includeDirName = true,
  bool followLinks = true,
}) {
  final String dirName = p.basename(dir.path);
  final List<FileSystemEntity> entities = listTreeSync(
    dir.path,
    followLinks: followLinks,
  );
  for (final FileSystemEntity entity in entities) {
    final String rel = p.relative(entity.path, from: dir.path);
    final String name = includeDirName ? '$dirName/$rel' : rel;
    if (entity is Directory) {
      final ArchiveFile af = ArchiveFile('$name/', 0, null)
        ..mode = entity.statSync().mode
        ..lastModTime =
            entity.statSync().modified.millisecondsSinceEpoch ~/ 1000
        ..isFile = false;
      encoder.addArchiveFile(af);
    } else if (entity is File) {
      addFileNativeDeflate(encoder, entity, name);
    }
  }
}

/// 把 zlib 产出的每一块转交给回调。
class _CallbackSink implements Sink<List<int>> {
  _CallbackSink(this._onChunk);

  final void Function(List<int> chunk) _onChunk;

  @override
  void add(List<int> chunk) {
    if (chunk.isNotEmpty) _onChunk(chunk);
  }

  @override
  void close() {}
}
