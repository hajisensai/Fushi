/// 引擎 PDF 模块内部：打开 PDF 文档、交出 pdfrx 的 [PdfDocument]。
///
/// 交出 [PdfDocument] / `PdfPage` 就等于交出「自己渲染页面」的能力，所以这个入口只给
/// `packages/fushi_engine/lib/pdf/` 里的实现用（导入 / 栅格化 / 文本层），不放在公开库里；
/// app 与服务端只经引擎的粗粒度出口（`pdf_raster.dart` 的 `renderPdfPage` /
/// `rasterizeDocumentToJpegs`、`pdf_text_layer.dart`、`pdf_importer.dart`）。守卫
/// `fushi/test/pdf/pdf_raster_ownership_guard_test.dart` 锁住调用面。
library;

import 'package:fushi_engine/pdf/pdfium_runtime.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart' show PdfDocument, PdfException;

/// 打开 [pdfPath]：PDFium 抛的 `PdfException` 收成 [PdfDocumentUnreadableException]，没有页同样
/// 抛它；宿主没有 PDFium 抛 [PdfiumUnavailableException]（经 [ensurePdfium]）。调用方负责 dispose。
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
