import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

import '../fushi_compute_library.dart';

typedef _UnpackC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Uint32,
      Uint64,
      Pointer<Uint64>,
      Pointer<Uint64>,
    );
typedef _UnpackDart =
    int Function(
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      int,
      int,
      Pointer<Uint64>,
      Pointer<Uint64>,
    );
typedef _InspectC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Uint32>,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _InspectDart =
    int Function(
      Pointer<Uint8>,
      int,
      Pointer<Uint32>,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );

/// native/fushi_compute/src/kindle 的 `ffc_kindle_*` 绑定。
///
/// 符号经 NativeFn 声明（名字写成字面量）：`tool/native_crates.py` 从这些声明派生产物必须导出的符号集。
final class _KindleBindings {
  _KindleBindings._(DynamicLibrary lib)
    : unpack = NativeFn(
        'ffc_kindle_unpack',
        (String s) => lib.lookupFunction<_UnpackC, _UnpackDart>(s),
      ),
      inspect = NativeFn(
        'ffc_kindle_inspect',
        (String s) => lib.lookupFunction<_InspectC, _InspectDart>(s),
      );

  final NativeFn<_UnpackDart> unpack;
  final NativeFn<_InspectDart> inspect;

  static final Expando<_KindleBindings> _cache = Expando<_KindleBindings>();

  static _KindleBindings of(FushiCompute compute) {
    final _KindleBindings? cached = _cache[compute];
    if (cached != null) return cached;
    try {
      return _cache[compute] = _KindleBindings._(compute.library);
    } on ArgumentError catch (e) {
      throw compute.missingSymbols('kindle', e.message ?? e);
    }
  }
}

/// 一次展开写哪些文件（与 kindle/mod.rs 的 `parts` 同值）。
enum FfcKindleParts {
  /// 目录结构、OPF、NCX、章节与样式表。
  documents(1),

  /// 图片与字体。
  media(2),

  all(3);

  const FfcKindleParts(this.mask);

  final int mask;
}

/// Kindle 书打不开的原因。
enum FfcKindleFailure {
  /// 有加密（DRM）：不解密，直接拒绝。
  encrypted,

  /// 是 Kindle 的别种格式（KFX / Topaz / 印刷复刻版）或根本不是 Kindle 书。
  unsupported,

  /// 展开后超过上限。
  tooLarge,

  /// 文件坏了 / 不完整。
  corrupt,
}

/// [ffcKindleUnpackSync] / [ffcKindleInspectSync] 的业务失败。
final class FfcKindleException implements Exception {
  const FfcKindleException(this.failure, this.path, this.status, [this.error]);

  final FfcKindleFailure failure;
  final String path;

  /// 原生返回码（排查用）。
  final int status;

  /// 原生库记下的原因；没有时为 null。
  final NativeError? error;

  @override
  String toString() {
    final String reason = error == null ? '' : ': $error';
    return 'FfcKindleException: ${failure.name} ($status) $path$reason';
  }
}

/// [ffcKindleUnpackSync] 的统计。
final class FfcKindleUnpackStats {
  const FfcKindleUnpackStats({required this.files, required this.bytes});

  final int files;
  final int bytes;
}

/// 不展开正文就读得到的信息。
final class FfcKindleInfo {
  const FfcKindleInfo({required this.opf, required this.images});

  /// 只含元数据的 OPF 文档（与展开出的 `OEBPS/content.opf` 的 `<metadata>` 相同）。
  final String opf;

  /// 图片资源个数（含封面缩略图）。
  final int images;
}

Exception _failure(String path, NativeCallException failed) =>
    switch (failed.status) {
      FfiStatus.computeKindleEncrypted => FfcKindleException(
        FfcKindleFailure.encrypted,
        path,
        failed.status,
        failed.error,
      ),
      FfiStatus.computeKindleUnsupported => FfcKindleException(
        FfcKindleFailure.unsupported,
        path,
        failed.status,
        failed.error,
      ),
      FfiStatus.computeKindleTooLarge => FfcKindleException(
        FfcKindleFailure.tooLarge,
        path,
        failed.status,
        failed.error,
      ),
      FfiStatus.badInput => FfcKindleException(
        FfcKindleFailure.corrupt,
        path,
        failed.status,
        failed.error,
      ),
      _ => failed,
    };

(Pointer<Uint8>, int) _utf8(Arena arena, String text) {
  final List<int> bytes = utf8.encode(text);
  final Pointer<Uint8> p = arena<Uint8>(bytes.length + 1);
  p.asTypedListOutOfLine(bytes.length + 1).setAll(0, bytes);
  return (p, bytes.length);
}

/// 把 Kindle 书 [path]（mobi / azw / azw3：KF7、KF8 与两者混合）展开成 [destDir] 下解开的
/// EPUB 目录树。同步，整本在原生库里一次做完，只该在后台 isolate 里调。
///
/// 分两次调用（先 [FfcKindleParts.documents] 再 [FfcKindleParts.media]）写出的文件与一次
/// [FfcKindleParts.all] 相同。[maxTotalBytes] 按实际写出量强制，0 = 只受原生库自己的上限。
/// 失败抛 [FfcKindleException]（读写失败抛 [NativeIoFailure]）；写了一半的文件不回滚。
FfcKindleUnpackStats ffcKindleUnpackSync(
  String path,
  String destDir, {
  FfcKindleParts parts = FfcKindleParts.all,
  int maxTotalBytes = 0,
  FushiCompute? library,
}) {
  final FushiCompute compute = library ?? FushiCompute.require();
  final _KindleBindings b = _KindleBindings.of(compute);
  return using((Arena arena) {
    final (Pointer<Uint8> source, int sourceLen) = _utf8(arena, path);
    final (Pointer<Uint8> dest, int destLen) = _utf8(arena, destDir);
    final Pointer<Uint64> files = arena<Uint64>();
    final Pointer<Uint64> bytes = arena<Uint64>();
    final NativeCallException? failed = compute.calls.failure(
      b.unpack,
      (f) => f(
        source,
        sourceLen,
        dest,
        destLen,
        parts.mask,
        maxTotalBytes,
        files,
        bytes,
      ),
      path: path,
    );
    if (failed != null) throw _failure(path, failed);
    return FfcKindleUnpackStats(files: files.value, bytes: bytes.value);
  });
}

/// 只读 Kindle 书 [path] 的头部：元数据与图片个数，不解正文、不落盘。失败语义同
/// [ffcKindleUnpackSync]。
FfcKindleInfo ffcKindleInspectSync(String path, {FushiCompute? library}) {
  final FushiCompute compute = library ?? FushiCompute.require();
  final _KindleBindings b = _KindleBindings.of(compute);
  return using((Arena arena) {
    final (Pointer<Uint8> source, int sourceLen) = _utf8(arena, path);
    final Pointer<Uint32> images = arena<Uint32>();
    final Pointer<Pointer<Uint8>> outPtr = arena<Pointer<Uint8>>();
    final Pointer<Size> outLen = arena<Size>();
    final NativeCallException? failed = compute.calls.failure(
      b.inspect,
      (f) => f(source, sourceLen, images, outPtr, outLen),
      path: path,
    );
    if (failed != null) throw _failure(path, failed);
    final Pointer<Uint8> out = outPtr.value;
    final int len = outLen.value;
    try {
      return FfcKindleInfo(
        opf: utf8.decode(out.asTypedListOutOfLine(len)),
        images: images.value,
      );
    } finally {
      compute.freeBytes(out, len);
    }
  });
}
