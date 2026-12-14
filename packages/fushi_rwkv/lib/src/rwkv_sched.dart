import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_core/fushi_core.dart' show spawnOwnedIsolate;
import 'package:fushi_ffi_view/fushi_ffi_view.dart';
import 'package:fushi_ffi_view/native_call.dart' show NativeFn, FfiStatus;
import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';

import 'fushi_rwkv_library.dart';
import 'rwkv_native.dart';

/// 排程内核（native/fushi_rwkv 的 `sched` 模块）消息通道上的编号。布局的唯一说明在
/// `native/fushi_rwkv/src/sched/mod.rs` 的模块注释；这里只是同一组数字。
abstract final class RwkvSchedWire {
  // 输入消息的种类。
  static const int inCommand = 1;
  static const int inReply = 2;
  static const int inProgress = 3;
  static const int inTimer = 4;

  // 命令。
  static const int cmdStart = 1;
  static const int cmdRebuild = 2;
  static const int cmdRefresh = 3;
  static const int cmdInstant = 4;
  static const int cmdCurrent = 5;
  static const int cmdAnswered = 6;
  static const int cmdPurged = 7;
  static const int cmdClose = 8;

  // 输出记录。
  static const int outStatus = 1;
  static const int outDone = 2;
  static const int outEffect = 3;
  static const int outLog = 4;
  static const int outOpBegin = 5;
  static const int outOpEnd = 6;
  static const int outTimer = 7;
  static const int outCancel = 8;

  // effect（内核让宿主取的数 / 办的事）。
  static const int fxRevision = 1;
  static const int fxTail = 2;
  static const int fxReplay = 3;
  static const int fxAppendRows = 4;
  static const int fxScoreInputs = 5;
  static const int fxQueryRows = 6;
  static const int fxIngesting = 7;
  static const int fxIngestSettled = 8;
  static const int fxDayIndex = 9;
  static const int fxModelReady = 10;
  static const int fxDownload = 11;
  static const int fxDeleteRetired = 12;
  static const int fxRebuildHook = 13;
  static const int fxOpenBackend = 14;
  static const int fxBackend = 15;
  static const int fxQueryRowsAt = 16;

  // 宿主后端模式下的后端调用。
  static const int bkReplay = 1;
  static const int bkAppend = 2;
  static const int bkUnappend = 3;
  static const int bkRewind = 4;
  static const int bkQuery = 5;
  static const int bkClearScores = 6;
  static const int bkLookupScores = 7;
  static const int bkUpdateScores = 8;
  static const int bkRequeryScores = 9;
  static const int bkRemoveScores = 10;
  static const int bkSnapshotToFile = 11;
  static const int bkRestoreFromFile = 12;
  static const int bkReset = 13;
  static const int bkClose = 14;

  // 日志尾巴里一条日志的种类。
  static const int logOther = 0;
  static const int logReview = 1;
  static const int logUndo = 2;
}

/// 写一条消息（小端；`str` / `bytes` = u32 长度 + 内容，`T[]` = u32 个数 + 元素，`opt T` = u8 有无 + T）。
final class RwkvSchedWriter {
  RwkvSchedWriter([int capacity = 64])
    : _bytes = Uint8List(capacity < 16 ? 16 : capacity) {
    _data = ByteData.sublistView(_bytes);
  }

  Uint8List _bytes;
  late ByteData _data;
  int _length = 0;

  int get length => _length;

  void _reserve(int more) {
    final int need = _length + more;
    if (need <= _bytes.length) return;
    int capacity = _bytes.length * 2;
    while (capacity < need) {
      capacity *= 2;
    }
    final Uint8List grown = Uint8List(capacity)..setRange(0, _length, _bytes);
    _bytes = grown;
    _data = ByteData.sublistView(grown);
  }

  void u8(int value) {
    _reserve(1);
    _bytes[_length++] = value;
  }

  void boolean(bool value) => u8(value ? 1 : 0);

  void u32(int value) {
    _reserve(4);
    _data.setUint32(_length, value, Endian.little);
    _length += 4;
  }

  void i64(int value) {
    _reserve(8);
    _data.setInt64(_length, value, Endian.little);
    _length += 8;
  }

