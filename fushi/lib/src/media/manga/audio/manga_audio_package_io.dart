/// 有声漫画导出包的读写底层：错误类型、取消令牌、在独立 isolate 里流式写包 / 解包。
///
/// 写包与解包都在 `runIsolateJobWithRoots` 起的工作 isolate 里跑（几百 MB 的页图与音频不能占住
/// UI isolate），进度按字节经 [SendPort] 回传；取消 = 直接杀掉工作 isolate，再由调用方
/// 删掉半成品（写包写的是 `<目标>.part`，解包解在调用方独占的暂存目录里）。zip 条目
/// 一律流式（`native_zip.dart`：原生 zlib / CRC，任何时刻只有一个读块在内存里）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:fushi_compute/fushi_compute.dart'
    show FfcSha256Hasher, ffcCrc32, ffcSha256Bytes;
import 'package:fushi_core/fushi_core.dart'
    show runIsolateJobWithRoots, runIsolateWithRoots, scratchSessionDirectory;
import 'package:fushi_engine/tts/manga_audio/manga_audio_package.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart';
import 'package:path/path.dart' as p;

/// 导出 / 导入失败。[code] 稳定（路由的错误码、界面文案都按它分），[details] 是逐条
/// 说明（缺失的文件、出错的卷）。
class MangaAudioPackageException implements Exception {
  const MangaAudioPackageException(
    this.code,
    this.message, {
    this.details = const <String>[],
  });

  final String code;
  final String message;
  final List<String> details;

  @override
  String toString() =>
      'MangaAudioPackageException($code): $message'
      '${details.isEmpty ? '' : ' [${details.take(5).join(', ')}]'}';
}

/// 用户取消了导出 / 导入。
class MangaAudioPackageCancelled implements Exception {
  const MangaAudioPackageCancelled();

  @override
  String toString() => 'MangaAudioPackageCancelled';
}

/// 取消令牌：[cancel] 置位并立刻调用当前登记的中止钩子（杀掉正在写包 / 解包的
/// isolate）；各阶段之间由 [throwIfCancelled] 检查。
class MangaPackageCancelToken {
  bool _cancelled = false;
  void Function()? _abort;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _abort?.call();
  }

  void throwIfCancelled() {
    if (_cancelled) throw const MangaAudioPackageCancelled();
  }

  /// 登记 / 清掉当前重活的中止钩子。
  void onAbort(void Function()? abort) => _abort = abort;
}

/// 一个要写进包里的条目：磁盘文件（[sourcePath]）或内存字节（[bytes]）二选一。
/// 属于某一卷的磁盘文件带上 [volumeId]，写包时由工作 isolate 单遍读盘计算该卷的
/// 文件摘要与字节数，避免先算摘要再写包之间文件被改（BUG-6322）。
class MangaPackageZipEntry {
  const MangaPackageZipEntry.file(
    this.name,
    String this.sourcePath, {
    this.volumeId,
  }) : bytes = null;

  const MangaPackageZipEntry.bytes(this.name, Uint8List this.bytes)
    : sourcePath = null,
      volumeId = null;

  /// 包内路径（正斜杠）。
  final String name;
  final String? sourcePath;
  final Uint8List? bytes;

  /// 所属卷的包内 id（如 `v1`）；非卷文件为 null。
  final String? volumeId;
}

/// 包里 JSON 条目走 deflate，其余（页图、音频，本来就是压缩格式）stored。
bool _deflates(String name) => name.toLowerCase().endsWith('.json');

/// 在工作 isolate 里把 [entries] 写成 zip [outputPath]（先写 `.part` 再改名，失败 /
/// 取消删掉半成品）。[onBytes] 按写完的源字节回报进度。
///
/// 给了 [manifestTemplate] 时采用单遍读盘：每个磁盘文件只读一次，同时算 SHA-256、
/// CRC-32 与实际写入字节数并写进 zip，全部条目写完后把带精确摘要的 `package.json`
/// 作为最后一条写进 zip——从结构上杜绝「摘要与压缩包字节不一致」（BUG-6322）。
Future<void> writeMangaAudioPackageZip({
  required String outputPath,
  required List<MangaPackageZipEntry> entries,
  MangaAudioPackageManifest? manifestTemplate,
  void Function(int deltaBytes)? onBytes,
  MangaPackageCancelToken? cancel,
}) async {
  final String partPath = '$outputPath.part';
  final File part = File(partPath);
  try {
    await _runWorker<
      (
        String,
        List<String>,
        List<Object?>,
        List<String?>,
        MangaAudioPackageManifest?,
      )
    >(
      _zipWorker,
      (
        partPath,
        <String>[for (final MangaPackageZipEntry e in entries) e.name],
        <Object?>[
          for (final MangaPackageZipEntry e in entries) e.sourcePath ?? e.bytes,
        ],
        <String?>[for (final MangaPackageZipEntry e in entries) e.volumeId],
        manifestTemplate,
      ),
      onBytes: onBytes,
      cancel: cancel,
    );
    final File target = File(outputPath);
    if (await target.exists()) await target.delete();
    await part.rename(outputPath);
  } catch (_) {
    if (await part.exists()) await part.delete();
    rethrow;
  }
}

