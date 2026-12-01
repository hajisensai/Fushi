/// PDF 页栅格化的唯一实现：PDFium（pdfrx_engine）渲染出 BGRA，`fushi_compute` 原生编码。
///
/// 以前栅格化挂在 app 的 Flutter 插件与 dart:ui codec 上（`ImmutableBuffer` → `ImageDescriptor`
/// → `Image.toByteData(png)`），整本「PDF → 漫画」逐页串行编 PNG，引擎和无头服务端都用不了。现在：
///
/// - 渲染：pdfrx_engine 的 `PdfPage.render`（PDFium 调用在 pdfrx 自己的 worker isolate 里）。
/// - 编码：`ffc_image_bgra_encode`（Rust，一次跨 FFI 完成换通道 + JPEG / PNG 编码），放进
///   [Isolate.run] 的后台 isolate 跑，调用方所在的 isolate（app 里是 UI isolate）只转交像素。
/// - 整本：[rasterizeDocumentToJpegs] 边渲染边把编码 + 落盘交给后台 isolate，最多
///   [kPdfRasterMaxInFlight] 页同时在编（一页 1600 宽的 BGRA 约 14 MB，并发度即内存上限）。
///
/// app 与服务端共用；PDFium 的加载由宿主装配（[ensurePdfium]）。
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart'
    show FfcBgraEncoding, FushiComputeImage;
import 'package:fushi_engine/foundation/engine_log.dart' show engineLog;
import 'package:fushi_engine/pdf/pdfium_runtime.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx_engine/pdfrx_engine.dart';

/// 书架封面的目标宽度（px）：书架格子清晰即可。
const double kPdfCoverRasterWidth = 600;

/// 「PDF → 漫画」逐页页图的目标宽度（px）。比封面大得多：页图要拿去 OCR 再查词，600 宽的
/// 扫描页在识别端就是一团糊。
const double kPdfPageRasterWidth = 1600;

/// 页图 JPEG 质量：漫画页是照片 / 网点类内容，PNG 体积是 JPEG 的数倍，90 对 OCR 与阅读都无损感。
const int kPdfPageJpegQuality = 90;

/// 整本栅格化时同时在后台编码的页数上限（也是同时驻留的整页像素份数）。
const int kPdfRasterMaxInFlight = 3;

/// 整本栅格化出的页图文件名（0 起，6 位补零）。页序 = 文件名序，漫画导入按文件名排页。
String pdfPageImageName(int pageIndex) =>
    'page_${pageIndex.toString().padLeft(6, '0')}.jpg';

/// 渲染 [page]（等比缩到宽 [targetWidth]，白底）后编码成 [encoding]。渲染 / 编码失败记日志并
/// 返回 null（调用方决定是整体失败还是无图继续）。
Future<Uint8List?> renderPdfPage(
  PdfPage page, {
  required double targetWidth,
  required FfcBgraEncoding encoding,
  int quality = kPdfPageJpegQuality,
}) async {
  try {
    final _RenderedPixels? pixels = await _renderBgra(page, targetWidth);
    if (pixels == null) return null;
    return await _encodeInBackground(pixels, encoding, quality);
  } catch (e, stack) {
    engineLog.log('PdfRaster.renderPage', e, stack);
    return null;
  }
}

/// [pdfPath] 的页数。
Future<int> pdfPageCount(String pdfPath) async {
  await ensurePdfium();
  final PdfDocument document = await PdfDocument.openFile(pdfPath);
  try {
    return document.pages.length;
  } finally {
    await document.dispose();
  }
}