  /// 无符号 64 位，按位写（Dart 的 int 只有有符号 64 位）。
  void u64(int value) => i64(value);

  void f32(double value) {
    _reserve(4);
    _data.setFloat32(_length, value, Endian.little);
    _length += 4;
  }

  /// 可空值 = 有无（u8）+ 值：没有时值照样占位（写 0），与内核的 `opt T` 同布局。
  void optI64(int? value) {
    boolean(value != null);
    i64(value ?? 0);
  }

  void raw(Uint8List value) {
    _reserve(value.length);
    _bytes.setRange(_length, _length + value.length, value);
    _length += value.length;
  }

  void bytes(Uint8List value) {
    u32(value.length);
    raw(value);
  }

  void str(String value) => bytes(utf8.encode(value));

  void optStr(String? value) {
    boolean(value != null);
    str(value ?? '');
  }

  void i64s(List<int> values) {
    u32(values.length);
    _reserve(8 * values.length);
    for (final int value in values) {
      _data.setInt64(_length, value, Endian.little);
      _length += 8;
    }
  }

  void u64s(List<int> values) => i64s(values);

  void f32s(List<double> values) {
    u32(values.length);
    _reserve(4 * values.length);
    for (final double value in values) {
      _data.setFloat32(_length, value, Endian.little);
      _length += 4;
    }
  }

  /// 写好的字节（视图，不复制；之后别再往这个 writer 里写）。
  Uint8List take() => Uint8List.sublistView(_bytes, 0, _length);
}

/// 读一段消息；越界抛 [FormatException]。
final class RwkvSchedReader {
  RwkvSchedReader(this._bytes) : _data = ByteData.sublistView(_bytes);

  final Uint8List _bytes;
  final ByteData _data;
  int _at = 0;

  bool get isDone => _at >= _bytes.length;

  int _advance(int size) {
    final int at = _at;
    if (size < 0 || at + size > _bytes.length) {
      throw FormatException(
        'RWKV sched message truncated at $at (+$size of ${_bytes.length})',
      );
    }
    _at = at + size;
    return at;
  }

  int u8() => _bytes[_advance(1)];

  bool boolean() => u8() != 0;

  int u32() => _data.getUint32(_advance(4), Endian.little);

  int i64() => _data.getInt64(_advance(8), Endian.little);

  /// 无符号 64 位的位模式（Dart 的 int 只有有符号 64 位）。
  int u64() => i64();

  double f32() => _data.getFloat32(_advance(4), Endian.little);

  /// 可空值 = 有无（u8）+ 值：没有时值照样占位，要读掉。
  int? optI64() {
    final bool has = boolean();
    final int value = i64();
    return has ? value : null;
  }

  /// 一段带长度的字节（原缓冲上的视图）。
  Uint8List bytes() {
    final int length = u32();
    final int at = _advance(length);
    return Uint8List.sublistView(_bytes, at, at + length);
  }

  /// 之后固定 [length] 个字节（原缓冲上的视图）。
  Uint8List raw(int length) {
    final int at = _advance(length);
    return Uint8List.sublistView(_bytes, at, at + length);
  }

  String str() => utf8.decode(bytes());

  String? optStr() {
    final bool has = boolean();
    final String value = str();
    return has ? value : null;
  }

  Int64List i64s() {
    final int n = u32();
    final int at = _advance(8 * n);
    final Int64List out = Int64List(n);
    for (int i = 0; i < n; i++) {
      out[i] = _data.getInt64(at + 8 * i, Endian.little);
    }
    return out;
  }

  Uint64List u64s() {
    final int n = u32();
    final int at = _advance(8 * n);
    final Uint64List out = Uint64List(n);
    for (int i = 0; i < n; i++) {
      out[i] = _data.getUint64(at + 8 * i, Endian.little);
    }
    return out;
  }

  Uint32List u32s() {
    final int n = u32();
    final int at = _advance(4 * n);
    final Uint32List out = Uint32List(n);
    for (int i = 0; i < n; i++) {
      out[i] = _data.getUint32(at + 4 * i, Endian.little);
    }
    return out;
  }

  Float32List f32s() {
    final int n = u32();
    final int at = _advance(4 * n);
    final Float32List out = Float32List(n);
    for (int i = 0; i < n; i++) {
      out[i] = _data.getFloat32(at + 4 * i, Endian.little);
    }
    return out;
  }
}

