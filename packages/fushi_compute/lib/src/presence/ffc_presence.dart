import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';
import 'package:fushi_ffi_view/native_call.dart'
    show
        FfiStatus,
        NativeCallException,
        NativeEventPort,
        NativeFn,
        PostCObjectNative;

import '../fushi_compute_library.dart';

/// Discord 动态客户端事件种类（与 native/fushi_compute/src/presence.rs 的 `EVENT_*` 一致）。
enum FfcPresenceEventKind {
  /// 握手成功（Discord 回了 READY）。
  connected(1),

  /// 之前连着、现在断了（Discord 关了 / 退出了）。只在「已连接 → 断开」时发一次。
  disconnected(2),

  /// Discord 确认了一条非空状态。
  activityApplied(3),

  /// Discord 确认了清空。
  activityCleared(4),

  /// Discord 拒了这条状态：[FfcPresenceEvent.code] = Discord 错误码（解析不出为 0）。
  /// 同一个值不会重发，换了新值才再发。
  activityRejected(5);

  const FfcPresenceEventKind(this.code);

  /// 原生侧的事件码。
  final int code;

  static FfcPresenceEventKind? fromCode(int code) {
    for (final FfcPresenceEventKind k in values) {
      if (k.code == code) return k;
    }
    return null;
  }
}

/// 客户端事件。
final class FfcPresenceEvent {
  const FfcPresenceEvent(this.kind, this.code);

  final FfcPresenceEventKind kind;

  /// [FfcPresenceEventKind.activityRejected] 的 Discord 错误码；其余为 0。
  final int code;

  @override
  bool operator ==(Object other) =>
      other is FfcPresenceEvent && other.kind == kind && other.code == code;

  @override
  int get hashCode => Object.hash(kind, code);

  @override
  String toString() => 'FfcPresenceEvent($kind, $code)';
}

typedef _StartC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<NativeFunction<PostCObjectNative>>,
      Int64,
    );
typedef _StartDart =
    int Function(
      Pointer<Uint8>,
      int,
      Pointer<NativeFunction<PostCObjectNative>>,
      int,
    );
typedef _SetC = Int32 Function(Pointer<Uint8>, Size);
typedef _SetDart = int Function(Pointer<Uint8>, int);
typedef _CommandC = Int32 Function();
typedef _CommandDart = int Function();

/// Discord 动态（Rich Presence）本地 IPC 客户端的 Dart 绑定（native `ffc_presence_*`）。
///
/// 客户端在 Rust 里是**进程级单例**（一条工作线程持有连接、握手、重连退避、节流与去重），这里只发粗命令，
/// 不存镜像状态；四个调用都只是加锁存值、唤醒线程，可以在 UI isolate 上直接调（[stop] 最多阻塞约 2 s）。
/// Discord 没装 / 没开 / 被拦都是常态：静默失败，不抛异常，事件只报状态迁移。
///
/// 事件经一个 [NativeEventPort] 回到本 isolate 的 [events]。本客户端有明确的 [stop]，停了就把端口关上
/// （[NativeEventPort.close]；开着的端口会让 isolate 无法退出，无头服务端 / 测试进程会挂住）。原生侧发往
/// 已关端口只是丢消息（BUG-5413 的端口语义不变）。
///
/// 失败按全库唯一的定性（[NativeCalls.check]）：参数不合法是调用契约被破坏，抛 [ArgumentError] 的子类；
/// 没启动时 [setActivity] 的 [FfiStatus.computePresenceNotStarted] 是本域的正常应答，不当失败。
///
/// 全进程只应有一个实例在用（多个实例共用同一个原生客户端，后 [start] 的接走事件）。
final class FfcPresenceClient {
  FfcPresenceClient._(FushiCompute lib)
    : _lib = lib,
      _start = NativeFn(
        'ffc_presence_start',
        (String s) => lib.library.lookupFunction<_StartC, _StartDart>(s),
      ),
      _set = NativeFn(
        'ffc_presence_set',
        (String s) => lib.library.lookupFunction<_SetC, _SetDart>(s),
      ),
      _clear = NativeFn(
        'ffc_presence_clear',
        (String s) => lib.library.lookupFunction<_CommandC, _CommandDart>(s),
      ),
      _stop = NativeFn(
        'ffc_presence_stop',
        (String s) => lib.library.lookupFunction<_CommandC, _CommandDart>(s),
      ),
      _present = NativeFn(
        'ffc_presence_discord_present',
        (String s) => lib.library.lookupFunction<_CommandC, _CommandDart>(s),
      );

