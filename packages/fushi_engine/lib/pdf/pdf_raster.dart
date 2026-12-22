/// PDF 页栅格化的唯一实现：PDFium（pdfrx_engine）渲染出 BGRA，`fushi_compute` 原生编码。
///
/// 以前栅格化挂在 app 的 Flutter 插件与 dart:ui codec 上（`ImmutableBuffer` → `ImageDescriptor`
/// → `Image.toByteData(png)`），整本「PDF → 漫画」逐页串行编 PNG，引擎和无头服务端都用不了。现在：
///
/// - 渲染：pdfrx_engine 的 `PdfPage.render`（PDFium 调用在 pdfrx 自己的 worker isolate 里）。
/// - 编码：`ffc_image_bgra_encode`（Rust，一次跨 FFI 完成换通道 + JPEG / PNG 编码），放进
///   [runIsolateWithRoots] 的后台 isolate 跑，调用方所在的 isolate（app 里是 UI isolate）只转交像素。
/// - 整本：[rasterizeDocumentToJpegs] 边渲染边把编码 + 落盘交给后台 isolate，最多
///   [kPdfRasterMaxInFlight] 页同时在编（一页 1600 宽的 BGRA 约 14 MB，并发度即内存上限）。
///
/// app 与服务端共用；PDFium 的加载由宿主装配（[ensurePdfium]）。
///
/// @docImport 'package:fushi_engine/pdf/pdfium_runtime.dart';
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart'
    show FfcBgraEncoding, FushiComputeImage;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/foundation/engine_log.dart' show engineLog;
import 'package:fushi_engine/pdf/src/pdf_document_open.dart';
import 'package:fushi_engine/ocr/ocr_types.dart' show OcrRgbaImage;
import 'package:meta/meta.dart';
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

/// 渲染 [page]（等比缩到宽 [targetWidth]，白底）后编码成 [encoding]。渲染 / 编码的运行期失败
/// （[Exception]）记日志并返回 null（调用方决定是整体失败还是无图继续）；[Error]（编码库
/// `fushi_compute` 加载失败的 `NativeLibraryUnavailableError`、编程错误）原样上抛，不当成「这页没图」。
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
  } on Exception catch (e, stack) {
    engineLog.log('PdfRaster.renderPage', e, stack);
    return null;
  }
}

/// [pdfPath] 的页数（打不开 / 没有页抛 [PdfDocumentUnreadableException]）。
Future<int> pdfPageCount(String pdfPath) async {
  final PdfDocument document = await openPdfDocument(pdfPath);
  try {
    return document.pages.length;
  } finally {
    await document.dispose();
  }
}

/// 把 [pdfPath] 的每一页栅格化成 JPEG（宽 [targetWidth]）写进 [outDir]（[pdfPageImageName]），
/// 返回页数。任何一页渲染 / 编码失败即整体抛 [PdfRasterException]（半本漫画比转化失败更糟）；打不开 / 没有页抛
/// [PdfDocumentUnreadableException]。[onProgress] 按页落盘的完成数回报。返回或抛出时没有任何后台编码还在写
/// [outDir]（见 [runPdfRasterPipeline]）。
Future<int> rasterizeDocumentToJpegs(
  String pdfPath,
  Directory outDir, {
  double targetWidth = kPdfPageRasterWidth,
  int quality = kPdfPageJpegQuality,
  int maxInFlight = kPdfRasterMaxInFlight,
  void Function(int done, int total)? onProgress,
}) async {
  final PdfDocument document = await openPdfDocument(pdfPath);
  try {
    final int total = document.pages.length;
    await runPdfRasterPipeline<_RenderedPixels>(
      total: total,
      maxInFlight: maxInFlight,
      render: (int i) => _renderBgra(document.pages[i], targetWidth),
      write: (_RenderedPixels pixels, int i) => _encodeFileInBackground(
        pixels,
        quality,
        p.join(outDir.path, pdfPageImageName(i)),
      ),
      onProgress: onProgress,
    );
    return total;
  } finally {
    await document.dispose();
  }
}

