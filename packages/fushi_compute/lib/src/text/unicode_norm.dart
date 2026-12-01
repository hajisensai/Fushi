import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

import '../fushi_compute_library.dart';

// NFKC 正规化的绑定（`ffc_text_nfkc_batch`，native/fushi_compute/src/unicode_norm.rs）。
//
// 全仓唯一的完整 NFKC：Dart 标准库没有 `String.normalize`，需要完整 NFKC 的一律调这里，
// 不再在 Dart 源码里放映射表。刻意只要子集的折叠（全角 ASCII → 半角、半角片假名 → 全角，
// 已落库的键靠它们，口径不能变）在 `package:fushi_core` 的 `jp_codepoint_fold.dart`。
//
// 唯一的运行时实现：没有 Dart 回退。原生库或符号缺失时首次使用抛
// [FushiComputeUnavailableError]。

typedef _NfkcBatchC =
    Int32 Function(
      Pointer<Uint8>,
      Pointer<Uint32>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _NfkcBatchDart =
    int Function(
      Pointer<Uint8>,
      Pointer<Uint32>,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );

/// Unicode NFKC 正规化（Unicode 版本由原生侧钉死，见 unicode_norm.rs）。
abstract final class UnicodeNormalizer {
  static _NfkcBatchDart? _batch;

  static _NfkcBatchDart _load() {
    final FushiCompute compute = FushiCompute.require();
    // lookup 名写成字符串字面量：verify_abi.sh 从绑定源码抓期望符号集。
    try {
      return compute.library.lookupFunction<_NfkcBatchC, _NfkcBatchDart>(
        'ffc_text_nfkc_batch',
        isLeaf: true,
      );
    } on ArgumentError catch (e) {
      throw compute.missingSymbols('text', e.message ?? e);
    }
  }

  /// [text] 的 NFKC 形式。多条字符串请用 [nfkcBatch]（一次跨 FFI）。
  static String nfkc(String text) => nfkcBatch(<String>[text]).single;

  /// [texts] 逐项做 NFKC，结果与输入同序。整批一次跨 FFI。
  static List<String> nfkcBatch(List<String> texts) {
    final int count = texts.length;
    if (count == 0) return const <String>[];
    final _NfkcBatchDart batch = _batch ??= _load();
    final FushiCompute compute = FushiCompute.require();
    final List<Uint8List> encoded = <Uint8List>[
      for (final String text in texts) utf8.encode(text),
    ];
    int total = 0;
    for (final Uint8List item in encoded) {
      total += item.length;
    }
    final Pointer<Uint8> bytes = calloc<Uint8>(total == 0 ? 1 : total);
    final Pointer<Uint32> offsets = calloc<Uint32>(count + 1);
    final Pointer<Pointer<Uint8>> outPtr = calloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = calloc<Size>();
    try {
      final Uint8List bytesView = bytes.asTypedListOutOfLine(
        total == 0 ? 1 : total,
      );
      final Uint32List offsetsView = offsets.asTypedListOutOfLine(count + 1);
      int cursor = 0;
      for (int i = 0; i < count; i++) {
        offsetsView[i] = cursor;
        bytesView.setAll(cursor, encoded[i]);
        cursor += encoded[i].length;
      }
      offsetsView[count] = cursor;
      final int status = batch(bytes, offsets, count, outPtr, outLen);
      if (status != FfcStatus.ok) {
        throw StateError('ffc_text_nfkc_batch failed with status $status');
      }
      final Pointer<Uint8> out = outPtr.value;
      final int len = outLen.value;
      try {
        final Uint8List view = out.asTypedListOutOfLine(len);
        final ByteData data = ByteData.sublistView(view);
        final int base = 4 * (count + 1);
        return <String>[
          for (int i = 0; i < count; i++)
            utf8.decode(
              Uint8List.sublistView(
                view,
                base + data.getUint32(4 * i, Endian.little),
                base + data.getUint32(4 * (i + 1), Endian.little),
              ),
            ),
        ];
      } finally {
        compute.freeBytes(out, len);
      }
    } finally {
      calloc.free(bytes);
      calloc.free(offsets);
      calloc.free(outPtr);
      calloc.free(outLen);
    }
  }
}
