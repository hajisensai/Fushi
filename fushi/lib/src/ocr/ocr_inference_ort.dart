/// OCR 侧的 ONNX 会话工厂薄封装。
///
/// 真实现住在共享层：桌面三端 `fushi_asr_onnx_ffi`（dart:ffi），移动端
/// `lib/src/onnx/onnx_inference_ort.dart`（插件），由 `onnx_backend.dart` 按平台挑。
/// 本文件只剩 OCR 特有的两样东西：`fushi.ocr` 日志通道，以及 manga-ocr 下载源
/// 不同导出版本的输入名对齐（[resolveOcrSessionInputs]，经两个后端共有的
/// `resolveInputs` 钩子注入——app 与无头服务端是同一个挂点）。`createOcrSessionWithProviderFallback` /
/// `isLocalOnnxRuntimeAvailable` 保留为转发入口，OCR 调用方与测试零改动。
///
/// 算法层不 import 本文件（依赖 `ocr_inference.dart` 的抽象）。
library;

import 'dart:developer' as developer;
import 'package:flutter/services.dart'
    show BackgroundIsolateBinaryMessenger, RootIsolateToken;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:fushi_engine/ocr/ocr_inference.dart';
export 'package:fushi_engine/ocr/ocr_inference.dart'
    show
        createOcrSessionWithProviderFallback,
        isLocalOnnxRuntimeAvailable,
        kOcrLogName,
        resolveOcrSessionInputs;
import 'package:fushi/src/onnx/onnx_backend.dart';
import 'package:fushi/src/onnx/onnx_inference_ort.dart';

// 本地推理可不可用的那道闸门随共享 ONNX 抽象一起搬进了 fushi_asr_core；本层保留同名
// getter 转发，OCR 调用方与测试零改动。

/// 本子系统统一的 `dart:developer` 日志通道名。
///
/// 用 `dart:developer` 而不是 `debugPrint`：整卷 OCR 跑在 `Isolate.spawn` 出来
/// 的后台 isolate 里，那里没有 Flutter binding，`debugPrint` 的节流实现依赖
/// binding 的 Timer 调度；`developer.log` 在任何 isolate 都可直接用。
Map<String, OcrTensor> _resolveOcrInputs(
  Map<String, OcrTensor> inputs,
  List<String> sessionInputNames,
) {
  return resolveOcrSessionInputs(
    inputs: inputs,
    sessionInputNames: sessionInputNames,
  );
}

/// 移动端（插件后端）的 OCR 会话工厂；桌面走 [buildAppOcrFactory] 里的 FFI 后端。
class OrtOcrSessionFactory extends OrtOnnxSessionFactory {
  OrtOcrSessionFactory({OnnxRuntime? runtime})
    : super(
        runtime: runtime,
        resolveInputs: _resolveOcrInputs,
        logName: kOcrLogName,
      );
}

/// 顶层函数：在后台 isolate 里构造本平台的 OCR 会话工厂
/// （装进引擎 `ocrSessionFactoryBuilder`；只有顶层函数能跨 `Isolate.spawn`）。
OcrSessionFactory buildAppOcrFactory() => buildAppOnnxSessionFactory(
  logName: kOcrLogName,
  resolveInputs: _resolveOcrInputs,
);

/// 顶层函数：后台 isolate 引导——让移动端 flutter_onnxruntime 的 MethodChannel 调用
/// 可从该 isolate 发出（桌面 FFI 后端不需要，挂上也无害）。没有 token 就没有 MethodChannel：后面第一次 ORT 调用会以
/// 「No implementation found」告终，而那条报错完全看不出根因在这里，所以留痕。
void fushiOcrIsolateBootstrap(Object? token) {
  if (token is RootIsolateToken) {
    BackgroundIsolateBinaryMessenger.ensureInitialized(token);
    return;
  }
  developer.log(
    'manga OCR volume job started without a RootIsolateToken; '
    'ORT MethodChannel calls from this isolate will fail',
    name: kOcrLogName,
  );
}
