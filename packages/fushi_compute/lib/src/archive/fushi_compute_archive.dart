import 'dart:convert';
import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

import '../fushi_compute_library.dart';
import '../hash/ffc_hash.dart' show FfcCancelFlag;
import '../text/utf8_batch.dart';

typedef _ProbeC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Int32>,
      Pointer<Int32>,
      Pointer<Uint64>,
      Pointer<Uint64>,
      Pointer<Uint8>,
    );
typedef _ProbeDart =
    int Function(
      Pointer<Uint8>,
      int,
      Pointer<Int32>,
      Pointer<Int32>,
      Pointer<Uint64>,
      Pointer<Uint64>,
      Pointer<Uint8>,
    );
typedef _ExtractC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Uint64,
      Uint64,
      Pointer<Uint32>,
      Pointer<Uint64>,
      Pointer<Uint64>,
    );
typedef _ExtractDart =
    int Function(
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      int,
      int,
      Pointer<Uint32>,
      Pointer<Uint64>,
      Pointer<Uint64>,
    );

typedef _EntryNamesC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _EntryNamesDart =
    int Function(Pointer<Uint8>, int, Pointer<Pointer<Uint8>>, Pointer<Size>);

/// native/fushi_compute/src/archive.rs 的 `ffc_archive_*` 绑定。
///
/// 符号经 NativeFn 声明（名字写成字面量）：`tool/native_crates.py` 从这些声明派生产物必须导出的符号集。
final class _ArchiveBindings {
  _ArchiveBindings._(DynamicLibrary lib)
    : probe = NativeFn(
        'ffc_archive_probe',
        (String s) => lib.lookupFunction<_ProbeC, _ProbeDart>(s),
      ),
      extract = NativeFn(
        'ffc_archive_extract',
        (String s) => lib.lookupFunction<_ExtractC, _ExtractDart>(s),
      ),
      entryNames = NativeFn(
        'ffc_archive_entry_names',
        (String s) => lib.lookupFunction<_EntryNamesC, _EntryNamesDart>(s),
      );

  final NativeFn<_ProbeDart> probe;
  final NativeFn<_ExtractDart> extract;
  final NativeFn<_EntryNamesDart> entryNames;

  static final Expando<_ArchiveBindings> _cache = Expando<_ArchiveBindings>();

  static _ArchiveBindings of(FushiCompute compute) {
    final _ArchiveBindings? cached = _cache[compute];
    if (cached != null) return cached;
    try {
      return _cache[compute] = _ArchiveBindings._(compute.library);
    } on ArgumentError catch (e) {
      throw compute.missingSymbols('archive', e.message ?? e);
    }
  }
}

/// 归档容器格式（与 archive.rs 的 `format` 同值）。
enum FfcArchiveFormat {
  unknown,
  zip,
  sevenZip,

  /// RAR / CBR（1.3–7.x），见 archive/rar.rs。
  rar,
}

/// 归档加密情况（与 archive.rs 的 `encryption` 同值）。
enum FfcArchiveEncryption {
  none,

  /// 条目内容加密，条目表可读。
  entries,

  /// 条目表本身加密（7z `-mhe=on` / rar `-hp`）：不给口令连条目数都不知道。
  headers;

  bool get isEncrypted => this != none;
}

/// [ffcArchiveProbeSync] 的结果。
final class FfcArchiveInfo {
  const FfcArchiveInfo({
    required this.format,
    required this.encryption,
    required this.entryCount,
    required this.unpackedSize,
    required this.fingerprint,
  });

  final FfcArchiveFormat format;
  final FfcArchiveEncryption encryption;

  /// 文件条目数（不含目录；条目表加密时为 0）。
  final int entryCount;

  /// 条目表声明的解出总字节数（只作预检，可谎报）。
  final int unpackedSize;

  /// 归档指纹（64 位十六进制小写）：文件长度 + 头尾各 1 MiB 的 SHA-256，记住的口令按它找。
  final String fingerprint;
}

/// 解包失败的原因。
enum FfcArchiveFailure {
  /// 包加密了、没给口令。
  passwordRequired,

  /// 口令不对（或加密数据损坏，两者分不开）。
  wrongPassword,

  /// 条目路径不安全（zip-slip 等），整包拒绝。
  unsafeEntry,

  /// 解出的总字节数 / 文件数超过上限。
  tooLarge,

