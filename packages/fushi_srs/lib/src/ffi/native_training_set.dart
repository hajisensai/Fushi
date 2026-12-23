import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_failures/fushi_failures.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

import '../fsrs_engine.dart';
import 'fushi_fsrs_bindings.dart';
import 'fushi_fsrs_library.dart';

/// 留在原生侧的 FSRS 训练集（native/fushi_fsrs/src/training_set.rs）：Dart 这边只有地址与条数，数据不过界。
///
/// 从复习库选出来的用 `SrsCore.trainingSet`；现成的列用 [NativeSrsTrainingSet.of] 建一份。只含地址与整数，可以整个发到
/// 别的 isolate（同一进程、同一份库）；**谁拿到谁负责 [dispose] 一次**，发出去的副本只借用、不释放。
final class NativeSrsTrainingSet implements SrsFsrsTrainingSet {
  NativeSrsTrainingSet._({
    required this.address,
    required this.libraryPath,
    required this.reviewCount,
    required this.cardCount,
    required this.length,
    required this.sampleCount,
  });

  /// 接管原生侧刚交出来的句柄 [address]（归本对象释放）。
  factory NativeSrsTrainingSet.adopt(FushiFsrs library, int address) =>
      using((Arena arena) {
        final Pointer<Size> counts = arena<Size>(4);
        library.bindings.ffsrs_training_set_view.fn(
          Pointer<Void>.fromAddress(address),
          counts,
          nullptr,
        );
        return NativeSrsTrainingSet._(
          address: address,
          libraryPath: library.libraryPath,
          reviewCount: counts[0],
          cardCount: counts[1],
          length: counts[2],
          sampleCount: counts[3],
        );
      });

  /// 把打包好的 [set] 拷进原生侧（六段 TypedData 各拷一次）；列不合法抛 [SrsFsrsException]。
  factory NativeSrsTrainingSet.of(
    FushiFsrs library,
    SrsPackedTrainingSet set,
  ) => using((Arena arena) {
    // 长度为 0 时也分配 1 个元素，原生侧拿到的永远是合法指针。
    int slots(int n) => n == 0 ? 1 : n;
    Pointer<Uint32> u32(Uint32List v) =>
        arena<Uint32>(slots(v.length))
          ..asTypedListOutOfLine(v.length).setAll(0, v);
    final int reviews = set.ratings.length;
    final Int64List? ids = set.cardIds;
    final Pointer<Pointer<Char>> err = arena<Pointer<Char>>()..value = nullptr;
    final FushiFsrsBindings b = library.bindings;
    final Pointer<Void> handle = b.ffsrs_training_set_new.fn(
      arena<Uint8>(slots(reviews))
        ..asTypedListOutOfLine(reviews).setAll(0, set.ratings),
      arena<Float>(slots(reviews))
        ..asTypedListOutOfLine(reviews).setAll(0, set.deltaDays),
      reviews,
      u32(set.cardOffsets),
      ids == null
          ? nullptr
          : (arena<Int64>(slots(ids.length))
              ..asTypedListOutOfLine(ids.length).setAll(0, ids)),
      set.cardCount,
      u32(set.itemCards),
      u32(set.itemLengths),
      set.length,
      err,
    );
    if (handle == nullptr) {
      final Pointer<Char> text = err.value;
      if (text == nullptr) throw const SrsFsrsException('bad training set');
      final String message = text.cast<Utf8>().toDartString();
      b.ffsrs_free_string.fn(text);
      throw SrsFsrsException(message);
    }
    return NativeSrsTrainingSet.adopt(library, handle.address);
  });

  /// 原生句柄的地址。
  final int address;

  /// 建它的那份原生库（[FushiFsrs.libraryPath]）。
  final String? libraryPath;

  /// 全部卡的评审条数。
  final int reviewCount;

  @override
  final int cardCount;

  @override
  final int length;

  /// 带校准条目列时 = [length]，否则 0。
  final int sampleCount;

  bool _disposed = false;

  Pointer<Void> get pointer {
    if (_disposed) {
      throw InvariantError('NativeSrsTrainingSet already disposed');
    }
    return Pointer<Void>.fromAddress(address);
  }

  FushiFsrs get _library => libraryPath == null
      ? FushiFsrs.instance
      : FushiFsrs.load(libraryPath: libraryPath);

  /// 释放原生内存；重复调用无害。用着它的调用要先返回。
  void dispose() {
    if (_disposed) return;
    _library.bindings.ffsrs_training_set_free.fn(pointer);
    _disposed = true;
  }

  T _view<T>(T Function(Pointer<Size> columns) body) => using((Arena arena) {
    final Pointer<Size> counts = arena<Size>(4);
    final Pointer<Size> columns = arena<Size>(11);
    _library.bindings.ffsrs_training_set_view.fn(pointer, counts, columns);
    return body(columns);
  });

  /// 整份拷回 Dart（测试与诊断用；生产路径不把训练集搬过来）。
  SrsPackedTrainingSet packed() => _view((Pointer<Size> c) {
    Uint32List u32(int k, int n) => Uint32List.fromList(
      Pointer<Uint32>.fromAddress(c[k]).asTypedListOutOfLine(n),
    );
    return SrsPackedTrainingSet(
      ratings: Uint8List.fromList(
        Pointer<Uint8>.fromAddress(c[0]).asTypedListOutOfLine(reviewCount),
      ),
      deltaDays: Float32List.fromList(
        Pointer<Float>.fromAddress(c[1]).asTypedListOutOfLine(reviewCount),
      ),
      cardOffsets: u32(2, cardCount + 1),
      cardIds: c[3] == 0
          ? null
          : Int64List.fromList(
              Pointer<Int64>.fromAddress(c[3]).asTypedListOutOfLine(cardCount),
            ),
      itemCards: u32(4, length),
      itemLengths: u32(5, length),
    );
  });

  /// 校准图的条目列（选取时要了 `samples` 才有），各列等长、与条目对齐。
  SrsTrainingSamples samples() => _view((Pointer<Size> c) {
    Int64List i64(int k) => Int64List.fromList(
      Pointer<Int64>.fromAddress(c[k]).asTypedListOutOfLine(sampleCount),
    );
    return (
      ats: i64(6),
      tags: i64(7),
      elapsed: i64(8),
      cards: i64(9),
      actual: i64(10),
    );
  });
}

/// 校准图的条目列：目标评分的时刻（毫秒）、它的复习日志数字 ID（与 RWKV 回放行的标签同一个）、距上一次评分的复习日天数、
/// 卡的数字 id、1 = 记住（评分 > 1）。
typedef SrsTrainingSamples = ({
  Int64List ats,
  Int64List tags,
  Int64List elapsed,
  Int64List cards,
  Int64List actual,
});
