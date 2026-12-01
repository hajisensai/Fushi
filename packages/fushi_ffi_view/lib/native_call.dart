/// 第一方 Rust 原生库的调用约定在 Dart 侧的唯一实现：全库同一套返回码 [FfiStatus]、结构化报错
/// [NativeError]（`<p>_last_error` / JSON 错误信封）、「交出字节」调用 [NativeCalls]。
library;

export 'src/native_call.dart';
