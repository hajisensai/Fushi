import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_failures/fushi_failures.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

import '../fushi_compute_library.dart';

typedef _OpenC = Pointer<Void> Function(Int64);
typedef _OpenDart = Pointer<Void> Function(int);
typedef _CloseC = Void Function(Pointer<Void>);
typedef _CloseDart = void Function(Pointer<Void>);
typedef _ApplyC =
    Int32 Function(
      Pointer<Void>,
      Pointer<Int64>,
      Size,
      Pointer<Uint32>,
      Size,
      Pointer<Uint16>,
      Size,
    );
typedef _ApplyDart =
    int Function(
      Pointer<Void>,
      Pointer<Int64>,
      int,
      Pointer<Uint32>,
      int,
      Pointer<Uint16>,
      int,
    );
typedef _ViewC =
    Int32 Function(
      Pointer<Void>,
      Pointer<Int64>,
      Size,
      Pointer<Uint32>,
      Size,
      Pointer<Uint16>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _ViewDart =
    int Function(
      Pointer<Void>,
      Pointer<Int64>,
      int,
      Pointer<Uint32>,
      int,
      Pointer<Uint16>,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );

/// `ffc_stats_apply` / `ffc_stats_view` 的输入打包器：整数流 + 字符串流（UTF-16 码元首尾
/// 相接 + 每个字符串的结束偏移）。字段与顺序见 `native/fushi_compute/src/stats.rs` 文件头；
/// 写什么、按什么顺序写由唯一调用方（`fushi_engine` 的统计事实面）决定。
final class FfcStatInput {
  Int64List _ints = Int64List(256);
  int _intCount = 0;
  Uint32List _ends = Uint32List(256);
  int _strCount = 0;
  Uint16List _text = Uint16List(4096);
  int _textLen = 0;

  /// 追加一个整数。
  void int64(int value) {
    if (_intCount == _ints.length) {
      _ints = Int64List(_ints.length * 2)..setAll(0, _ints);
    }
    _ints[_intCount++] = value;
  }

  /// 追加一个字符串（按 UTF-16 码元原样，不经 UTF-8）。
  void string(String value) {
    final int n = value.length;
    if (_textLen + n > _text.length) {
      int next = _text.length * 2;
      while (next < _textLen + n) {
        next *= 2;
      }
      _text = Uint16List(next)..setAll(0, _text);
    }
    if (n > 0) _text.setRange(_textLen, _textLen + n, value.codeUnits);
    _textLen += n;
    if (_strCount == _ends.length) {
      _ends = Uint32List(_ends.length * 2)..setAll(0, _ends);
    }
    _ends[_strCount++] = _textLen;
  }

  /// 把三块缓冲拷进原生内存跑 [body]，返回后即释放。
  T _withNative<T>(
    T Function(
      Pointer<Int64> ints,
      int nInts,
      Pointer<Uint32> ends,
      int nEnds,
      Pointer<Uint16> text,
      int nText,
    )
    body,
  ) {
    // 长度为 0 时也交非空指针（原生侧只对空指针报错）。
    final Pointer<Int64> ints = malloc<Int64>(_intCount == 0 ? 1 : _intCount);
    final Pointer<Uint32> ends = malloc<Uint32>(_strCount == 0 ? 1 : _strCount);
    final Pointer<Uint16> text = malloc<Uint16>(_textLen == 0 ? 1 : _textLen);
    try {
      ints.asTypedListOutOfLine(_intCount).setRange(0, _intCount, _ints);
      ends.asTypedListOutOfLine(_strCount).setRange(0, _strCount, _ends);
      text.asTypedListOutOfLine(_textLen).setRange(0, _textLen, _text);
      return body(ints, _intCount, ends, _strCount, text, _textLen);
    } finally {
      malloc.free(ints);
      malloc.free(ends);
      malloc.free(text);
    }
  }
}

/// `ffc_stats_view` 的快照：整数流 + 字符串表（整数流里的字符串是表下标）。
final class FfcStatSnapshot {
  FfcStatSnapshot._(this.ints, this.strings);

  factory FfcStatSnapshot._decode(Uint8List bytes) {
    if (bytes.length < 24) {
      throw InvariantError('ffc_stats_view: short output (${bytes.length})');
    }
    // 整块拷贝在 Dart 堆上从 0 偏移起，三段各按自身宽度对齐（见 stats.rs 文件头）。
    final ByteBuffer buffer = bytes.buffer;
    final int base = bytes.offsetInBytes;
    final Uint64List header = buffer.asUint64List(base, 3);
    final int nInts = header[0];
    final int nEnds = header[1];
    final int nText = header[2];
    final int endsOffset = 24 + nInts * 8;
    final int textOffset = endsOffset + nEnds * 4;
    if (textOffset + nText * 2 != bytes.length) {
      throw InvariantError('ffc_stats_view: inconsistent output length');
    }
    final Uint32List ends = buffer.asUint32List(base + endsOffset, nEnds);
    final Uint16List text = buffer.asUint16List(base + textOffset, nText);
    return FfcStatSnapshot._(
      buffer.asInt64List(base + 24, nInts),
      List<String>.generate(
        nEnds,
        (int i) =>
            String.fromCharCodes(text, i == 0 ? 0 : ends[i - 1], ends[i]),
        growable: false,
      ),
    );
  }

  final Int64List ints;
  final List<String> strings;
}

/// `ffc_stats_*`（`native/fushi_compute/src/stats.rs`）的域绑定（符号 lookup 一次，每
/// isolate 一份）。
///
/// 硬依赖、没有 Dart 回退：库不可用或缺符号时抛 [NativeLibraryUnavailableError]。
final class _StatsBindings {
  _StatsBindings(this.compute)
    : open = NativeFn(
        'ffc_stats_open',
        (String s) => compute.library.lookupFunction<_OpenC, _OpenDart>(s),
      ),
      close = NativeFn(
        'ffc_stats_close',
        (String s) => compute.library.lookupFunction<_CloseC, _CloseDart>(s),
      ),
      apply = NativeFn(
        'ffc_stats_apply',
        (String s) => compute.library.lookupFunction<_ApplyC, _ApplyDart>(s),
      ),
      view = NativeFn(
        'ffc_stats_view',
        (String s) => compute.library.lookupFunction<_ViewC, _ViewDart>(s),
      ),
      finalizer = NativeFinalizer(
        NativeFn(
          'ffc_stats_close',
          (String s) => compute.library.lookup<NativeFunction<_CloseC>>(s),
        ).fn.cast(),
      );

  final FushiCompute compute;
  final NativeFn<_OpenDart> open;
  final NativeFn<_CloseDart> close;
  final NativeFn<_ApplyDart> apply;
  final NativeFn<_ViewDart> view;
  final NativeFinalizer finalizer;

  static _StatsBindings? _instance;

  static _StatsBindings get instance {
    final _StatsBindings? b = _instance;
    if (b != null) return b;
    final FushiCompute compute = FushiCompute.require();
    try {
      return _instance = _StatsBindings(compute);
    } on ArgumentError catch (e) {
      throw compute.missingSymbols('stats', e.message ?? e);
    }
  }
}

/// Rust 持有的统计派生状态（`ffc_stats_open`）：一个（库, Profile）的事实表与由它们派生的各面。
///
/// 句柄在进程内有效，可以在另一个 isolate 里用：后台 isolate 建好、装满后 [release] 出地址，
/// 调用方 isolate [FfcStatState.adopt] 接手所有权；反过来调用方把 [address] 借给后台 isolate
/// （[FfcStatState.borrow]）时自己仍是所有者，借用期间不得使用或关闭。
///
/// 任何一次调用抛错之后状态都不再可信，所有者必须 [close] 它重建。
final class FfcStatState implements Finalizable {
  FfcStatState._(this._handle, {required bool owned}) : _owned = owned {
    if (owned) _b.finalizer.attach(this, _handle, detach: this);
  }

  /// 新建一份空状态；[gapMs] 是会话归并间隔。
  factory FfcStatState.open({required int gapMs}) {
    final _StatsBindings b = _StatsBindings.instance;
    return FfcStatState._(
      b.compute.calls.handle(b.open, (f) => f(gapMs)),
      owned: true,
    );
  }

  /// 接手另一个 isolate [release] 出来的状态。
  FfcStatState.adopt(int address)
    : this._(Pointer<Void>.fromAddress(address), owned: true);

  /// 借用别的 isolate 持有的状态：不管释放。
  FfcStatState.borrow(int address)
    : this._(Pointer<Void>.fromAddress(address), owned: false);

  final _StatsBindings _b = _StatsBindings.instance;
  final Pointer<Void> _handle;
  bool _owned;
  bool _closed = false;

  int get address {
    _checkOpen();
    return _handle.address;
  }

  void _checkOpen() {
    if (_closed) throw InvariantError('FfcStatState is closed');
  }

  /// 交出所有权（给 [FfcStatState.adopt]）；之后本对象不可用。
  int release() {
    _checkOpen();
    if (_owned) _b.finalizer.detach(this);
    _owned = false;
    _closed = true;
    return _handle.address;
  }

  /// 立即释放（幂等；借来的只作废本对象）。
  void close() {
    if (_closed) return;
    _closed = true;
    if (!_owned) return;
    _b.finalizer.detach(this);
    _b.close.fn(_handle);
  }

  /// 应用一批改动。输入格式不符抛 [NativeInputRejected]。
  void apply(FfcStatInput input) {
    _checkOpen();
    input._withNative(
      (ints, nInts, ends, nEnds, text, nText) => _b.compute.calls.check(
        _b.apply,
        (f) => f(_handle, ints, nInts, ends, nEnds, text, nText),
      ),
    );
  }

  /// 按请求取快照。
  FfcStatSnapshot view(FfcStatInput request) {
    _checkOpen();
    return FfcStatSnapshot._decode(
      request._withNative(
        (ints, nInts, ends, nEnds, text, nText) => _b.compute.calls.callBytes(
          _b.view,
          (f, outPtr, outLen) =>
              f(_handle, ints, nInts, ends, nEnds, text, nText, outPtr, outLen),
        ),
      ),
    );
  }
}
