/// PDF 文字层 → 漫画页图坐标的逐字字形（「PDF → 漫画」后把 PDF 自带文字层写进 `manga.json`）。
///
/// 读取段在引擎（与 [loadPdfTextSections] 同一模块、同一份 PDFium），app 与服务端共用；`manga.json`
/// 的串行化回写归调用方。坐标换算与 pdfrx 的 `PdfRect.toRect(page:, scaledPageSize:)` 逐式一致
/// （处理 `/Rotate` 与 PDF 左下原点 → 页图左上原点），但不依赖 Flutter 的 `Rect` / `Size`。
library;

import 'package:fushi_engine/media/manga/manga_pdf_text_layer.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/pdf/src/pdf_document_open.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

/// 读 [pdfPath] 每一页的文字层，按 [pageSizes]（对应页图的像素尺寸）换算成页图坐标。
///
/// 返回的外层列表与 PDF 页序一致（长度 = PDF 页数）。页数与 [pageSizes] 对不上时每页返回空，
/// 由 `applyPdfTextLayer` 记版本、不套块。
Future<List<List<PdfTextLayerGlyph>>> loadPdfTextLayerGlyphs(
  String pdfPath,
  List<MokuroSize> pageSizes,
) async {
  final PdfDocument document = await openPdfDocument(pdfPath);
  try {
    final List<PdfPage> pages = document.pages;
    if (pages.length != pageSizes.length) {
      return <List<PdfTextLayerGlyph>>[
        for (int i = 0; i < pages.length; i++) const <PdfTextLayerGlyph>[],
      ];
    }
    final List<List<PdfTextLayerGlyph>> result = <List<PdfTextLayerGlyph>>[];
    for (int i = 0; i < pages.length; i++) {
      final PdfPage page = pages[i];
      final PdfPageRawText? raw = await page.loadText();
      final MokuroSize size = pageSizes[i];
      if (raw == null || size.isEmpty) {
        result.add(const <PdfTextLayerGlyph>[]);
        continue;
      }
      // 页图是按页面比例等比栅格化的（pdf_raster.dart），按页图高度缩放即与像素对齐。
      final double scale = size.height / page.height;
      result.add(
        pdfTextLayerGlyphs(raw.fullText, <MokuroRect>[
          for (final PdfRect rect in raw.charRects)
            pdfRectToPageImageRect(rect, page, scale),
        ]),
      );
    }
    return result;
  } finally {
    await document.dispose();
  }
}

/// PDF 页坐标（左下原点，未旋转）→ 页图坐标（左上原点，已按 `/Rotate` 旋转，乘 [scale]）。
MokuroRect pdfRectToPageImageRect(PdfRect rect, PdfPage page, double scale) {
  final PdfRect rotated = rect.rotate(page.rotation.index, page);
  return MokuroRect.fromLTRB(
    rotated.left * scale,
    (page.height - rotated.top) * scale,
    rotated.right * scale,
    (page.height - rotated.bottom) * scale,
  );
}