  /// 默认库（或给定 [lib]）上的绑定。库不可用或缺符号抛 [NativeLibraryUnavailableError]。
  factory FfcPresenceClient([FushiCompute? lib]) {
    final FushiCompute library = lib ?? FushiCompute.require();
    try {
      return FfcPresenceClient._(library);
    } on ArgumentError catch (e) {
      throw library.missingSymbols('presence', e.message ?? e);
    }
  }

  final FushiCompute _lib;
  final NativeFn<_StartDart> _start;
  final NativeFn<_SetDart> _set;
  final NativeFn<_CommandDart> _clear;
  final NativeFn<_CommandDart> _stop;
  final NativeFn<_CommandDart> _present;

  /// 本机有没有在跑的 Discord（默认 IPC 端点里任一个存在）。只看端点在不在，**不连接、不握手、不发
  /// 任何东西**，与 [start] 无关；Windows 枚举管道名、Unix 只 `lstat`，微秒级，可在 UI isolate 上调。
  bool discordPresent() => _lib.calls.check(_present, (f) => f()) == 1;

  final StreamController<FfcPresenceEvent> _events =
      StreamController<FfcPresenceEvent>.broadcast();

  NativeEventPort? _port;

  /// 客户端事件（广播）。跨 [stop] / [start] 保持同一个流。
  Stream<FfcPresenceEvent> get events => _events.stream;

  void _onMessage(List<int> message) {
    if (message.length != 2) return;
    final FfcPresenceEventKind? k = FfcPresenceEventKind.fromCode(message[0]);
    if (k != null) _events.add(FfcPresenceEvent(k, message[1]));
  }

  /// 启动（或同一 [clientId] 下只把事件改发到本实例）。[clientId] = Discord 应用 ID（纯数字）。
  ///
  /// 换了 [clientId]：原生侧先清空、断开旧连接再以新 ID 重启，想要的状态不带过去，需重新 [setActivity]。
  /// 启动本身不连 Discord，有状态要发才连。[clientId] 不是纯数字抛 [ArgumentError]。
  void start(String clientId) {
    final NativeEventPort port = _port ??= NativeEventPort(
      _onMessage,
      debugName: 'fushi_compute presence',
    );
    _withUtf8(
      clientId,
      (Pointer<Uint8> ptr, int len) => _lib.calls.check(
        _start,
        (f) => f(ptr, len, port.post, port.nativePort),
      ),
    );
  }

  /// 设置想要的状态：[activityJson] 是 Discord `activity` 字段的 JSON 对象（调用方组好，原生侧原样嵌入）。
  /// 最新的为准；原生侧节流（非空状态至少间隔 15 s，只发最新）、去重。没 [start] 时什么也不做。
  /// 不是 JSON 对象抛 [ArgumentError]。
  void setActivity(String activityJson) {
    final NativeCallException? failed = _withUtf8(
      activityJson,
      (Pointer<Uint8> ptr, int len) =>
          _lib.calls.failure(_set, (f) => f(ptr, len)),
    );
    if (failed == null ||
        failed.status == FfiStatus.computePresenceNotStarted) {
      return;
    }
    throw failed;
  }

  /// 清空状态（不受节流，立刻发）。
  void clearActivity() => _lib.calls.check(_clear, (f) => f());

  /// 停止：连着就先清空，再断开、结束原生工作线程（最多阻塞约 2 s），然后关掉事件端口。
  void stop() {
    try {
      _lib.calls.check(_stop, (f) => f());
    } finally {
      _port?.close();
      _port = null;
    }
  }

  /// 按 UTF-8 放进临时原生缓冲区跑 [call]。
  static T _withUtf8<T>(String text, T Function(Pointer<Uint8>, int) call) {
    final Uint8List bytes = utf8.encode(text);
    final Pointer<Uint8> ptr = malloc<Uint8>(max(bytes.length, 1));
    try {
      ptr.asTypedListOutOfLine(bytes.length).setAll(0, bytes);
      return call(ptr, bytes.length);
    } finally {
      malloc.free(ptr);
    }
  }
}