/// 整本栅格化的流水线：在调用方 isolate 里逐页 [render]，把每页交给 [write]（后台编码 + 落盘），
/// 最多 [maxInFlight] 页同时在写。
///
/// 不变式：**不论从哪条路径退出**（[render] 返回 null、[render] 直接抛、某页 [write] 失败），
/// 返回 / 抛出之前都先排空在途的 [write]。调用方失败后会立刻清掉输出目录（`BookFormatRebuild`
/// 清 staging）：还有 isolate 在写的话，Windows 上文件被占删不掉、留下 `.tmp-*` 残留，别的平台
/// 上 isolate 会在目录删掉之后才写进去。三条失败路径（[render] 返回 null、[render] 抛出
/// [Exception]、某页 [write] 以 [Exception] 失败）一律抛 [PdfRasterException]：原异常进
/// [PdfRasterException.cause]，抛出时带原调用栈。[render] / [write] 抛的是 [Error]（编码库加载失败的
/// `NativeLibraryUnavailableError`、编程错误）时同样先排空，再把那个 [Error] 原样抛出，不包成
/// 「这本 PDF 转不了」。
@visibleForTesting
Future<void> runPdfRasterPipeline<P extends Object>({
  required int total,
  required int maxInFlight,
  required Future<P?> Function(int pageIndex) render,
  required Future<void> Function(P pixels, int pageIndex) write,
  void Function(int done, int total)? onProgress,
}) async {
  final int limit = math.max(1, maxInFlight);
  final Set<Future<void>> inFlight = <Future<void>>{};
  // 运行期失败（[Exception]）包成 [PdfRasterException]；其余原样保留。
  final List<(Object, StackTrace)> failures = <(Object, StackTrace)>[];
  int done = 0;
  try {
    for (int i = 0; i < total && failures.isEmpty; i++) {
      final P? pixels;
      try {
        pixels = await render(i);
      } on Exception catch (e, stack) {
        failures.add((
          PdfRasterException('render failed on page ${i + 1}', cause: e),
          stack,
        ));
        break;
      }
      if (pixels == null) {
        failures.add((
          PdfRasterException('render returned no image on page ${i + 1}'),
          StackTrace.current,
        ));
        break;
      }
      final int page = i;
      late final Future<void> job;
      job = write(pixels, page)
          .then(
            (_) => onProgress?.call(++done, total),
            onError: (Object e, StackTrace stack) {
              // 与 render 端同一口径：只有 [Exception] 包成 [PdfRasterException]，其余
              // （[Error]、抛出的非异常对象）原样保留。
              failures.add((
                e is Exception
                    ? PdfRasterException(
                        'encode / write failed on page ${page + 1}',
                        cause: e,
                      )
                    : e,
                stack,
              ));
              engineLog.log('PdfRaster.encodePage', e, stack);
            },
          )
          .whenComplete(() => inFlight.remove(job));
      inFlight.add(job);
      if (inFlight.length >= limit) {
        await Future.any(inFlight);
      }
    }
  } finally {
    // 每个 job 自己接住 write 的失败（记进 failures），这里的 wait 不会抛；[render] 抛的 [Error]
    // 也要等这里排空之后才出去。
    await Future.wait(inFlight.toList());
  }
  if (failures.isNotEmpty) {
    final (Object error, StackTrace stack) = failures.first;
    Error.throwWithStackTrace(error, stack);
  }
}

/// 整本栅格化失败：某页渲染不出图、渲染抛错，或编码 / 落盘失败。调用方（`BookFormatRebuild`）只认
/// 这个类型与 [PdfDocumentUnreadableException] 报导入失败，不拿通用的 [StateError] 兜底。
class PdfRasterException implements Exception {
  const PdfRasterException(this.message, {this.cause});

  final String message;

  /// 原异常（渲染 / 编码 / 写文件抛出的那个）；渲染返回 null 时为 null。
  final Object? cause;

  @override
  String toString() => cause == null
      ? 'Could not rasterise PDF: $message'
      : 'Could not rasterise PDF: $message ($cause)';
}

/// 一页渲染结果：像素已从 PDFium 的缓冲搬进可零拷贝转交给后台 isolate 的 [bgra]。
final class _RenderedPixels {
  const _RenderedPixels(this.bgra, this.width, this.height);

  final TransferableTypedData bgra;
  final int width;
  final int height;
}

/// 原始渲染已应用 PDF 自带旋转。限制长边，避免窄长扫描页分配过大。
Future<OcrRgbaImage?> renderPdfOcrImage(PdfPage page) async {
  if (page.width <= 0 || page.height <= 0) return null;
  final double width = math.min(
    kPdfPageRasterWidth,
    2400.0 * page.width / page.height,
  );
  final _RenderedPixels? pixels = await _renderBgra(page, width);
  return pixels == null ? null : _rgbaInBackground(pixels);
}

Future<OcrRgbaImage> _rgbaInBackground(_RenderedPixels pixels) =>
    runIsolateWithRoots(
      () => OcrRgbaImage(
        width: pixels.width,
        height: pixels.height,
        rgba: FushiComputeImage.instance.bgraToRgba8(
          pixels.bgra.materialize().asUint8List(),
          stride: pixels.width * 4,
          x: 0,
          y: 0,
          width: pixels.width,
          height: pixels.height,
        ),
      ),
    );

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
) => runIsolateWithRoots(() => _encode(pixels, encoding, quality));

Future<void> _encodeFileInBackground(
  _RenderedPixels pixels,
  int quality,
  String dest,
) => runIsolateWithRoots(() => _encodeToFile(pixels, quality, dest));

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