/// 在工作 isolate 里把包 [zipPath] 整个流式解到 [outputDir]（逐条目核对 CRC）。只解
/// 安全的包内路径（[isSafeMangaAudioPackagePath]），其余条目跳过。[onBytes] 按写出的
/// 解压后字节回报进度。
Future<void> extractMangaAudioPackageZip({
  required String zipPath,
  required String outputDir,
  void Function(int deltaBytes)? onBytes,
  MangaPackageCancelToken? cancel,
}) => _runWorker<(String, String)>(
  _unzipWorker,
  (zipPath, outputDir),
  onBytes: onBytes,
  cancel: cancel,
);

/// 包里所有文件条目的解压后总字节（读中央目录，不解压）。
Future<int> mangaAudioPackageUncompressedBytes(String zipPath) =>
    runIsolateWithRoots(() {
      final InputFileStream input = InputFileStream(zipPath);
      try {
        int total = 0;
        for (final ArchiveFile f in ZipDecoder().decodeBuffer(input).files) {
          if (f.isFile) total += f.size;
        }
        return total;
      } finally {
        input.closeSync();
      }
    });

/// 只读包里的 `package.json` 并解析（不解包）。不是 zip / 没有包清单 / 清单坏都抛
/// [MangaAudioPackageFormatException]。
Future<MangaAudioPackageManifest> readMangaAudioPackageManifest(
  String zipPath,
) async {
  final String? text = await runIsolateWithRoots(() {
    final InputFileStream input;
    try {
      input = InputFileStream(zipPath);
    } on Object {
      return null;
    }
    try {
      final Archive archive = ZipDecoder().decodeBuffer(input);
      for (final ArchiveFile f in archive.files) {
        if (f.isFile && f.name == kMangaAudioPackageManifestName) {
          return utf8.decode(f.content as List<int>);
        }
      }
      return null;
    } on Object {
      return null;
    } finally {
      input.closeSync();
    }
  });
  if (text == null) {
    throw const MangaAudioPackageFormatException(
      'not_package',
      'not a zip with package.json',
    );
  }
  return MangaAudioPackageManifest.parse(text);
}

// ─────────────────────────────────────────────────────────────────────────
// 工作 isolate
// ─────────────────────────────────────────────────────────────────────────

/// 起一个工作 isolate 跑 [entry]（[runIsolateJobWithRoots]：带根，进度、结果与原错误对象经共享回信信封），
/// 转发进度字节、等它结束。取消时杀掉 isolate 并抛 [MangaAudioPackageCancelled]。
///
/// 工作端的业务失败（`Exception`：读写文件、坏 zip）换成 [MangaAudioPackageException]
/// （`io_failed`，界面按它出文案）；`Error`（原生 zlib 加载失败、程序错误）与 worker 死亡的
/// `RemoteError` 原样抛出，不折成「读写失败」。
Future<void> _runWorker<A>(
  void Function(A argument, void Function(Object? progress) emit) entry,
  A argument, {
  void Function(int deltaBytes)? onBytes,
  MangaPackageCancelToken? cancel,
}) async {
  cancel?.throwIfCancelled();
  final Completer<Object> abort = Completer<Object>();
  cancel?.onAbort(() {
    if (!abort.isCompleted) abort.complete(const MangaAudioPackageCancelled());
  });
  try {
    await runIsolateJobWithRoots<A, void>(
      entry,
      argument,
      onProgress: (Object? bytes) => onBytes?.call(bytes! as int),
      abort: abort.future,
      debugName: 'manga-audio-package',
    );
  } on MangaAudioPackageCancelled {
    rethrow;
  } on Exception catch (e) {
    throw MangaAudioPackageException('io_failed', '$e');
  } finally {
    cancel?.onAbort(null);
  }
}