/// 内核一段输出里的一条记录。
typedef RwkvSchedRecord = ({int tag, Uint8List body});

/// 把一段输出（[RwkvSchedWorker.outputs] 的一个元素）拆成记录。
Iterable<RwkvSchedRecord> rwkvSchedRecords(Uint8List output) sync* {
  if (output.length <= 1) return;
  final RwkvSchedReader reader = RwkvSchedReader(
    Uint8List.sublistView(output, 1),
  );
  while (!reader.isDone) {
    final int tag = reader.u8();
    yield (tag: tag, body: reader.bytes());
  }
}

/// 这段输出是不是它那条输入的最后一段（第一个字节为 0）。一条输入（[RwkvSchedWorker.send]）对应一段或
/// 几段输出，最后一段之后内核停下来等下一条输入；数「递进去几条、收尾了几条」就知道内核是不是静下来了。
bool rwkvSchedSettles(Uint8List output) => output.isEmpty || output[0] == 0;

/// 排程内核的配置（`frwkv_sched_new` 的入参）。
Uint8List rwkvSchedConfig({
  required String profile,
  required String snapshotDir,
  required int threads,
  required int journalSeed,
  required Duration requeryAfter,
  required bool hostBackend,
  required Duration snapshotIdle,
  required Duration retryAfter,
}) {
  final RwkvSchedWriter w = RwkvSchedWriter()
    ..str(profile)
    ..str(snapshotDir)
    ..u32(threads)
    ..i64(journalSeed)
    ..i64(requeryAfter.inMilliseconds)
    ..boolean(hostBackend)
    ..i64(snapshotIdle.inMilliseconds)
    ..i64(retryAfter.inMilliseconds);
  return w.take();
}

typedef _AllocC = Pointer<Uint8> Function(Size);
typedef _AllocDart = Pointer<Uint8> Function(int);
typedef _NewC = Pointer<Void> Function(Pointer<Uint8>, Size);
typedef _NewDart = Pointer<Void> Function(Pointer<Uint8>, int);
typedef _StepC =
    Pointer<Uint8> Function(Pointer<Void>, Pointer<Uint8>, Size, Pointer<Size>);
typedef _StepDart =
    Pointer<Uint8> Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Size>);
typedef _FreeC = Void Function(Pointer<Void>);
typedef _FreeDart = void Function(Pointer<Void>);
typedef _FreeBytesC = Void Function(Pointer<Uint8>, Size);
typedef _FreeBytesDart = void Function(Pointer<Uint8>, int);
typedef _LastErrorC = Pointer<Utf8> Function();
typedef _FreeStringC = Void Function(Pointer<Utf8>);
typedef _FreeStringDart = void Function(Pointer<Utf8>);

class _Bindings {
  _Bindings(DynamicLibrary lib)
    : alloc = NativeFn(
        'frwkv_sched_alloc',
        (String s) => lib.lookupFunction<_AllocC, _AllocDart>(s),
      ),
      create = NativeFn(
        'frwkv_sched_new',
        (String s) => lib.lookupFunction<_NewC, _NewDart>(s),
      ),
      step = NativeFn(
        'frwkv_sched_step',
        (String s) => lib.lookupFunction<_StepC, _StepDart>(s),
      ),
      free = NativeFn(
        'frwkv_sched_free',
        (String s) => lib.lookupFunction<_FreeC, _FreeDart>(s),
      ),
      freeBytes = NativeFn(
        'frwkv_free_bytes',
        (String s) => lib.lookupFunction<_FreeBytesC, _FreeBytesDart>(s),
      ),
      lastError = NativeFn(
        'frwkv_last_error',
        (String s) => lib.lookupFunction<_LastErrorC, _LastErrorC>(s),
      ),
      freeString = NativeFn(
        'frwkv_free_string',
        (String s) => lib.lookupFunction<_FreeStringC, _FreeStringDart>(s),
      );

  final NativeFn<_AllocDart> alloc;
  final NativeFn<_NewDart> create;
  final NativeFn<_StepDart> step;
  final NativeFn<_FreeDart> free;
  final NativeFn<_FreeBytesDart> freeBytes;
  final NativeFn<Pointer<Utf8> Function()> lastError;
  final NativeFn<_FreeStringDart> freeString;

