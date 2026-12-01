import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import '../fushi_compute_library.dart';
import 'utf8_batch.dart';

// NFKC 正规化的绑定（`ffc_text_nfkc_batch`，native/fushi_compute/src/unicode_norm.rs）。
//
// 全仓唯一的完整 NFKC：Dart 标准库没有 `String.normalize`，需要完整 NFKC 的一律调这里，
// 不再在 Dart 源码里放映射表。刻意只要子集的折叠（全角 ASCII → 半角、半角片假名 → 全角，
// 已落库的键靠它们，口径不能变）在同包的 `text/jp_codepoint_fold.dart`。
//
// 唯一的运行时实现：没有 Dart 回退。原生库或符号缺失时首次使用抛
// [FushiComputeUnavailableError]。

/// Unicode NFKC 正规化（Unicode 版本由原生侧钉死，见 unicode_norm.rs）。
abstract final class UnicodeNormalizer {
  static ByteBatchDart? _batch;

  static ByteBatchDart _load() {
    final FushiCompute compute = FushiCompute.require();
    // lookup 名写成字符串字面量：verify_abi.sh 从绑定源码抓期望符号集。
    try {
      return compute.library.lookupFunction<ByteBatchC, ByteBatchDart>(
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
    final ByteBatchDart batch = _batch ??= _load();
    return callByteBatch<List<String>>(
      FushiCompute.require(),
      batch,
      'ffc_text_nfkc_batch',
      <Uint8List>[for (final String text in texts) utf8.encode(text)],
      (Uint8List output) => decodeUtf8Batch(output, 0, count),
    )!;
  }
}
