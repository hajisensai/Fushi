import 'dart:ffi';

import 'package:fushi_ffi_view/native_call.dart'
    show NativeFn, PortWakeupNative;

import '../fushi_compute_library.dart';

/// 本库的 `ffc_port_wakeup`：交给只认 `void (*)(void*)` 的 C 库当回调，`d` 指向
/// `{ Pointer postCObject; Int64 port; Int64 value; }`（C 布局，`dart_port.rs` 的 `PortWakeup`；
/// media_kit 补丁里的 `PortWakeupData`），每次被调就把 `value` 作为一个 `int` 发到 `port`。
/// 接收的 isolate 没了也安全。
///
/// 库缺这个符号（比绑定旧）抛 [NativeLibraryUnavailableError]。
Pointer<NativeFunction<PortWakeupNative>> fushiComputePortWakeup([
  FushiCompute? lib,
]) {
  final FushiCompute library = lib ?? FushiCompute.require();
  try {
    return NativeFn(
      'ffc_port_wakeup',
      (String s) => library.library.lookup<NativeFunction<PortWakeupNative>>(s),
    ).fn;
  } on ArgumentError catch (e) {
    throw library.missingSymbols('dart_port', e.message ?? e);
  }
}
