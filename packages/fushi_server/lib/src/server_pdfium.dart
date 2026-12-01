/// 服务端的 PDFium 初始化（引擎装配的 `pdfium` 钩子）：PDF 导入、PDF → 漫画、PDF 有声书文本层
/// 都在引擎里，与 app 同一份实现，服务端只负责把 PDFium 动态库加载起来。
///
/// bundle（`dart build cli`）里 pdfium_dart 的 native asset 落在 `lib/`，裸名加载找不到，
/// 所以找到随包的那份（[NativeLibraryLoader.locateBundled]，与 onnxruntime 同一套 bundle 候选）
/// 就钉成 [Pdfrx.pdfiumModulePath]；开发环境（`dart run` / `dart test`）没有 bundle，交给
/// pdfium_dart 按 `.dart_tool/native_assets.yaml` 定位。加载失败由 `pdfrxInitialize` 如实抛。
library;

import 'dart:io';

import 'package:fushi_ffi_view/native_library.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

/// 幂等：`pdfrxInitialize` 自己只初始化一次。
Future<void> initServerPdfium() async {
  final String? bundled = NativeLibraryLoader.locateBundled(
    pdfiumLibraryName(),
  );
  if (bundled != null) Pdfrx.pdfiumModulePath ??= bundled;
  await pdfrxInitialize();
}

/// 各平台 PDFium 裸库名（pdfium_dart 的 native asset `libpdfium`，`dart build cli` 放进 bundle/lib）。
String pdfiumLibraryName() {
  if (Platform.isWindows) return 'pdfium.dll';
  if (Platform.isMacOS) return 'libpdfium.dylib';
  return 'libpdfium.so';
}
