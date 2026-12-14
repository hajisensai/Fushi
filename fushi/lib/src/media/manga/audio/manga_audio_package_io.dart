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
import 'package:fushi_engine/tts/manga_audio/manga_audio_package.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart';
import 'package:fushi_core/fushi_core.dart'
    show runIsolateJobWithRoots, runIsolateWithRoots;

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
class MangaPackageZipEntry {
  const MangaPackageZipEntry.file(this.name, String this.sourcePath)
    : bytes = null;

  const MangaPackageZipEntry.bytes(this.name, Uint8List this.bytes)
    : sourcePath = null;

  /// 包内路径（正斜杠）。
  final String name;
  final String? sourcePath;
  final Uint8List? bytes;
}

/// 包里 JSON 条目走 deflate，其余（页图、音频，本来就是压缩格式）stored。
bool _deflates(String name) => name.toLowerCase().endsWith('.json');

/// 在工作 isolate 里把 [entries] 写成 zip [outputPath]（先写 `.part` 再改名，失败 /
/// 取消删掉半成品）。[onBytes] 按写完的源字节回报进度。
Future<void> writeMangaAudioPackageZip({
  required String outputPath,
  required List<MangaPackageZipEntry> entries,
  void Function(int deltaBytes)? onBytes,
  MangaPackageCancelToken? cancel,
}) async {
  final String partPath = '$outputPath.part';
  final File part = File(partPath);
  try {
    await _runWorker<(String, List<String>, List<Object?>)>(
      _zipWorker,
      (
        partPath,
        <String>[for (final MangaPackageZipEntry e in entries) e.name],
        <Object?>[
          for (final MangaPackageZipEntry e in entries) e.sourcePath ?? e.bytes,
        ],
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

/// 写包的工作端：`(partPath, names, sources)`。失败时关掉编码器再抛（半成品由主 isolate 删）。
void _zipWorker(
  (String, List<String>, List<Object?>) request,
  void Function(Object? progress) emit,
) {
  final (String partPath, List<String> names, List<Object?> sources) = request;
  final ZipFileEncoder encoder = ZipFileEncoder();
  try {
    encoder.create(partPath);
    for (int i = 0; i < names.length; i++) {
      final String name = names[i];
      final Object? source = sources[i];
      if (source is String) {
        final File file = File(source);
        final int size = file.lengthSync();
        if (_deflates(name)) {
          addFileNativeDeflate(encoder, file, name);
        } else {
          addFileStored(encoder, file, name);
        }
        emit(size);
      } else if (source is Uint8List) {
        encoder.addArchiveFile(nativeDeflatedArchiveFile(name, source));
        emit(source.length);
      }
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