  /// 格式或压缩方法不支持（不认识的包、未编进的算法、RAR 3 / 4 包里自带的非标准过滤器程序）。
  unsupported,

  /// 包坏了。
  corrupt,

  /// 分卷包（`book.7z.001`…、`book.part1.rar`…）拼不全：给的不是第一卷，或后面缺卷。
  missingVolume,
}

/// [ffcArchiveExtractSync] / [ffcArchiveProbeSync] 的业务失败。
final class FfcArchiveException implements Exception {
  const FfcArchiveException(this.failure, this.path, this.status, [this.error]);

  final FfcArchiveFailure failure;
  final String path;

  /// 原生返回码（排查用）。
  final int status;

  /// 原生库记下的原因（`ffc_last_error`：zip / 7z / rar 给的错误原文、IO 错误）；没有时为 null。
  final NativeError? error;

  @override
  String toString() {
    final String reason = error == null ? '' : ': $error';
    return 'FfcArchiveException: ${failure.name} ($status) $path$reason';
  }
}

/// [ffcArchiveExtractSync] 的统计。
final class FfcArchiveExtractStats {
  const FfcArchiveExtractStats({required this.files, required this.bytes});

  final int files;
  final int bytes;
}

/// 归档调用的失败 → 失败类型：归档域码与 `badInput`（包坏了）→ [FfcArchiveException]（带
/// `ffc_last_error` 的原因）；`ioError`（[NativeIoFailure]，是 `FileSystemException`）与经
/// [FfcCancelFlag] 取消（[NativeCallCancelled]）按 [NativeCalls.classify] 的通用定性原样抛——通用码在
/// 任何域里都是同一种失败，不再塞进 [FfcArchiveFailure]。
Exception _archiveFailure(String path, NativeCallException failed) =>
    switch (_failureOf(failed)) {
      final FfcArchiveFailure f => FfcArchiveException(
        f,
        path,
        failed.status,
        failed.error,
      ),
      null => failed,
    };

FfcArchiveFailure? _failureOf(NativeCallException failed) =>
    switch (failed.status) {
      FfiStatus.computeArchivePasswordRequired =>
        FfcArchiveFailure.passwordRequired,
      FfiStatus.computeArchiveWrongPassword => FfcArchiveFailure.wrongPassword,
      FfiStatus.computeArchiveUnsafeEntry => FfcArchiveFailure.unsafeEntry,
      FfiStatus.computeArchiveTooLarge => FfcArchiveFailure.tooLarge,
      FfiStatus.computeArchiveUnsupported => FfcArchiveFailure.unsupported,
      FfiStatus.computeArchiveMissingVolume => FfcArchiveFailure.missingVolume,
      FfiStatus.badInput => FfcArchiveFailure.corrupt,
      _ => null,
    };

Pointer<Uint8> _utf8(Arena arena, String value, void Function(int) len) {
  final Uint8List bytes = utf8.encode(value);
  final Pointer<Uint8> ptr = arena<Uint8>(max(bytes.length, 1));
  ptr.asTypedListOutOfLine(bytes.length).setAll(0, bytes);
  len(bytes.length);
  return ptr;
}

/// 探测归档（同步、读头尾各 1 MiB + 条目表；只该在后台 isolate 里调）。
///
/// 不认识的格式不抛，[FfcArchiveInfo.format] 说明；读不了 / 条目表坏抛
/// [FfcArchiveException]；库不可用抛 [NativeLibraryUnavailableError]。
FfcArchiveInfo ffcArchiveProbeSync(String path, {FushiCompute? library}) {
  final FushiCompute compute = library ?? FushiCompute.require();
  final _ArchiveBindings b = _ArchiveBindings.of(compute);
  return using((Arena arena) {
    int pathLen = 0;
    final Pointer<Uint8> p = _utf8(arena, path, (int n) => pathLen = n);
    final Pointer<Int32> format = arena<Int32>();
    final Pointer<Int32> encryption = arena<Int32>();
    final Pointer<Uint64> count = arena<Uint64>();
    final Pointer<Uint64> size = arena<Uint64>();
    final Pointer<Uint8> fp = arena<Uint8>(32);
    final NativeCallException? failed = compute.calls.failure(
      b.probe,
      (f) => f(p, pathLen, format, encryption, count, size, fp),
      path: path,
    );
    if (failed != null) throw _archiveFailure(path, failed);
    final Uint8List digest = fp.asTypedListOutOfLine(32);
    return FfcArchiveInfo(
      format: FfcArchiveFormat.values[format.value],
      encryption: FfcArchiveEncryption.values[encryption.value],
      entryCount: count.value,
      unpackedSize: size.value,
      fingerprint: <String>[
        for (final int byte in digest) byte.toRadixString(16).padLeft(2, '0'),
      ].join(),
    );
  });
}