  /// 调用失败后**紧接着**（同一段同步代码）取线程局部的错误文本。
  String error(String fallback) {
    final Pointer<Utf8> text = lastError.fn();
    if (text == nullptr) return fallback;
    final String message = text.toDartString();
    freeString.fn(text);
    return message;
  }
}

/// 常驻后台 isolate，独占一个排程内核（`frwkv_sched_*`）。
///
/// 内核里的回放要几秒到几十秒，又不是线程安全的，所以它只活在这个 isolate 里。主 isolate 把一条条
/// 输入消息写进原生内存（[send]，内核接管那块内存——大块的回放行因此只复制一次），后台 isolate 逐条
/// 喂给内核、把每段输出发回来（[outputs]）。消息的含义见 [RwkvSchedWire]。
class RwkvSchedWorker {
  RwkvSchedWorker._(this._isolate, this._inputs, this._bindings);

  /// 启动 worker 并建内核。[config] 来自 [rwkvSchedConfig]；[libraryPath] 为 null 走默认定位规则。
  /// 库加载失败抛 [NativeLibraryUnavailableError]，内核建不起来抛 [RwkvNativeException]。
  static Future<RwkvSchedWorker> spawn({
    required Uint8List config,
    String? libraryPath,
  }) async {
    final FushiRwkv library = libraryPath == null
        ? FushiRwkv.instance
        : FushiRwkv.load(libraryPath: libraryPath);
    final _Bindings bindings = _Bindings(library.library);
    final ReceivePort responses = ReceivePort('fushi-rwkv-sched');
    final Isolate isolate = await spawnOwnedIsolate<_Boot>(
      _main,
      _Boot(responses.sendPort, library.libraryPath, config),
      debugName: 'fushi-rwkv-sched',
      errorsAreFatal: false,
      // 未捕获错误：判死——杀掉 isolate，输出流以 [isolateDeath] 出错并结束（见 [_pump]）；
      // 退出（null）= 停了。
      onError: responses.sendPort,
      onExit: responses.sendPort,
    );
    final StreamIterator<Object?> first = StreamIterator<Object?>(responses);
    await first.moveNext();
    final Object? hello = first.current;
    if (hello is! SendPort) {
      responses.close();
      isolate.kill(priority: Isolate.immediate);
      // 启动失败经共享回信信封带回原错误对象（缺库仍是 NativeLibraryUnavailableError）。
      if (hello is IsolateFailure) {
        final (Object error, StackTrace stack) = hello.failure;
        Error.throwWithStackTrace(error, stack);
      }
      throw isolateDeath(hello, 'fushi-rwkv-sched');
    }
    final RwkvSchedWorker worker = RwkvSchedWorker._(isolate, hello, bindings);
    unawaited(worker._pump(first, responses));
    return worker;
  }

  final Isolate _isolate;
  final SendPort _inputs;
  final _Bindings _bindings;
  final StreamController<Uint8List> _outputs = StreamController<Uint8List>();
  final Completer<void> _stopped = Completer<void>();
  bool _closed = false;

  /// 内核的输出，一段一个元素（若干条记录，用 [rwkvSchedRecords] 拆；[rwkvSchedSettles] = 这条输入处理
  /// 完了）。每条输入至少有一段输出，哪怕里面没有记录。内核报错（消息不合布局 / panic 过）时出一个
  /// [RwkvNativeException] 错误，那条输入就此收尾；worker 停下后流结束。
  Stream<Uint8List> get outputs => _outputs.stream;

  Future<void> _pump(
    StreamIterator<Object?> responses,
    ReceivePort port,
  ) async {
    while (await responses.moveNext()) {
      final Object? message = responses.current;
      if (message == null) break;
      if (message is IsolateFailure) {
        final (Object error, StackTrace stack) = message.failure;
        _outputs.addError(error, stack);
        continue;
      }
      if (message is! TransferableTypedData) {
        // 未捕获错误：errorsAreFatal 为 false 时 isolate 其实还活着。宿主这边已经判它死了，就让它
        // 真的死掉，不留一个没人再喂、也没人等的 isolate。
        _isolate.kill(priority: Isolate.immediate);
        _outputs.addError(isolateDeath(message, 'fushi-rwkv-sched'));
        break;
      }
      _outputs.add(message.materialize().asUint8List());
    }
    port.close();
    _closed = true;
    if (!_stopped.isCompleted) _stopped.complete();
    await _outputs.close();
  }

