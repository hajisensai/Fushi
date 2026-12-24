import 'dart:convert';
import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_failures/fushi_failures.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

import '../fushi_compute_library.dart';
import '../hash/ffc_hash.dart' show FfcCancelFlag;
import '../text/utf8_batch.dart';
import 'fushi_compute_archive.dart'
    show FfcArchiveException, FfcArchiveFailure, FfcArchiveProgress;

typedef _ZipOpenFileC =
    Int32 Function(Pointer<Uint8>, Size, Pointer<Pointer<Void>>);
typedef _ZipOpenFileDart =
    int Function(Pointer<Uint8>, int, Pointer<Pointer<Void>>);
typedef _ZipOpenBytesC =
    Int32 Function(Pointer<Uint8>, Size, Pointer<Pointer<Void>>);
typedef _ZipOpenBytesDart =
    int Function(Pointer<Uint8>, int, Pointer<Pointer<Void>>);
typedef _ZipCloseC = Void Function(Pointer<Void>);
typedef _ZipCloseDart = void Function(Pointer<Void>);
typedef _ZipEntriesC =
    Int32 Function(
      Pointer<Void>,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _ZipEntriesDart =
    int Function(
      Pointer<Void>,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _ZipReadEntryC =
    Int32 Function(
      Pointer<Void>,
      Size,
      Uint64,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _ZipReadEntryDart =
    int Function(
      Pointer<Void>,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _ZipExtractEntryC =
    Int32 Function(
      Pointer<Void>,
      Size,
      Pointer<Uint8>,
      Size,
      Uint64,
      Pointer<Uint32>,
      Pointer<Uint64>,
      Pointer<Uint64>,
    );
typedef _ZipExtractEntryDart =
    int Function(
      Pointer<Void>,
      int,
      Pointer<Uint8>,
      int,
      int,
      Pointer<Uint32>,
      Pointer<Uint64>,
      Pointer<Uint64>,
    );
typedef _ZipWriterCreateFileC =
    Int32 Function(Pointer<Uint8>, Size, Pointer<Pointer<Void>>);
typedef _ZipWriterCreateFileDart =
    int Function(Pointer<Uint8>, int, Pointer<Pointer<Void>>);
typedef _ZipWriterCreateMemC = Int32 Function(Pointer<Pointer<Void>>);
typedef _ZipWriterCreateMemDart = int Function(Pointer<Pointer<Void>>);
typedef _ZipWriterAddBytesC =
    Int32 Function(
      Pointer<Void>,
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Uint32,
      Int32,
      Uint32,
      Int64,
    );
typedef _ZipWriterAddBytesDart =
    int Function(
      Pointer<Void>,
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      int,
      int,
      int,
      int,
    );
typedef _ZipWriterAddFileC =
    Int32 Function(
      Pointer<Void>,
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Uint32,
      Int32,
      Uint32,
      Int64,
      Pointer<Uint32>,
      Pointer<Uint64>,
      Pointer<Uint64>,
    );
typedef _ZipWriterAddFileDart =
    int Function(
      Pointer<Void>,
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      int,
      int,
      int,
      int,
      Pointer<Uint32>,
      Pointer<Uint64>,
      Pointer<Uint64>,
    );
typedef _ZipWriterAddDirC =
    Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Uint32, Int64);
typedef _ZipWriterAddDirDart =
    int Function(Pointer<Void>, Pointer<Uint8>, int, int, int);
typedef _ZipWriterFinishC = Int32 Function(Pointer<Void>);
typedef _ZipWriterFinishDart = int Function(Pointer<Void>);
typedef _ZipWriterFinishMemC =
    Int32 Function(Pointer<Void>, Pointer<Pointer<Uint8>>, Pointer<Size>);
typedef _ZipWriterFinishMemDart =
    int Function(Pointer<Void>, Pointer<Pointer<Uint8>>, Pointer<Size>);

/// native/fushi_compute/src/archive/zip_rw.rs 的 `ffc_archive_zip_*` 绑定。
///
/// 符号经 NativeFn 声明（名字写成字面量）：`tool/native_crates.py` 从这些声明派生产物必须导出的符号集。
final class _ZipRwBindings {
  _ZipRwBindings._(DynamicLibrary lib)
    : openFile = NativeFn(
        'ffc_archive_zip_open_file',
        (String s) => lib.lookupFunction<_ZipOpenFileC, _ZipOpenFileDart>(s),
      ),
      openBytes = NativeFn(
        'ffc_archive_zip_open_bytes',
        (String s) => lib.lookupFunction<_ZipOpenBytesC, _ZipOpenBytesDart>(s),
      ),
      close = NativeFn(
        'ffc_archive_zip_close',
        (String s) => lib.lookupFunction<_ZipCloseC, _ZipCloseDart>(s),
      ),
      entries = NativeFn(
        'ffc_archive_zip_entries',
        (String s) => lib.lookupFunction<_ZipEntriesC, _ZipEntriesDart>(s),
      ),
      readEntry = NativeFn(
        'ffc_archive_zip_read_entry',
        (String s) => lib.lookupFunction<_ZipReadEntryC, _ZipReadEntryDart>(s),
      ),
      extractEntry = NativeFn(
        'ffc_archive_zip_extract_entry',
        (String s) =>
            lib.lookupFunction<_ZipExtractEntryC, _ZipExtractEntryDart>(s),
      ),
      writerCreateFile = NativeFn(
        'ffc_archive_zip_writer_create_file',
        (String s) => lib
            .lookupFunction<_ZipWriterCreateFileC, _ZipWriterCreateFileDart>(s),
      ),
      writerCreateMem = NativeFn(
        'ffc_archive_zip_writer_create_mem',
        (String s) => lib
            .lookupFunction<_ZipWriterCreateMemC, _ZipWriterCreateMemDart>(s),
      ),
      writerAddBytes = NativeFn(
        'ffc_archive_zip_writer_add_bytes',
        (String s) =>
            lib.lookupFunction<_ZipWriterAddBytesC, _ZipWriterAddBytesDart>(s),
      ),
      writerAddFile = NativeFn(
        'ffc_archive_zip_writer_add_file',
        (String s) =>
            lib.lookupFunction<_ZipWriterAddFileC, _ZipWriterAddFileDart>(s),
      ),
      writerAddDir = NativeFn(
        'ffc_archive_zip_writer_add_dir',
        (String s) =>
            lib.lookupFunction<_ZipWriterAddDirC, _ZipWriterAddDirDart>(s),
      ),
      writerFinish = NativeFn(
        'ffc_archive_zip_writer_finish',
        (String s) =>
            lib.lookupFunction<_ZipWriterFinishC, _ZipWriterFinishDart>(s),
      ),
      writerFinishMem = NativeFn(
        'ffc_archive_zip_writer_finish_mem',
        (String s) => lib
            .lookupFunction<_ZipWriterFinishMemC, _ZipWriterFinishMemDart>(s),
      ),
      writerClose = NativeFn(
        'ffc_archive_zip_writer_close',
        (String s) => lib.lookupFunction<_ZipCloseC, _ZipCloseDart>(s),
      );

  final NativeFn<_ZipOpenFileDart> openFile;
  final NativeFn<_ZipOpenBytesDart> openBytes;
  final NativeFn<_ZipCloseDart> close;
  final NativeFn<_ZipEntriesDart> entries;
  final NativeFn<_ZipReadEntryDart> readEntry;
  final NativeFn<_ZipExtractEntryDart> extractEntry;
  final NativeFn<_ZipWriterCreateFileDart> writerCreateFile;
  final NativeFn<_ZipWriterCreateMemDart> writerCreateMem;
  final NativeFn<_ZipWriterAddBytesDart> writerAddBytes;
  final NativeFn<_ZipWriterAddFileDart> writerAddFile;
  final NativeFn<_ZipWriterAddDirDart> writerAddDir;
  final NativeFn<_ZipWriterFinishDart> writerFinish;
  final NativeFn<_ZipWriterFinishMemDart> writerFinishMem;
  final NativeFn<_ZipCloseDart> writerClose;

  static final Expando<_ZipRwBindings> _cache = Expando<_ZipRwBindings>();

  static _ZipRwBindings of(FushiCompute compute) {
    final _ZipRwBindings? cached = _cache[compute];
    if (cached != null) return cached;
    try {
      return _cache[compute] = _ZipRwBindings._(compute.library);
    } on ArgumentError catch (e) {
      throw compute.missingSymbols('archive_zip', e.message ?? e);
    }
  }
}

const int _flagIsFile = 1 << 0;
const int _flagIsSymlink = 1 << 1;
const int _flagIsEncrypted = 1 << 2;
const int _flagIsDir = 1 << 3;
const int _metaStride = 24;

/// ZIP 条目压缩方式（与 `archive/zip_rw.rs` 的 `write_method` 同值）。
enum FfcZipCompression {
  stored(0),
  deflate(8),

  /// 空数据与已是压缩格式的扩展名自动走 STORE，其余走 DEFLATE。
  auto(255);

  const FfcZipCompression(this.code);
  final int code;
}

/// ZIP 中央目录中的一个条目（来自 [FfcZipReader.entries]）。
final class FfcZipEntry {
  const FfcZipEntry({
    required this.index,
    required this.name,
    required this.uncompressedSize,
    required this.compressedSize,
    required this.crc32,
    required this.isFile,
    required this.isDirectory,
    required this.isSymlink,
    required this.isEncrypted,
    required this.compressionMethod,
  });

  final int index;
  final String name;
  final int uncompressedSize;
  final int compressedSize;
  final int crc32;
  final bool isFile;
  final bool isDirectory;
  final bool isSymlink;
  final bool isEncrypted;

  /// ZIP 压缩方法号（0 = Stored，8 = Deflated）。
  final int compressionMethod;
}

Exception _zipFailure(String path, NativeCallException failed) =>
    switch (_zipFailureOf(failed)) {
      final FfcArchiveFailure f => FfcArchiveException(
        f,
        path,
        failed.status,
        failed.error,
      ),
      null => failed,
    };

FfcArchiveFailure? _zipFailureOf(NativeCallException failed) =>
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

/// 原生 ZIP 随机读取器：按条目读取到内存或流式解压到磁盘，不把整包载入内存。
///
/// 用完必须 [close]（放在 `finally` 里）；[close] 幂等。只该在后台 isolate 里调用。
final class FfcZipReader {
  FfcZipReader._(this._compute, this._b, this._handle, this._label);

  /// 打开磁盘上的 ZIP 文件。
  factory FfcZipReader.openFile(String path, {FushiCompute? library}) {
    final FushiCompute compute = library ?? FushiCompute.require();
    final _ZipRwBindings b = _ZipRwBindings.of(compute);
    final Pointer<Void> handle = using((Arena arena) {
      int pathLen = 0;
      final Pointer<Uint8> p = _utf8(arena, path, (int n) => pathLen = n);
      final Pointer<Pointer<Void>> out = arena<Pointer<Void>>();
      final NativeCallException? failed = compute.calls.failure(
        b.openFile,
        (f) => f(p, pathLen, out),
        path: path,
      );
      if (failed != null) throw _zipFailure(path, failed);
      return out.value;
    });
    return FfcZipReader._(compute, b, handle, path);
  }

  /// 打开内存字节中的 ZIP（原生侧拷走一份独立持有）。
  factory FfcZipReader.openBytes(Uint8List bytes, {FushiCompute? library}) {
    final FushiCompute compute = library ?? FushiCompute.require();
    final _ZipRwBindings b = _ZipRwBindings.of(compute);
    final Pointer<Void> handle = using((Arena arena) {
      final Pointer<Uint8> ptr = arena<Uint8>(max(bytes.length, 1));
      ptr.asTypedListOutOfLine(bytes.length).setAll(0, bytes);
      final Pointer<Pointer<Void>> out = arena<Pointer<Void>>();
      final NativeCallException? failed = compute.calls.failure(
        b.openBytes,
        (f) => f(ptr, bytes.length, out),
      );
      if (failed != null) throw _zipFailure('<memory>', failed);
      return out.value;
    });
    return FfcZipReader._(compute, b, handle, '<memory>');
  }

  final FushiCompute _compute;
  final _ZipRwBindings _b;
  Pointer<Void> _handle;
  final String _label;
  List<FfcZipEntry>? _entriesCache;

  bool get isClosed => _handle == nullptr;

  void _checkOpen() {
    if (isClosed) throw InvariantError('FfcZipReader already closed');
  }

  /// 全部条目（含目录，归档内顺序；首次调用从原生读取并缓存）。
  List<FfcZipEntry> get entries {
    _checkOpen();
    final List<FfcZipEntry>? cached = _entriesCache;
    if (cached != null) return cached;
    final List<FfcZipEntry> result = using<List<FfcZipEntry>>((Arena arena) {
      final Pointer<Pointer<Uint8>> namesPtr = arena<Pointer<Uint8>>();
      final Pointer<Size> namesLen = arena<Size>();
      final Pointer<Pointer<Uint8>> metaPtr = arena<Pointer<Uint8>>();
      final Pointer<Size> metaLen = arena<Size>();
      final NativeCallException? failed = _compute.calls.failure(
        _b.entries,
        (f) => f(_handle, namesPtr, namesLen, metaPtr, metaLen),
        path: _label,
      );
      if (failed != null) throw _zipFailure(_label, failed);
      final Pointer<Uint8> nPtr = namesPtr.value;
      final int nLen = namesLen.value;
      final Pointer<Uint8> mPtr = metaPtr.value;
      final int mLen = metaLen.value;
      try {
        final Uint8List nameView = nPtr.asTypedListOutOfLine(nLen);
        final int count = ByteData.sublistView(
          nameView,
        ).getUint32(0, Endian.little);
        final List<String> names = decodeUtf8Batch(nameView, 4, count);
        final Uint8List metaView = mPtr.asTypedListOutOfLine(mLen);
        final ByteData metaData = ByteData.sublistView(metaView);
        return List<FfcZipEntry>.unmodifiable(<FfcZipEntry>[
          for (int i = 0; i < count; i++)
            _decodeEntry(i, names[i], metaData, i * _metaStride),
        ]);
      } finally {
        _compute.freeBytes(nPtr, nLen);
        _compute.freeBytes(mPtr, mLen);
      }
    });
    return _entriesCache = result;
  }

  static FfcZipEntry _decodeEntry(
    int index,
    String name,
    ByteData meta,
    int off,
  ) {
    final int size = meta.getUint64(off, Endian.little);
    final int compressed = meta.getUint64(off + 8, Endian.little);
    final int crc = meta.getUint32(off + 16, Endian.little);
    final int flags = meta.getUint32(off + 20, Endian.little);
    return FfcZipEntry(
      index: index,
      name: name,
      uncompressedSize: size,
      compressedSize: compressed,
      crc32: crc,
      isFile: (flags & _flagIsFile) != 0,
      isDirectory: (flags & _flagIsDir) != 0,
      isSymlink: (flags & _flagIsSymlink) != 0,
      isEncrypted: (flags & _flagIsEncrypted) != 0,
      compressionMethod: (flags >> 8) & 0xFFFF,
    );
  }

  /// 按精确条目名查找首个文件条目（未找到返回 null）。
  FfcZipEntry? findFile(String name) {
    for (final FfcZipEntry e in entries) {
      if (e.isFile && e.name == name) return e;
    }
    return null;
  }

  /// 按索引把单个条目解进内存（自动验 CRC-32）。[maxBytes] > 0 时按实际解出量封顶，
  /// 超限抛 [FfcArchiveException]（[FfcArchiveFailure.tooLarge]）。
  Uint8List readEntry(int index, {int maxBytes = 0}) {
    _checkOpen();
    return using((Arena arena) {
      final Pointer<Pointer<Uint8>> outPtr = arena<Pointer<Uint8>>();
      final Pointer<Size> outLen = arena<Size>();
      final NativeCallException? failed = _compute.calls.failure(
        _b.readEntry,
        (f) => f(_handle, index, maxBytes, outPtr, outLen),
        path: _label,
      );
      if (failed != null) throw _zipFailure(_label, failed);
      final Pointer<Uint8> ptr = outPtr.value;
      final int len = outLen.value;
      try {
        return Uint8List.fromList(ptr.asTypedListOutOfLine(len));
      } finally {
        _compute.freeBytes(ptr, len);
      }
    });
  }

  /// 按索引把单个条目流式解到磁盘文件 [destPath]（256 KiB 常量缓冲、自动验 CRC-32、
  /// 失败自动删除半成品），返回实际写出字节数。
  int extractEntry(
    int index,
    String destPath, {
    int maxBytes = 0,
    FfcCancelFlag? cancel,
    FfcArchiveProgress? progress,
  }) {
    _checkOpen();
    return using((Arena arena) {
      int destLen = 0;
      final Pointer<Uint8> d = _utf8(arena, destPath, (int n) => destLen = n);
      final Pointer<Uint64> outWritten = arena<Uint64>();
      final NativeCallException? failed = _compute.calls.failure(
        _b.extractEntry,
        (f) => f(
          _handle,
          index,
          d,
          destLen,
          maxBytes,
          cancel == null
              ? nullptr
              : Pointer<Uint32>.fromAddress(cancel.address),
          progress == null
              ? nullptr
              : Pointer<Uint64>.fromAddress(progress.address),
          outWritten,
        ),
        path: _label,
      );
      if (failed != null) throw _zipFailure(_label, failed);
      return outWritten.value;
    });
  }

  /// 释放原生读取句柄；幂等。
  void close() {
    if (isClosed) return;
    _b.close.fn(_handle);
    _handle = nullptr;
  }
}

/// 原生流式 ZIP 写入器：写磁盘 ZIP（常量缓冲、自动 ZIP64、零临时文件）或内存 ZIP。
///
/// 正常结束前必须调 [finish]（磁盘模式）或 [finishBytes]（内存模式）；不论成败都应在
/// `finally` 里调 [close] 释放原生句柄（幂等）。
final class FfcZipWriter {
  FfcZipWriter._(
    this._compute,
    this._b,
    this._handle,
    this._label, {
    required bool inMemory,
  }) : _inMemory = inMemory;

  /// 创建磁盘流式 ZIP 写入器（自动建父目录）。
  factory FfcZipWriter.createFile(String path, {FushiCompute? library}) {
    final FushiCompute compute = library ?? FushiCompute.require();
    final _ZipRwBindings b = _ZipRwBindings.of(compute);
    final Pointer<Void> handle = using((Arena arena) {
      int pathLen = 0;
      final Pointer<Uint8> p = _utf8(arena, path, (int n) => pathLen = n);
      final Pointer<Pointer<Void>> out = arena<Pointer<Void>>();
      final NativeCallException? failed = compute.calls.failure(
        b.writerCreateFile,
        (f) => f(p, pathLen, out),
        path: path,
      );
      if (failed != null) throw _zipFailure(path, failed);
      return out.value;
    });
    return FfcZipWriter._(compute, b, handle, path, inMemory: false);
  }

  /// 创建内存 ZIP 写入器（封口时用 [finishBytes] 取出字节）。
  factory FfcZipWriter.createInMemory({FushiCompute? library}) {
    final FushiCompute compute = library ?? FushiCompute.require();
    final _ZipRwBindings b = _ZipRwBindings.of(compute);
    final Pointer<Void> handle = using((Arena arena) {
      final Pointer<Pointer<Void>> out = arena<Pointer<Void>>();
      final NativeCallException? failed = compute.calls.failure(
        b.writerCreateMem,
        (f) => f(out),
      );
      if (failed != null) throw _zipFailure('<memory>', failed);
      return out.value;
    });
    return FfcZipWriter._(compute, b, handle, '<memory>', inMemory: true);
  }

  final FushiCompute _compute;
  final _ZipRwBindings _b;
  Pointer<Void> _handle;
  final String _label;
  final bool _inMemory;
  bool _finished = false;

  bool get isClosed => _handle == nullptr;

  void _checkWritable() {
    if (isClosed) throw InvariantError('FfcZipWriter already closed');
    if (_finished) throw InvariantError('FfcZipWriter already finished');
  }

  /// 写入内存字节条目。[level] 为 -1 表示默认压缩级，否则 0..9。
  void addBytes(
    String name,
    List<int> bytes, {
    FfcZipCompression compression = FfcZipCompression.auto,
    int level = -1,
    int unixMode = 0,
    int mtimeSecs = 0,
  }) {
    _checkWritable();
    using((Arena arena) {
      int nameLen = 0;
      final Pointer<Uint8> nPtr = _utf8(arena, name, (int n) => nameLen = n);
      final Pointer<Uint8> dPtr = arena<Uint8>(max(bytes.length, 1));
      dPtr.asTypedListOutOfLine(bytes.length).setRange(0, bytes.length, bytes);
      final NativeCallException? failed = _compute.calls.failure(
        _b.writerAddBytes,
        (f) => f(
          _handle,
          nPtr,
          nameLen,
          dPtr,
          bytes.length,
          compression.code,
          level,
          unixMode,
          mtimeSecs,
        ),
        path: _label,
      );
      if (failed != null) throw _zipFailure(_label, failed);
    });
  }

  /// 流式写入磁盘文件 [srcPath]（256 KiB 常量缓冲，不整文件入内存），返回读入字节数。
  /// [unixMode] / [mtimeSecs] 传 0 时自动沿用源文件元数据。
  int addFile(
    String name,
    String srcPath, {
    FfcZipCompression compression = FfcZipCompression.auto,
    int level = -1,
    int unixMode = 0,
    int mtimeSecs = 0,
    FfcCancelFlag? cancel,
    FfcArchiveProgress? progress,
  }) {
    _checkWritable();
    return using((Arena arena) {
      int nameLen = 0;
      int srcLen = 0;
      final Pointer<Uint8> nPtr = _utf8(arena, name, (int n) => nameLen = n);
      final Pointer<Uint8> sPtr = _utf8(arena, srcPath, (int n) => srcLen = n);
      final Pointer<Uint64> outWritten = arena<Uint64>();
      final NativeCallException? failed = _compute.calls.failure(
        _b.writerAddFile,
        (f) => f(
          _handle,
          nPtr,
          nameLen,
          sPtr,
          srcLen,
          compression.code,
          level,
          unixMode,
          mtimeSecs,
          cancel == null
              ? nullptr
              : Pointer<Uint32>.fromAddress(cancel.address),
          progress == null
              ? nullptr
              : Pointer<Uint64>.fromAddress(progress.address),
          outWritten,
        ),
        path: _label,
      );
      if (failed != null) throw _zipFailure(_label, failed);
      return outWritten.value;
    });
  }

  /// 写入目录条目。
  void addDirectory(String name, {int unixMode = 0, int mtimeSecs = 0}) {
    _checkWritable();
    using((Arena arena) {
      int nameLen = 0;
      final Pointer<Uint8> nPtr = _utf8(arena, name, (int n) => nameLen = n);
      final NativeCallException? failed = _compute.calls.failure(
        _b.writerAddDir,
        (f) => f(_handle, nPtr, nameLen, unixMode, mtimeSecs),
        path: _label,
      );
      if (failed != null) throw _zipFailure(_label, failed);
    });
  }

  /// 封口磁盘 ZIP 写入器（写出中央目录并刷盘）。
  void finish() {
    _checkWritable();
    if (_inMemory) {
      throw ContractError(
        'FfcZipWriter.finish() is for file writers; use finishBytes()',
      );
    }
    final NativeCallException? failed = _compute.calls.failure(
      _b.writerFinish,
      (f) => f(_handle),
      path: _label,
    );
    _finished = true;
    if (failed != null) throw _zipFailure(_label, failed);
  }

  /// 封口内存 ZIP 写入器并返回完整 ZIP 字节。
  Uint8List finishBytes() {
    _checkWritable();
    if (!_inMemory) {
      throw ContractError(
        'FfcZipWriter.finishBytes() is for memory writers; use finish()',
      );
    }
    return using((Arena arena) {
      final Pointer<Pointer<Uint8>> outPtr = arena<Pointer<Uint8>>();
      final Pointer<Size> outLen = arena<Size>();
      final NativeCallException? failed = _compute.calls.failure(
        _b.writerFinishMem,
        (f) => f(_handle, outPtr, outLen),
        path: _label,
      );
      _finished = true;
      if (failed != null) throw _zipFailure(_label, failed);
      final Pointer<Uint8> ptr = outPtr.value;
      final int len = outLen.value;
      try {
        return Uint8List.fromList(ptr.asTypedListOutOfLine(len));
      } finally {
        _compute.freeBytes(ptr, len);
      }
    });
  }

  /// 释放原生写入句柄；幂等。磁盘写入器没有成功 [finish] 就释放时，目标文件一并删掉——
  /// 不留一个能打开、但条目不全的包。
  void close() {
    if (isClosed) return;
    _b.writerClose.fn(_handle);
    _handle = nullptr;
  }
}