/// 把 zip / 7z / rar [archivePath] 解进 [destDir]（同步；解压在原生库里一次做完，只该在后台
/// isolate 里调）。
///
/// [password] 为 null / 空 = 不给口令；[includeExtensions]（小写带点）非空时只解这些扩展名；
/// [maxTotalBytes] / [maxEntries] 按实际写出量强制，0 = 不限。失败抛 [FfcArchiveException]
/// （读写失败抛 [NativeIoFailure]（`FileSystemException`）、经 [cancel] 取消抛 [NativeCallCancelled]），已写出的
/// 文件不回滚（调用方给的应是自己建、失败就删的暂存目录）。
FfcArchiveExtractStats ffcArchiveExtractSync(
  String archivePath,
  String destDir, {
  String? password,
  Set<String> includeExtensions = const <String>{},
  int maxTotalBytes = 0,
  int maxEntries = 0,
  FfcCancelFlag? cancel,
  FushiCompute? library,
}) {
  final FushiCompute compute = library ?? FushiCompute.require();
  final _ArchiveBindings b = _ArchiveBindings.of(compute);
  return using((Arena arena) {
    int pathLen = 0, destLen = 0, pwLen = 0, includeLen = 0;
    final Pointer<Uint8> p = _utf8(arena, archivePath, (int n) => pathLen = n);
    final Pointer<Uint8> d = _utf8(arena, destDir, (int n) => destLen = n);
    final Pointer<Uint8> pw = _utf8(
      arena,
      password ?? '',
      (int n) => pwLen = n,
    );
    final Pointer<Uint8> inc = _utf8(
      arena,
      includeExtensions.map((String e) => e.toLowerCase()).join('\n'),
      (int n) => includeLen = n,
    );
    final Pointer<Uint64> files = arena<Uint64>();
    final Pointer<Uint64> bytes = arena<Uint64>();

    final NativeCallException? failed = compute.calls.failure(
      b.extract,
      (f) => f(
        p,
        pathLen,
        d,
        destLen,
        pw,
        pwLen,
        inc,
        includeLen,
        maxTotalBytes,
        maxEntries,
        cancel == null ? nullptr : Pointer<Uint32>.fromAddress(cancel.address),
        files,
        bytes,
      ),
      path: archivePath,
    );
    if (failed != null) throw _archiveFailure(archivePath, failed);
    return FfcArchiveExtractStats(files: files.value, bytes: bytes.value);
  });
}

/// 列 [archivePath]（zip / 7z / rar）里文件条目的名字（包内相对路径，归档内顺序；不含目录、
/// 不解包）。同步、只读条目表，只该在后台 isolate 里调。
///
/// 条目表加密抛 [FfcArchiveException]（[FfcArchiveFailure.passwordRequired]）、不认识的格式抛
/// [FfcArchiveFailure.unsupported]、条目表坏抛 [FfcArchiveFailure.corrupt]；读不了抛
/// [NativeIoFailure]。
List<String> ffcArchiveEntryNamesSync(
  String archivePath, {
  FushiCompute? library,
}) {
  final FushiCompute compute = library ?? FushiCompute.require();
  final _ArchiveBindings b = _ArchiveBindings.of(compute);
  return using((Arena arena) {
    int pathLen = 0;
    final Pointer<Uint8> p = _utf8(arena, archivePath, (int n) => pathLen = n);
    final Pointer<Pointer<Uint8>> outPtr = arena<Pointer<Uint8>>();
    final Pointer<Size> outLen = arena<Size>();
    final NativeCallException? failed = compute.calls.failure(
      b.entryNames,
      (f) => f(p, pathLen, outPtr, outLen),
      path: archivePath,
    );
    if (failed != null) throw _archiveFailure(archivePath, failed);
    final Pointer<Uint8> out = outPtr.value;
    final int len = outLen.value;
    try {
      final Uint8List view = out.asTypedListOutOfLine(len);
      final int count = ByteData.sublistView(view).getUint32(0, Endian.little);
      return decodeUtf8Batch(view, 4, count);
    } finally {
      compute.freeBytes(out, len);
    }
  });
}