  /// 递一条输入消息：[parts] 依次拼成一条（分段传是为了大块正文不必先在 Dart 里拼一遍）。
  /// worker 已停时什么都不做。
  void send(List<Uint8List> parts) {
    if (_closed) return;
    int length = 0;
    for (final Uint8List part in parts) {
      length += part.length;
    }
    if (length == 0) return;
    final Pointer<Uint8> memory = _bindings.alloc.fn(length);
    if (memory == nullptr) {
      throw RwkvNativeException(
        FfiStatus.panic,
        _bindings.error('frwkv_sched_alloc($length) failed'),
      );
    }
    final Uint8List view = memory.asTypedListOutOfLine(length);
    int at = 0;
    for (final Uint8List part in parts) {
      view.setRange(at, at + part.length, part);
      at += part.length;
    }
    _inputs.send((memory.address, length));
  }

  /// 停掉 worker 并释放内核（先让内核处理完已递进去的消息）。之后 [outputs] 结束。
  Future<void> dispose() async {
    if (!_closed) {
      _closed = true;
      _inputs.send(null);
    }
    await _stopped.future;
    _isolate.kill(priority: Isolate.immediate);
  }
}

class _Boot {
  const _Boot(this.reply, this.libraryPath, this.config);
  final SendPort reply;
  final String? libraryPath;
  final Uint8List config;
}

Future<void> _main(_Boot boot) async {
  final _Bindings bindings;
  final Pointer<Void> sched;
  try {
    final FushiRwkv library = boot.libraryPath == null
        ? FushiRwkv.instance
        : FushiRwkv.load(libraryPath: boot.libraryPath);
    bindings = _Bindings(library.library);
    final int length = boot.config.length;
    final Pointer<Uint8> config = malloc<Uint8>(length == 0 ? 1 : length);
    try {
      config.asTypedListOutOfLine(length).setAll(0, boot.config);
      sched = bindings.create.fn(config, length);
      if (sched == nullptr) {
        // frwkv_sched_new 只回空指针、不带返回码（BUG-5681）；它的失败来自 config 字节不合布局。
        throw RwkvNativeException(
          FfiStatus.badInput,
          bindings.error('frwkv_sched_new failed'),
        );
      }
    } finally {
      malloc.free(config);
    }
  } catch (error, stack) {
    IsolateFailure.send(boot.reply, error, stack);
    return;
  }
  final ReceivePort inputs = ReceivePort();
  boot.reply.send(inputs.sendPort);
  final Pointer<Size> outLength = malloc<Size>();
  await for (final Object? message in inputs) {
    if (message == null) break;
    final (int address, int length) = message as (int, int);
    Pointer<Uint8> input = Pointer<Uint8>.fromAddress(address);
    int inputLength = length;
    // 输出第一个字节非 0 = 内核刚把「开始」之类的记录交出来、还有活要干：先把这段发走，再用空消息接着跑。
    while (true) {
      final Pointer<Uint8> out = bindings.step.fn(
        sched,
        input,
        inputLength,
        outLength,
      );
      if (out == nullptr) {
        IsolateFailure.send(
          boot.reply,
          // frwkv_sched_step 只回空指针、不带返回码（BUG-5681）：与 develop 合并前的语义一致按 panic 报。
          RwkvNativeException(
            FfiStatus.panic,
            bindings.error('frwkv_sched_step failed'),
          ),
          StackTrace.current,
        );
        break;
      }
      final int n = outLength.value;
      final bool more = n > 0 && out[0] != 0;
      final TransferableTypedData output = TransferableTypedData.fromList(
        <Uint8List>[out.asTypedListOutOfLine(n)],
      );
      bindings.freeBytes.fn(out, n);
      boot.reply.send(output);
      if (!more) break;
      input = nullptr;
      inputLength = 0;
    }
  }
  inputs.close();
  bindings.free.fn(sched);
  malloc.free(outLength);
  boot.reply.send(null);
}