/// 把 [pdfPath] 的每一页栅格化成 JPEG（宽 [targetWidth]）写进 [outDir]（[pdfPageImageName]），
/// 返回页数。任何一页渲染 / 编码失败即整体抛错（半本漫画比转化失败更糟）；没有页抛
/// [StateError]。[onProgress] 按页落盘的完成数回报。
Future<int> rasterizeDocumentToJpegs(
  String pdfPath,
  Directory outDir, {
  double targetWidth = kPdfPageRasterWidth,
  int quality = kPdfPageJpegQuality,
  int maxInFlight = kPdfRasterMaxInFlight,
  void Function(int done, int total)? onProgress,
}) async {
  await ensurePdfium();
  final PdfDocument document = await PdfDocument.openFile(pdfPath);
  try {
    final int total = document.pages.length;
    if (total <= 0) {
      throw StateError('PDF has no pages: $pdfPath');
    }
    final int limit = math.max(1, maxInFlight);
    final Set<Future<void>> inFlight = <Future<void>>{};
    final List<Object> failures = <Object>[];
    int done = 0;
    for (int i = 0; i < total && failures.isEmpty; i++) {
      final _RenderedPixels? pixels = await _renderBgra(
        document.pages[i],
        targetWidth,
      );
      if (pixels == null) {
        // 不当场抛：先等已在后台编码的页落完，免得调用方清目录时还有 isolate 在写。
        failures.add('render failed on page ${i + 1}');
        break;
      }
      final String dest = p.join(outDir.path, pdfPageImageName(i));
      late final Future<void> job;
      job = _encodeFileInBackground(pixels, quality, dest)
          .then(
            (_) => onProgress?.call(++done, total),
            onError: (Object e, StackTrace stack) {
              failures.add(e);
              engineLog.log('PdfRaster.encodePage', e, stack);
            },
          )
          .whenComplete(() => inFlight.remove(job));
      inFlight.add(job);
      if (inFlight.length >= limit) {
        await Future.any(inFlight);
      }
    }
    await Future.wait(inFlight.toList());
    if (failures.isNotEmpty) {
      throw StateError('Could not rasterise PDF: ${failures.first}');
    }
    return total;
  } finally {
    await document.dispose();
  }
}

/// 一页渲染结果：像素已从 PDFium 的缓冲搬进可零拷贝转交给后台 isolate 的 [bgra]。
final class _RenderedPixels {
  const _RenderedPixels(this.bgra, this.width, this.height);

  final TransferableTypedData bgra;
  final int width;
  final int height;
}

Future<_RenderedPixels?> _renderBgra(PdfPage page, double targetWidth) async {
  final double scale = page.width > 0 ? targetWidth / page.width : 1.0;
  final PdfImage? rendered = await page.render(
    fullWidth: page.width * scale,
    fullHeight: page.height * scale,
    backgroundColor: 0xFFFFFFFF,
  );
  if (rendered == null) return null;
  try {
    return _RenderedPixels(
      TransferableTypedData.fromList(<TypedData>[rendered.pixels]),
      rendered.width,
      rendered.height,
    );
  } finally {
    rendered.dispose();
  }
}

// 后台 isolate 的入口各自包一层顶层函数：闭包只捕获这几个参数，不把调用方的上下文（打开着的
// PdfDocument 等不能跨 isolate 的对象）带进 isolate 消息。
Future<Uint8List> _encodeInBackground(
  _RenderedPixels pixels,
  FfcBgraEncoding encoding,
  int quality,
) => Isolate.run(() => _encode(pixels, encoding, quality));

Future<void> _encodeFileInBackground(
  _RenderedPixels pixels,
  int quality,
  String dest,
) => Isolate.run(() => _encodeToFile(pixels, quality, dest));

Uint8List _encode(_RenderedPixels pixels, FfcBgraEncoding encoding, int q) =>
    FushiComputeImage.instance.bgraEncode(
      pixels.bgra.materialize().asUint8List(),
      width: pixels.width,
      height: pixels.height,
      encoding: encoding,
      quality: q,
    );

void _encodeToFile(_RenderedPixels pixels, int quality, String dest) {
  final Uint8List jpeg = _encode(pixels, FfcBgraEncoding.jpeg, quality);
  File(dest).writeAsBytesSync(jpeg, flush: true);
}