/// 单遍读盘写一个文件条目：磁盘文件只读一次，SHA-256、CRC-32 与写入 zip 的字节
/// 严格来自同一份字节序列，杜绝先算摘要再写包之间磁盘变动导致摘要失配（BUG-6322）。
///
/// 不超过 [kNativeZipInMemoryDeflateBytes] 的文件整文件读入内存一次完成；更大的
/// 文件流式分块拷进本次调用独占的临时文件（边读边算 SHA-256 / CRC-32），再从临时
/// 文件流式写进 zip，内存峰值有界。
({int bytes, String sha256}) _addFileSinglePass(
  ZipFileEncoder encoder,
  File file,
  String name, {
  required bool computeSha256,
}) {
  final FileStat stat = file.statSync();
  final int mtime = stat.modified.millisecondsSinceEpoch ~/ 1000;
  final int mode = stat.mode;
  final bool wantDeflate =
      _deflates(name) &&
      !kAlreadyCompressedExtensions.contains(p.extension(name).toLowerCase());

  if (stat.size <= kNativeZipInMemoryDeflateBytes) {
    final Uint8List bytes = file.readAsBytesSync();
    final String digest = computeSha256 ? ffcSha256Bytes(bytes) : '';
    if (wantDeflate && bytes.isNotEmpty) {
      final ArchiveFile entry = nativeDeflatedArchiveFile(name, bytes)
        ..lastModTime = mtime
        ..mode = mode;
      encoder.addArchiveFile(entry);
    } else {
      final int crc = bytes.isEmpty ? 0 : ffcCrc32(bytes);
      final ArchiveFile entry = ArchiveFile(name, bytes.length, bytes)
        ..compress = false
        ..crc32 = crc
        ..lastModTime = mtime
        ..mode = mode;
      encoder.addArchiveFile(entry);
    }
    return (bytes: bytes.length, sha256: digest);
  }

  final Directory tmpDir = scratchSessionDirectory().createTempSync(
    'fushi_pkg_entry_',
  );
  final FfcSha256Hasher? hasher = computeSha256
      ? FfcSha256Hasher.create()
      : null;
  try {
    final File rawTmp = File(p.join(tmpDir.path, 'raw.bin'));
    final File deflatedTmp = File(p.join(tmpDir.path, 'deflated.bin'));
    int totalBytes = 0;
    int crc = 0;
    int deflatedBytes = 0;
    final RandomAccessFile input = file.openSync();
    final RandomAccessFile rawOut = rawTmp.openSync(mode: FileMode.writeOnly);
    RandomAccessFile? deflateOut;
    Sink<List<int>>? deflater;
    try {
      if (wantDeflate) {
        deflateOut = deflatedTmp.openSync(mode: FileMode.writeOnly);
        deflater = ZLibCodec(raw: true).encoder.startChunkedConversion(
          _ChunkCallbackSink((List<int> chunk) {
            deflateOut!.writeFromSync(chunk);
            deflatedBytes += chunk.length;
          }),
        );
      }
      while (true) {
        final Uint8List chunk = input.readSync(kNativeZipChunkBytes);
        if (chunk.isEmpty) break;
        totalBytes += chunk.length;
        crc = ffcCrc32(chunk, crc);
        hasher?.add(chunk);
        rawOut.writeFromSync(chunk);
        deflater?.add(chunk);
      }
      deflater?.close();
    } finally {
      input.closeSync();
      rawOut.closeSync();
      deflateOut?.closeSync();
    }
    final String digest = hasher == null ? '' : hasher.finishHex();
    if (wantDeflate && totalBytes > 0 && deflatedBytes < totalBytes) {
      final InputFileStream stream = InputFileStream(deflatedTmp.path);
      try {
        final ArchiveFile entry =
            ArchiveFile(name, totalBytes, stream, ArchiveFile.DEFLATE)
              ..crc32 = crc
              ..lastModTime = mtime
              ..mode = mode;
        encoder.addArchiveFile(entry);
      } finally {
        stream.closeSync();
      }
    } else {
      final InputFileStream stream = InputFileStream(rawTmp.path);
      try {
        final ArchiveFile entry = ArchiveFile.stream(name, totalBytes, stream)
          ..compress = false
          ..crc32 = crc
          ..lastModTime = mtime
          ..mode = mode;
        encoder.addArchiveFile(entry);
      } finally {
        stream.closeSync();
      }
    }
    return (bytes: totalBytes, sha256: digest);
  } finally {
    hasher?.close();
    try {
      tmpDir.deleteSync(recursive: true);
    } on Object {
      // 临时目录删不掉只占空间，不盖过真正的结果。
    }
  }
}

