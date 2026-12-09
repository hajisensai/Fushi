import 'dart:ffi';
import 'dart:isolate';

/// `Dart_PostCObject`（`NativeApi.postCObject` 的类型）。
typedef PostCObjectNative = Int8 Function(Int64, Pointer<Dart_CObject>);

/// `void (*)(void*)` 形态的 C 回调（libmpv 的唤醒回调等）。
typedef PortWakeupNative = Void Function(Pointer<Void>);

/// 原生线程把事件发回本 isolate 的唯一通道（全部第一方原生库共用，Rust 侧是
/// `native/fushi_ffi_core/src/dart_port.rs`）：一个 [ReceivePort]，原生侧拿它的 [SendPort.nativePort]
/// 与 `NativeApi.postCObject` 发消息。
///
/// 取代 `NativeCallable.listener`（BUG-5413，反馈 Wgbo462Sfc）：listener 归属创建它的 isolate，
/// isolate 一销毁 VM 就删掉它，进程级的原生工作线程之后再调，VM 直接 abort 整个进程（Android 上
/// audio_service 在 Activity 走后销毁 FlutterEngine、进程留在后台，就是这样闪退的）。端口则随 isolate
/// 关闭，原生侧发往已关端口只是丢消息；下一个 isolate 登记自己的端口即可。
///
/// 放在 fushi_ffi_view（而不是某个原生库的绑定包）里：任何长驻、带回调的原生库（fushi_compute 的
/// 超分 / 音乐分析，以后的 rwkv、音乐扫描）都从这里取，不反向依赖别的绑定包。
final class NativeEventPort {
  /// 每条消息（原生侧发的 `int` 列表）交给 [onMessage]。端口与本 isolate 同生命周期、不关闭：
  /// 进程级引擎随时可能发事件（与之前「建一次、永不关闭」的 callable 一样）。[debugName] 只进
  /// [ReceivePort] 的调试名。
  NativeEventPort(
    void Function(List<int> message) onMessage, {
    String debugName = 'native events',
  }) : _port = ReceivePort(debugName) {
    _port.listen((Object? message) {
      if (message is List) onMessage(message.cast<int>());
    });
  }

  final ReceivePort _port;

  /// 关掉端口（有明确停止命令的原生客户端停了之后用，如 Discord 动态）：开着的端口会让 isolate
  /// 无法退出（无头服务端 / 测试进程挂住）。之后原生侧发来的消息只是丢掉；幂等。
  void close() => _port.close();

  /// 交给原生侧的端口号。
  int get nativePort => _port.sendPort.nativePort;

  /// 交给原生侧的发送入口（VM 的进程级函数，不随 isolate 失效）。
  Pointer<NativeFunction<PostCObjectNative>> get post => NativeApi.postCObject;
}
