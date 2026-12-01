/// PDFium（pdfrx_engine）在引擎里的唯一初始化入口。
///
/// PDF 的打开、栅格化、文本层读取都在引擎层（`package:pdfrx_engine` 是不依赖 Flutter 的纯 Dart
/// FFI 绑定），app 与无头服务端共用同一份实现。各宿主只差「PDFium 动态库在哪、怎么初始化」：
/// app 要走 `pdfrxFlutterInitialize`（Windows 上还要先钉 `pdfium.dll` 的路径并在主 isolate 试载，
/// 见 app 的 `PdfEngine`），服务端走纯 Dart 的 `pdfrxInitialize` 并指向 bundle 里的库。这一点由
/// 引擎装配的 `pdfium` 钩子交给宿主（[EngineHostBindings.pdfium]）。
///
/// 引擎里打开 PDF 一律经 [openPdfDocument]（内含 [ensurePdfium]）；宿主没装 PDFium（钩子不适用 /
/// 动态库加载失败）时抛 [PdfiumUnavailableException]，文档本身打不开抛
/// [PdfDocumentUnreadableException]，不静默降级。
library;

import 'package:fushi_engine/foundation/engine_host_bindings.dart'
    show HostNotApplicable, HostNotYetWired, HostProvided, engineHostBindings;
import 'package:pdfrx_engine/pdfrx_engine.dart' show PdfDocument, PdfException;

/// 宿主的 PDFium 初始化（幂等；首次调用加载动态库）。
typedef PdfiumInitializer = Future<void> Function();

/// 本宿主没有 PDFium，或 PDFium 动态库加载不了。消息会原样进错误提示，写清原因。
class PdfiumUnavailableException implements Exception {
  const PdfiumUnavailableException(this.reason);

  final String reason;

  @override
  String toString() => 'PDFium is not available: $reason';
}

/// PDF 文档本身打不开：PDFium 解析失败（损坏 / 加密）或没有页。内容问题，换宿主、重试都不会好。
///
/// 引擎 PDF 模块（`package:fushi_engine/pdf/`）把 pdfrx 的 `PdfException` 收成这一个类型往外抛，
/// 调用方按它分类（发现页入库落 `documentUnreadable`、PDF → 漫画报导入失败），不必认 pdfrx 的类型。
class PdfDocumentUnreadableException implements Exception {
  const PdfDocumentUnreadableException(this.reason);

  final String reason;

  @override
  String toString() => 'PDF could not be opened: $reason';
}

/// 打开 [pdfPath]：PDFium 抛的 `PdfException` 收成 [PdfDocumentUnreadableException]，没有页同样
/// 抛它。引擎里打开 PDF 文档的唯一入口（导入 / 栅格化 / 文本层共用）；调用方负责 dispose。
Future<PdfDocument> openPdfDocument(String pdfPath) async {
  await ensurePdfium();
  final PdfDocument document;
  try {
    document = await PdfDocument.openFile(pdfPath);
  } on PdfException catch (e) {
    throw PdfDocumentUnreadableException(e.message);
  }
  if (document.pages.isEmpty) {
    await document.dispose();
    throw PdfDocumentUnreadableException('PDF has no pages: $pdfPath');
  }
  return document;
}

/// 确保本 isolate 的 PDFium 已初始化（经宿主装配的 `pdfium` 钩子）。
///
/// 钩子本身就是「把 PDFium 动态库加载起来」，它失败（随包库缺失、架构不符、符号缺失）一律意味着
/// 本宿主此刻没有 PDF 能力：收成 [PdfiumUnavailableException]（原因带原异常、保留栈），调用方据此
/// 走「本宿主不支持」的终态，而不是当成可重试的偶发错误。
Future<void> ensurePdfium() async {
  switch (engineHostBindings.pdfium) {
    case HostProvided<PdfiumInitializer>(:final PdfiumInitializer value):
      try {
        await value();
      } on PdfiumUnavailableException {
        rethrow;
      } on Object catch (error, stack) {
        Error.throwWithStackTrace(
          PdfiumUnavailableException('PDFium failed to load: $error'),
          stack,
        );
      }
    case HostNotApplicable<PdfiumInitializer>(:final String reason):
      throw PdfiumUnavailableException(reason);
    case HostNotYetWired<PdfiumInitializer>(:final String tracking):
      throw PdfiumUnavailableException('not wired yet ($tracking)');
  }
}