class _ChunkCallbackSink implements Sink<List<int>> {
  _ChunkCallbackSink(this._onChunk);

  final void Function(List<int> chunk) _onChunk;

  @override
  void add(List<int> chunk) {
    if (chunk.isNotEmpty) _onChunk(chunk);
  }

  @override
  void close() {}
}

/// 写包的工作端：`(partPath, names, sources, volumeIds, manifestTemplate)`。
/// 失败时关掉编码器再抛（半成品由主 isolate 删）。
void _zipWorker(
  (
    String,
    List<String>,
    List<Object?>,
    List<String?>,
    MangaAudioPackageManifest?,
  )
  request,
  void Function(Object? progress) emit,
) {
  final (
    String partPath,
    List<String> names,
    List<Object?> sources,
    List<String?> volumeIds,
    MangaAudioPackageManifest? manifestTemplate,
  ) = request;
  final Map<String, Map<String, String>> digestsByVolume =
      <String, Map<String, String>>{};
  final Map<String, int> bytesByVolume = <String, int>{};
  final ZipFileEncoder encoder = ZipFileEncoder();
  try {
    encoder.create(partPath);
    for (int i = 0; i < names.length; i++) {
      final String name = names[i];
      final Object? source = sources[i];
      final String? volumeId = volumeIds[i];
      if (source is String) {
        final ({int bytes, String sha256}) added = _addFileSinglePass(
          encoder,
          File(source),
          name,
          computeSha256: manifestTemplate != null && volumeId != null,
        );
        if (volumeId != null) {
          (digestsByVolume[volumeId] ??= <String, String>{})[name] =
              added.sha256;
          bytesByVolume[volumeId] =
              (bytesByVolume[volumeId] ?? 0) + added.bytes;
        }
        emit(added.bytes);
      } else if (source is Uint8List) {
        encoder.addArchiveFile(nativeDeflatedArchiveFile(name, source));
        emit(source.length);
      }
    }
    if (manifestTemplate != null) {
      final MangaAudioPackageManifest finalManifest = MangaAudioPackageManifest(
        version: manifestTemplate.version,
        createdAt: manifestTemplate.createdAt,
        app: manifestTemplate.app,
        series: manifestTemplate.series,
        volumes: <MangaAudioPackageVolume>[
          for (final MangaAudioPackageVolume v in manifestTemplate.volumes)
            MangaAudioPackageVolume(
              id: v.id,
              title: v.title,
              series: v.series,
              pageCount: v.pageCount,
              blocks: v.blocks,
              ocr: v.ocr,
              content: v.content,
              script: v.script,
              scriptStale: v.scriptStale,
              audio: v.audio,
              drama: v.drama,
              voices: v.voices,
              files: MangaAudioPackageFiles(
                count:
                    (digestsByVolume[v.id] ?? const <String, String>{}).length,
                bytes: bytesByVolume[v.id] ?? 0,
                sha256: mangaAudioPackageFilesDigest(
                  digestsByVolume[v.id] ?? const <String, String>{},
                ),
              ),
            ),
        ],
      );
      final Uint8List manifestBytes = Uint8List.fromList(
        utf8.encode(finalManifest.encode()),
      );
      encoder.addArchiveFile(
        nativeDeflatedArchiveFile(
          kMangaAudioPackageManifestName,
          manifestBytes,
        ),
      );
    }
    encoder.closeSync();
  } catch (_) {
    try {
      encoder.closeSync();
    } on Exception {
      // 已经在失败路径上：关不掉也只剩删半成品，由主 isolate 做。
    }
    rethrow;
  }
}

/// 解包的工作端：`(zipPath, outputDir)`。
void _unzipWorker(
  (String, String) request,
  void Function(Object? progress) emit,
) {
  final (String zipPath, String outputDir) = request;
  InputFileStream? input;
  try {
    Directory(outputDir).createSync(recursive: true);
    input = InputFileStream(zipPath);
    final Archive archive = ZipDecoder().decodeBuffer(input);
    for (final ArchiveFile file in archive.files) {
      if (!file.isFile || file.isSymbolicLink) continue;
      if (!isSafeMangaAudioPackagePath(file.name)) continue;
      final String? target = zipEntryOutputPath(outputDir, file.name);
      if (target == null) continue;
      extractZipEntryToFile(file, target, onBytes: emit, verifyCrc32: true);
    }
  } finally {
    input?.closeSync();
  }
}
