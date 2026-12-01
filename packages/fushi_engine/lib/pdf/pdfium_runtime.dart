/// PDFium（pdfrx_engine）在引擎里的唯一初始化入口。
///
/// PDF 的打开、栅格化、文本层读取都在引擎层（`package:pdfrx_engine` 是不依赖 Flutter 的纯 Dart
/// FFI 绑定），app 与无头服务端共用同一份实现。各宿主只差「PDFium 动态库在哪、怎么初始化」：
/// app 要走 `pdfrxFlutterInitialize`（Windows 上还要先钉 `pdfium.dll` 的路径并在主 isolate 试载，
/// 见 app 的 `PdfEngine`），服务端走纯 Dart 的 `pdfrxInitialize` 并指向 bundle 里的库。这一点由
/// 引擎装配的 `pdfium` 钩子交给宿主（[EngineHostBindings.pdfium]）。
///
/// 引擎里任何碰 `PdfDocument` 的代码先 `await ensurePdfium()`；宿主没装 PDFium（钩子不适用）时
/// 抛 [PdfiumUnavailableException]，不静默降级。
library;

import 'package:fushi_engine/foundation/engine_host_bindings.dart'
    show HostNotApplicable, HostNotYetWired, HostProvided, engineHostBindings;

/// 宿主的 PDFium 初始化（幂等；首次调用加载动态库）。
typedef PdfiumInitializer = Future<void> Function();

/// 本宿主没有 PDFium，或 PDFium 动态库加载不了。消息会原样进错误提示，写清原因。
class PdfiumUnavailableException implements Exception {
  const PdfiumUnavailableException(this.reason);

  final String reason;

  @override
  String toString() => 'PDFium is not available: $reason';
}

/// 确保本 isolate 的 PDFium 已初始化（经宿主装配的 `pdfium` 钩子）。
Future<void> ensurePdfium() async {
  switch (engineHostBindings.pdfium) {
    case HostProvided<PdfiumInitializer>(:final PdfiumInitializer value):
      await value();
    case HostNotApplicable<PdfiumInitializer>(:final String reason):
      throw PdfiumUnavailableException(reason);
    case HostNotYetWired<PdfiumInitializer>(:final String tracking):
      throw PdfiumUnavailableException('not wired yet ($tracking)');
  }
}
