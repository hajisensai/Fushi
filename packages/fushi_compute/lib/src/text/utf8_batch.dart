import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

import '../fushi_compute_library.dart';

// 「一批字节串 + u32 偏移表」线格式的 Dart 侧唯一实现（包内部）。
//
// 协议见 native/fushi_compute/src/byte_batch.rs：输入是拼起来的字节与 `count + 1` 个 u32 偏移；
// 输出是入口自定的前缀、`count + 1` 个小端 u32 UTF-8 偏移、各项 UTF-8 字节。整批文本类绑定
// （`legacy_text.dart` 的 `decodeBatch`、`unicode_norm.dart` 的 `nfkcBatch`）共用；改协议两边一起改。

/// 原生批量入口的 C 签名：`(bytes, offsets, count, out_ptr, out_len) -> status`。
typedef ByteBatchC =
    Int32 Function(
      Pointer<Uint8>,
      Pointer<Uint32>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );

/// [ByteBatchC] 的 Dart 签名。
typedef ByteBatchDart =
    int Function(
      Pointer<Uint8>,
      Pointer<Uint32>,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );

/// 把 [items] 按协议拼好交给 [entry]（符号名 [symbol] 只用于报错），输出非空时交给 [parse] 解析、
/// 返回它的结果；原生侧回「没有结果」（输出为 NULL）时返回 null。状态码非 OK 抛 [StateError]。
/// 输出缓冲在 [parse] 返回后释放，[parse] 不得留存视图。调用方保证 [items] 非空。
T? callByteBatch<T>(
  FushiCompute compute,
  ByteBatchDart entry,
  String symbol,
  List<Uint8List> items,
  T Function(Uint8List output) parse,
) {
  final int count = items.length;
  int total = 0;
  for (final Uint8List item in items) {
    total += item.length;
  }
  final int capacity = total == 0 ? 1 : total;
  final Pointer<Uint8> bytes = calloc<Uint8>(capacity);
  final Pointer<Uint32> offsets = calloc<Uint32>(count + 1);
  final Pointer<Pointer<Uint8>> outPtr = calloc<Pointer<Uint8>>();
  final Pointer<Size> outLen = calloc<Size>();
  try {
    final Uint8List bytesView = bytes.asTypedListOutOfLine(capacity);
    final Uint32List offsetsView = offsets.asTypedListOutOfLine(count + 1);
    int cursor = 0;
    for (int i = 0; i < count; i++) {
      offsetsView[i] = cursor;
      bytesView.setAll(cursor, items[i]);
      cursor += items[i].length;
    }
    offsetsView[count] = cursor;
    final int status = entry(bytes, offsets, count, outPtr, outLen);
    if (status != FfcStatus.ok) {
      throw StateError('$symbol failed with status $status');
    }
    final Pointer<Uint8> out = outPtr.value;
    final int len = outLen.value;
    if (out == nullptr) return null;
    try {
      return parse(out.asTypedListOutOfLine(len));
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

/// 从 [output] 的 [headerLength] 字节处起解出 [count] 项 UTF-8 字符串（偏移表 + 字节）。
List<String> decodeUtf8Batch(Uint8List output, int headerLength, int count) {
  final ByteData data = ByteData.sublistView(output);
  final int base = headerLength + 4 * (count + 1);
  int offsetAt(int i) => data.getUint32(headerLength + 4 * i, Endian.little);
  return <String>[
    for (int i = 0; i < count; i++)
      utf8.decode(
        Uint8List.sublistView(
          output,
          base + offsetAt(i),
          base + offsetAt(i + 1),
        ),
      ),
  ];
}
