/// 第一方原生库（`native/` 下的 Rust crate 与 C/C++ 模块）在 Dart 侧的唯一加载层：
/// [NativeLibrarySpec] 描述一个库，[NativeLibraryLoader] 负责候选路径、iOS 进程内符号、ABI 握手、
/// 逐候选失败原因与按 isolate 缓存，失败一律抛 [NativeLibraryUnavailableError]。
library;

export 'src/native_library.dart';
