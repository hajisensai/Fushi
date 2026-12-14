/// app 的 ONNX 后端装配：**唯一**决定「这台设备用哪个后端」的地方。
///
/// - 桌面三端（Windows / Linux / macOS）：dart:ffi 后端 `fushi_asr_onnx_ffi`
///   （hajisensai/fushi-subtitles），与无头服务端同一份实现。运行时由 app 随包
///   （Windows / Linux CMake 的 `onnxruntime.cmake`；macOS 走 Podfile 里的
///   onnxruntime pod，经本进程符号绑定），Windows 的 DirectML core 选择、CUDA
///   插件 EP 注册、显卡探测见 `asr_host/gpu_acceleration.dart`。
/// - 移动端（Android / iOS）：`flutter_onnxruntime` 插件（`onnx_inference_ort.dart`），
///   插件的桌面平台已删（BUG-5667 / 拍板台 design-arch-L3）。
///
/// 别处一律经 [buildAppOnnxSessionFactory] 拿工厂，不直接构造任何一个后端
/// （守卫 `fushi/test/onnx/onnx_desktop_ffi_backend_guard_test.dart`）。
library;

import 'dart:io';

import 'package:fushi_asr_core/asr_core.dart' as asr;
import 'package:fushi_asr_onnx_ffi/asr_onnx_ffi.dart'
    show FfiOnnxSessionFactory, OnnxSessionInputResolver;

import 'package:fushi/src/onnx/onnx_inference_ort.dart';

/// 本平台的 ONNX 走 dart:ffi 后端（桌面三端）。按宿主真实 OS 判，不看
/// `defaultTargetPlatform`：桌面 debug 改了 UI 目标平台也还是桌面进程。
bool get usesFfiOnnxBackend =>
    Platform.isWindows || Platform.isLinux || Platform.isMacOS;

/// 本平台的 ONNX 会话工厂。[resolveInputs] 见 [OnnxSessionInputResolver]
/// （OCR 的 manga-ocr 输入名对齐）；[logName] 是 `dart:developer` 日志通道。
///
/// 是顶层函数可调用的普通函数：后台 isolate（转录 / 整卷 OCR）的工厂构建函数直接
/// 调它，两个后端在 isolate 里都不需要额外引导（插件后端要的
/// `BackgroundIsolateBinaryMessenger` 由各自的 bootstrap 负责）。
asr.OnnxSessionFactory buildAppOnnxSessionFactory({
  String logName = kOnnxLogName,
  OnnxSessionInputResolver? resolveInputs,
}) => usesFfiOnnxBackend
    ? FfiOnnxSessionFactory(logName: logName, resolveInputs: resolveInputs)
    : OrtOnnxSessionFactory(logName: logName, resolveInputs: resolveInputs);
