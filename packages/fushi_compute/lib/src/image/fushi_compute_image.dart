import 'dart:ffi';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_failures/fushi_failures.dart' show ContractError;
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

import '../fushi_compute_library.dart';
import '../native_scratch.dart';

/// 缩放插值，取值与 native/fushi_compute/src/image.rs 的 `INTERP_*` 一致，语义同
/// `package:image` 的 `Interpolation`（不支持 cubic）。
enum FfcInterpolation {
  nearest(0),
  linear(1),
  average(2);

  const FfcInterpolation(this.code);

  final int code;
}

typedef _ResizeC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Size,
      Uint32,
      Uint32,
      Uint32,
      Uint32,
      Uint32,
      Pointer<Uint8>,
      Size,
      Uint32,
      Uint32,
      Int32,
    );
typedef _ResizeDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      int,
      int,
      int,
      int,
      int,
      Pointer<Uint8>,
      int,
      int,
      int,
      int,
    );
typedef _ResizeChwC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Size,
      Uint32,
      Uint32,
      Uint32,
      Uint32,
      Uint32,
      Uint32,
      Uint32,
      Int32,
      Uint32,
      Uint32,
      Int32,
      Int32,
      Uint32,
      Int32,
      Pointer<Double>,
      Pointer<Double>,
      Pointer<Float>,
      Size,
    );
typedef _ResizeChwDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      int,
      int,
      int,
      int,
      int,
      int,
      int,
      int,
      int,
      int,
      int,
      int,
      int,
      int,
      Pointer<Double>,
      Pointer<Double>,
      Pointer<Float>,
      int,
    );
typedef _ToRgbaC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Uint32,
      Uint32,
      Uint32,
      Pointer<Uint8>,
      Size,
    );
typedef _ToRgbaDart =
    int Function(Pointer<Uint8>, int, int, int, int, Pointer<Uint8>, int);
typedef _BgraToRgbaC =
    Int32 Function(Pointer<Uint8>, Size, Size, Uint32, Uint32);
typedef _BgraToRgbaDart = int Function(Pointer<Uint8>, int, int, int, int);
typedef _BackdropSubjectC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Uint32,
      Uint32,
      Pointer<Double>,
      Pointer<Int32>,
    );
typedef _BackdropSubjectDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      int,
      Pointer<Double>,
      Pointer<Int32>,
    );
typedef _MosaicC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Uint32,
      Uint32,
      Uint32,
      Pointer<Int32>,
      Size,
    );
typedef _MosaicDart =
    int Function(Pointer<Uint8>, int, int, int, int, Pointer<Int32>, int);
typedef _SeedColorsC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Uint32,
      Pointer<Uint32>,
      Pointer<Uint32>,
    );
typedef _SeedColorsDart =
    int Function(Pointer<Uint8>, int, int, Pointer<Uint32>, Pointer<Uint32>);
typedef _DhashC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Size,
      Uint32,
      Uint32,
      Uint32,
      Pointer<Uint8>,
    );
typedef _DhashDart =
    int Function(Pointer<Uint8>, int, int, int, int, int, Pointer<Uint8>);

typedef _DecodeC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Int32,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
      Pointer<Uint32>,
    );
typedef _DecodeDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
      Pointer<Uint32>,
    );
typedef _ToPngC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _ToPngDart =
    int Function(Pointer<Uint8>, int, Pointer<Pointer<Uint8>>, Pointer<Size>);
typedef _RawToPngC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Uint32,
      Uint32,
      Uint32,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _RawToPngDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _ProbeC = Int32 Function(Pointer<Uint8>, Size, Int32, Pointer<Uint32>);
typedef _ProbeDart = int Function(Pointer<Uint8>, int, int, Pointer<Uint32>);
typedef _ToJpegC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Uint32,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _ToJpegDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _FitJpegC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Uint32,
      Uint32,
      Uint32,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _FitJpegHqC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Uint32,
      Uint32,
      Uint32,
      Uint32,
      Uint32,
      Pointer<Float>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _FitJpegHqDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      int,
      int,
      int,
      int,
      Pointer<Float>,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _FitJpegDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );

typedef _CompositeRgbaJpegC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Uint32,
      Uint32,
      Uint32,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _CompositeRgbaJpegDart =
    int Function(
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      int,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _EdgeC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Uint32,
      Uint32,
      Pointer<Double>,
    );
typedef _EdgeDart =
    int Function(
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      int,
      int,
      Pointer<Double>,
    );
typedef _DbC =
    Int32 Function(
      Pointer<Float>,
      Size,
      Uint32,
      Uint32,
      Double,
      Double,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _DbDart =
    int Function(
      Pointer<Float>,
      int,
      int,
      int,
      double,
      double,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );

typedef _DecodePngC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
      Pointer<Uint32>,
    );
typedef _DecodePngDart =
    int Function(
      Pointer<Uint8>,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
      Pointer<Uint32>,
    );
typedef _CoverSigC = Int32 Function(Pointer<Uint8>, Size, Pointer<Double>);
typedef _CoverSigDart = int Function(Pointer<Uint8>, int, Pointer<Double>);
typedef _CoverCmpC =
    Int32 Function(Pointer<Double>, Pointer<Double>, Pointer<Double>);
typedef _CoverCmpDart =
    int Function(Pointer<Double>, Pointer<Double>, Pointer<Double>);
typedef _AiCropsC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Double,
      Double,
      Pointer<Double>,
      Size,
      Int32,
      Int32,
      Int32,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _AiCropsDart =
    int Function(
      Pointer<Uint8>,
      int,
      double,
      double,
      Pointer<Double>,
      int,
      int,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );

typedef _AiCropsRgbaC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Uint32,
      Uint32,
      Size,
      Double,
      Double,
      Pointer<Double>,
      Size,
      Int32,
      Int32,
      Int32,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _AiCropsRgbaDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      int,
      int,
      double,
      double,
      Pointer<Double>,
      int,
      int,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _RgbaFitJpegC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Uint32,
      Uint32,
      Size,
      Uint32,
      Uint32,
      Uint32,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _RgbaFitJpegDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      int,
      int,
      int,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );

typedef _BgraEncodeC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Uint32,
      Uint32,
      Size,
      Uint32,
      Uint32,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _BgraEncodeDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      int,
      int,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );

/// [FushiComputeImage.bgraEncode] 的输出格式（与 image.rs 的 `BGRA_ENCODE_*` 一致）。
enum FfcBgraEncoding {
  /// RGB JPEG（4:4:4，按 quality 有损）。
  jpeg(0),

  /// RGB PNG（无损）。
  png(1);

  const FfcBgraEncoding(this.code);
  final int code;
}

/// 解码出的图像格式（与 image.rs 的 `FORMAT_*` 一致）。
enum FfcImageFormat {
  jpeg,
  png,
  gif,
  webp,
  bmp,
  tiff,
  tga,
  ico,
  pnm,
  avif,
  jxl,
}

/// [FushiComputeImage.decode] 的结果：行紧排 uint8，[channels] 为 3（RGB）或 4（RGBA）。
typedef FfcDecodedImage = ({
  Uint8List pixels,
  int width,
  int height,
  int channels,
  FfcImageFormat format,
});

/// DB 连通域记录（`ffc_image_db_components`）：外接矩形（含端点）、像素数、概率和，
/// 以种子点为原点的一、二阶矩。
typedef FfcDbComponent = ({
  int minX,
  int minY,
  int maxX,
  int maxY,
  int count,
  double sum,
  double mx,
  double my,
  double mxx,
  double myy,
  double mxy,
});

/// native/fushi_compute 图像域（`ffc_image_*`）的绑定：原始像素缓冲进、原始缓冲出，
/// 不依赖 `package:image`（img.Image 的适配在调用方，见 fushi_engine
/// `media/image_kernels.dart`）。
///
/// 像素约定：uint8、行主序、`stride` 为每行字节数、1～4 通道；1 / 2 通道按
/// `package:image` `PixelUint8` 的 r/g/b/a 读法（见 image.rs）。
///
/// 输入拷进本 isolate 的原生暂存区（[NativeScratch]；不用 leaf 调用直接传 Dart 堆指针：
/// 几十毫秒的 leaf 调用会挡住整个 isolate group 的 GC 安全点），输出写进暂存区后拷回 Dart 堆。
/// 不把原生内存挂 finalizer 直接交出去：这些函数大多跑在 `Isolate.run` 里，结果经
/// `Isolate.exit` 原样移交给调用方 isolate，而工作 isolate 退出时会跑掉它名下的 finalizer，
/// 调用方拿到的就是已释放的内存（实测：同一张字幕位图每次合成出的内容指纹都不同）。
class FushiComputeImage {
  FushiComputeImage._(FushiCompute lib)
    : _resize = NativeFn(
        'ffc_image_resize',
        (String s) => lib.library.lookupFunction<_ResizeC, _ResizeDart>(s),
      ),
      _resizeChw = NativeFn(
        'ffc_image_resize_chw',
        (String s) =>
            lib.library.lookupFunction<_ResizeChwC, _ResizeChwDart>(s),
      ),
      _toRgba = NativeFn(
        'ffc_image_to_rgba8',
        (String s) => lib.library.lookupFunction<_ToRgbaC, _ToRgbaDart>(s),
      ),
      _mosaic = NativeFn(
        'ffc_image_mosaic_rgba8',
        (String s) => lib.library.lookupFunction<_MosaicC, _MosaicDart>(s),
      ),
      _dhash = NativeFn(
        'ffc_image_dhash',
        (String s) => lib.library.lookupFunction<_DhashC, _DhashDart>(s),
      ),
      _decode = NativeFn(
        'ffc_image_decode',
        (String s) => lib.library.lookupFunction<_DecodeC, _DecodeDart>(s),
      ),
      _probe = NativeFn(
        'ffc_image_probe',
        (String s) => lib.library.lookupFunction<_ProbeC, _ProbeDart>(s),
      ),
      _toJpeg = NativeFn(
        'ffc_image_to_jpeg',
        (String s) => lib.library.lookupFunction<_ToJpegC, _ToJpegDart>(s),
      ),
      _fitJpeg = NativeFn(
        'ffc_image_fit_jpeg',
        (String s) => lib.library.lookupFunction<_FitJpegC, _FitJpegDart>(s),
      ),
      _fitJpegHq = NativeFn(
        'ffc_image_fit_jpeg_hq',
        (String s) =>
            lib.library.lookupFunction<_FitJpegHqC, _FitJpegHqDart>(s),
      ),
      _edge = NativeFn(
        'ffc_image_edge_similarity',
        (String s) => lib.library.lookupFunction<_EdgeC, _EdgeDart>(s),
      ),
      _db = NativeFn(
        'ffc_image_db_components',
        (String s) => lib.library.lookupFunction<_DbC, _DbDart>(s),
      ),
      _decodePng = NativeFn(
        'ffc_image_decode_png',
        (String s) =>
            lib.library.lookupFunction<_DecodePngC, _DecodePngDart>(s),
      ),
      _coverSig = NativeFn(
        'ffc_image_cover_signature',
        (String s) => lib.library.lookupFunction<_CoverSigC, _CoverSigDart>(s),
      ),
      _coverCmp = NativeFn(
        'ffc_image_cover_compare',
        (String s) => lib.library.lookupFunction<_CoverCmpC, _CoverCmpDart>(s),
      ),
      _aiCrops = NativeFn(
        'ffc_image_ai_crops',
        (String s) => lib.library.lookupFunction<_AiCropsC, _AiCropsDart>(s),
      ),
      _lib = lib;

  final NativeFn<_ResizeDart> _resize;
  final NativeFn<_ResizeChwDart> _resizeChw;
  final NativeFn<_ToRgbaDart> _toRgba;
  final NativeFn<_MosaicDart> _mosaic;
  final NativeFn<_DhashDart> _dhash;
  final NativeFn<_DecodeDart> _decode;
  final NativeFn<_ProbeDart> _probe;
  final NativeFn<_ToJpegDart> _toJpeg;
  final NativeFn<_FitJpegDart> _fitJpeg;
  final NativeFn<_FitJpegHqDart> _fitJpegHq;
  final NativeFn<_EdgeDart> _edge;
  final NativeFn<_DbDart> _db;
  final NativeFn<_DecodePngDart> _decodePng;
  final NativeFn<_CoverSigDart> _coverSig;
  final NativeFn<_CoverCmpDart> _coverCmp;
  final NativeFn<_AiCropsDart> _aiCrops;
  final FushiCompute _lib;

  // 独立延迟绑定：旧库仍可用既有图像操作；真正调用新功能时缺符号照硬依赖报错。
  NativeFn<_CompositeRgbaJpegDart>? _compositeRgbaJpeg;

  NativeFn<_CompositeRgbaJpegDart> get _compositeRgbaJpegFunction {
    try {
      return _compositeRgbaJpeg ??= NativeFn(
        'ffc_image_composite_rgba_jpeg',
        (String s) => _lib.library
            .lookupFunction<_CompositeRgbaJpegC, _CompositeRgbaJpegDart>(s),
      );
    } on ArgumentError catch (e) {
      throw _lib.missingSymbols('image composite', e.message ?? e);
    }
  }

  NativeFn<_BgraToRgbaDart>? _bgraToRgba;

  NativeFn<_BgraToRgbaDart> get _bgraToRgbaFunction {
    try {
      return _bgraToRgba ??= NativeFn(
        'ffc_image_bgra_to_rgba8_inplace',
        (String s) =>
            _lib.library.lookupFunction<_BgraToRgbaC, _BgraToRgbaDart>(s),
      );
    } on ArgumentError catch (e) {
      throw _lib.missingSymbols('image bgra to rgba', e.message ?? e);
    }
  }

  NativeFn<_BackdropSubjectDart>? _backdropSubject;

  NativeFn<_BackdropSubjectDart> get _backdropSubjectFunction {
    try {
      return _backdropSubject ??= NativeFn(
        'ffc_image_backdrop_subject',
        (String s) => _lib.library
            .lookupFunction<_BackdropSubjectC, _BackdropSubjectDart>(s),
      );
    } on ArgumentError catch (e) {
      throw _lib.missingSymbols('image backdrop subject', e.message ?? e);
    }
  }

  NativeFn<_ToPngDart>? _toPng;

  NativeFn<_ToPngDart> get _toPngFunction {
    try {
      return _toPng ??= NativeFn(
        'ffc_image_to_png',
        (String s) => _lib.library.lookupFunction<_ToPngC, _ToPngDart>(s),
      );
    } on ArgumentError catch (e) {
      throw _lib.missingSymbols('image to png', e.message ?? e);
    }
  }

  NativeFn<_RawToPngDart>? _rawToPng;

  NativeFn<_RawToPngDart> get _rawToPngFunction {
    try {
      return _rawToPng ??= NativeFn(
        'ffc_image_raw_to_png',
        (String s) => _lib.library.lookupFunction<_RawToPngC, _RawToPngDart>(s),
      );
    } on ArgumentError catch (e) {
      throw _lib.missingSymbols('image raw to png', e.message ?? e);
    }
  }

  NativeFn<_SeedColorsDart>? _seedColors;

  NativeFn<_SeedColorsDart> get _seedColorsFunction {
    try {
      return _seedColors ??= NativeFn(
        'ffc_image_seed_colors',
        (String s) =>
            _lib.library.lookupFunction<_SeedColorsC, _SeedColorsDart>(s),
      );
    } on ArgumentError catch (e) {
      throw _lib.missingSymbols('image seed colors', e.message ?? e);
    }
  }

  NativeFn<_ResizeChwDart>? _resizeChwRot90Ccw;

  NativeFn<_ResizeChwDart> get _resizeChwRot90CcwFunction {
    try {
      return _resizeChwRot90Ccw ??= NativeFn(
        'ffc_image_resize_chw_rot90ccw',
        (String s) =>
            _lib.library.lookupFunction<_ResizeChwC, _ResizeChwDart>(s),
      );
    } on ArgumentError catch (e) {
      throw _lib.missingSymbols('image resize chw rot90ccw', e.message ?? e);
    }
  }

  static FushiComputeImage? _instance;

  /// 默认库上的图像域绑定。库不可用或缺图像域符号抛 [NativeLibraryUnavailableError]
  /// （图像内核没有 Dart 回退）。
  static FushiComputeImage get instance =>
      _instance ??= bind(FushiCompute.require());

  /// 在指定库上绑定图像域（测试用）。缺符号抛 [NativeLibraryUnavailableError]。
  static FushiComputeImage bind(FushiCompute lib) {
    try {
      return FushiComputeImage._(lib);
    } on ArgumentError catch (e) {
      throw lib.missingSymbols('image', e.message ?? e);
    }
  }

  /// AI 裁剪（`ffc_image_ai_crops*`）的失败：框来自检测模型的输出（运行期），坐标是 Infinity / NaN 时内核按输入拒收
  /// （调用时声明 `invalidArgument` 为输入码）→ [FormatException]；其余原样抛。
  static Never _throwAiCropsFailure(NativeCallException failed) {
    if (failed is NativeInputRejected) {
      throw FormatException(failed.explain('ai crop box is Infinity or NaN'));
    }
    throw failed;
  }

  /// 非 0 状态码：参数已在 Dart 侧校验，走到这里是调用方传了自相矛盾的尺寸 / 缓冲区。
  void _check<F extends Object>(NativeFn<F> fn, int Function(F f) invoke) {
    FushiCompute.require().calls.check(fn, invoke);
  }

  /// 把输入拷进本 isolate 的输入暂存区（[NativeScratch.input]，不需要释放）。
  static Pointer<Uint8> _copyIn(Uint8List bytes) {
    final Pointer<Uint8> ptr = NativeScratch.input.reserve(bytes.length);
    ptr.asTypedListOutOfLine(bytes.length).setAll(0, bytes);
    return ptr;
  }

  /// 只把矩形 `(cropX, cropY, cropWidth, cropHeight)` 行紧排地拷进 [NativeScratch.input]
  /// （跨度 = `cropWidth * channels`）：从整页里取一行字，不必把整页搬过边界。矩形占满行宽
  /// 时是一次整块拷贝。矩形已由 [_checkPixels] 校验。
  static Pointer<Uint8> _copyInRegion(
    Uint8List pixels, {
    required int stride,
    required int channels,
    required int cropX,
    required int cropY,
    required int cropWidth,
    required int cropHeight,
  }) {
    final int rowBytes = cropWidth * channels;
    final int length = rowBytes * cropHeight;
    final Pointer<Uint8> ptr = NativeScratch.input.reserve(length);
    final Uint8List dst = ptr.asTypedListOutOfLine(length);
    final int first = cropY * stride + cropX * channels;
    if (rowBytes == stride) {
      dst.setRange(0, length, pixels, first);
    } else {
      for (int y = 0; y < cropHeight; y++) {
        dst.setRange(
          y * rowBytes,
          (y + 1) * rowBytes,
          pixels,
          first + y * stride,
        );
      }
    }
    return ptr;
  }

  /// 跑 [call] 往输出暂存区里写 [length] 字节，结果拷回 Dart 堆（见类注释）。
  static Uint8List _intoDart(
    int length,
    void Function(Pointer<Uint8> out) call,
  ) {
    final Pointer<Uint8> ptr = NativeScratch.output.reserve(length);
    call(ptr);
    return Uint8List.fromList(ptr.asTypedListOutOfLine(length));
  }

  static void _checkPixels(
    Uint8List pixels,
    int stride,
    int channels,
    int x,
    int y,
    int width,
    int height,
  ) {
    if (channels < 1 || channels > 4) {
      throw ContractError.value(channels, 'channels', 'must be 1..4');
    }
    if (width <= 0 || height <= 0 || x < 0 || y < 0) {
      throw ContractError('invalid rect ${width}x$height at ($x, $y)');
    }
    if ((x + width) * channels > stride ||
        (y + height - 1) * stride + (x + width) * channels > pixels.length) {
      throw ContractError(
        'rect ${width}x$height at ($x, $y) exceeds pixel buffer '
        '(${pixels.length} bytes, stride $stride, $channels ch)',
      );
    }
  }

  /// `copyResize(copyCrop(src, x, y, w, h), width: dstWidth, height: dstHeight,
  /// interpolation: ...)`：返回行紧排、与源同通道数的像素。
  Uint8List resize(
    Uint8List pixels, {
    required int stride,
    required int channels,
    int cropX = 0,
    int cropY = 0,
    required int cropWidth,
    required int cropHeight,
    required int dstWidth,
    required int dstHeight,
    required FfcInterpolation interpolation,
  }) {
    _checkPixels(pixels, stride, channels, cropX, cropY, cropWidth, cropHeight);
    if (dstWidth <= 0 || dstHeight <= 0) {
      throw ContractError('invalid target size ${dstWidth}x$dstHeight');
    }
    final int outLen = dstWidth * dstHeight * channels;
    if (interpolation == FfcInterpolation.nearest &&
        dstHeight < cropHeight &&
        channels != 2) {
      // 最近邻缩小只读 dstHeight 行：只把这些行（按与内核相同的 `(y * dy).toInt()` 取）
      // 搬进原生内存，内核在这份紧排缓冲上以 dy = 1 取行，结果逐位相同。宽度恰好不变时
      // 内核走「同尺寸原样拷贝」，1 / 3 / 4 通道下与逐像素读写相同；2 通道不同（Dart 会把
      // 亮度写进第二通道），所以 2 通道不走这条。
      final double dy = cropHeight / dstHeight;
      final int rowBytes = cropWidth * channels;
      final Pointer<Uint8> rows = NativeScratch.input.reserve(
        rowBytes * dstHeight,
      );
      {
        final Uint8List view = rows.asTypedListOutOfLine(rowBytes * dstHeight);
        for (int y = 0; y < dstHeight; y++) {
          final int start =
              (cropY + (y * dy).toInt()) * stride + cropX * channels;
          view.setRange(y * rowBytes, (y + 1) * rowBytes, pixels, start);
        }
        return _intoDart(
          outLen,
          (Pointer<Uint8> out) => _check(
            _resize,
            (f) => f(
              rows,
              view.length,
              rowBytes,
              channels,
              0,
              0,
              cropWidth,
              dstHeight,
              out,
              outLen,
              dstWidth,
              dstHeight,
              interpolation.code,
            ),
          ),
        );
      }
    }
    final int rowBytes = cropWidth * channels;
    final Pointer<Uint8> src = _copyInRegion(
      pixels,
      stride: stride,
      channels: channels,
      cropX: cropX,
      cropY: cropY,
      cropWidth: cropWidth,
      cropHeight: cropHeight,
    );
    return _intoDart(
      outLen,
      (Pointer<Uint8> out) => _check(
        _resize,
        (f) => f(
          src,
          rowBytes * cropHeight,
          rowBytes,
          channels,
          0,
          0,
          cropWidth,
          cropHeight,
          out,
          outLen,
          dstWidth,
          dstHeight,
          interpolation.code,
        ),
      ),
    );
  }

  /// 缩放后转 CHW float32 模型输入：`out[c][y][x] = (v / 255 - mean[c]) / std[c]`，
  /// `c` 为输出通道序（[bgr] 时 0 = B）。
  ///
  /// [rotateCcw90] 时先把裁剪区逆时针转 90° 再缩放（`dst*` 是转完之后的尺寸）。
  /// [canvasWidth] × [canvasHeight]（缺省 = 缩放尺寸）与缩放尺寸不同时走 letterbox：
  /// 缩放结果合成到 114 灰画布的 ([padX], [padY]) 处（同 `compositeImage`）。张量行宽
  /// [planeWidth]（缺省 = 画布宽，右侧填充为 0），共 `3 × 画布高 × 行宽` 个值。
  Float32List resizeToChw(
    Uint8List pixels, {
    required int stride,
    required int channels,
    int cropX = 0,
    int cropY = 0,
    required int cropWidth,
    required int cropHeight,
    required int dstWidth,
    required int dstHeight,
    required FfcInterpolation interpolation,
    int? canvasWidth,
    int? canvasHeight,
    int padX = 0,
    int padY = 0,
    int? planeWidth,
    required bool bgr,
    required List<double> mean,
    required List<double> std,
    bool rotateCcw90 = false,
  }) {
    _checkPixels(pixels, stride, channels, cropX, cropY, cropWidth, cropHeight);
    final int cw = canvasWidth ?? dstWidth;
    final int chh = canvasHeight ?? dstHeight;
    final int pw = planeWidth ?? cw;
    if (dstWidth <= 0 || dstHeight <= 0 || cw <= 0 || chh <= 0 || pw < cw) {
      throw ContractError(
        'invalid target ${dstWidth}x$dstHeight on ${cw}x$chh (plane $pw)',
      );
    }
    if (mean.length != 3 || std.length != 3) {
      throw ContractError('mean / std must have 3 entries');
    }
    final int n = 3 * chh * pw;
    final Pointer<Float> outPtr = NativeScratch.output.reserve(n * 4).cast();
    final int rowBytes = cropWidth * channels;
    final Pointer<Uint8> src = _copyInRegion(
      pixels,
      stride: stride,
      channels: channels,
      cropX: cropX,
      cropY: cropY,
      cropWidth: cropWidth,
      cropHeight: cropHeight,
    );
    final Pointer<Double> norm = malloc<Double>(6);
    try {
      for (int i = 0; i < 3; i++) {
        norm[i] = mean[i];
        norm[3 + i] = std[i];
      }
      final NativeFn<_ResizeChwDart> fn = rotateCcw90
          ? _resizeChwRot90CcwFunction
          : _resizeChw;
      _check(
        fn,
        (f) => f(
          src,
          rowBytes * cropHeight,
          rowBytes,
          channels,
          0,
          0,
          cropWidth,
          cropHeight,
          dstWidth,
          dstHeight,
          interpolation.code,
          cw,
          chh,
          padX,
          padY,
          pw,
          bgr ? 1 : 0,
          norm,
          norm + 3,
          outPtr,
          n,
        ),
      );
      return Float32List.fromList(outPtr.asTypedListOutOfLine(n));
    } finally {
      malloc.free(norm);
    }
  }

  /// 行紧排的 3 / 4 通道像素 → RGBA8888（3 通道补 a = 255）。
  Uint8List toRgba8(Uint8List pixels, int channels, int width, int height) {
    if (channels != 3 && channels != 4) {
      throw ContractError.value(channels, 'channels', 'must be 3 or 4');
    }
    _checkPixels(pixels, width * channels, channels, 0, 0, width, height);
    final int outLen = width * height * 4;
    final Pointer<Uint8> src = _copyIn(pixels);
    return _intoDart(
      outLen,
      (Pointer<Uint8> out) => _check(
        _toRgba,
        (f) => f(src, pixels.length, channels, width, height, out, outLen),
      ),
    );
  }

  /// 带行跨度 [stride] 的 BGRA 帧（每像素 4 字节，第四字节不用，如 mpv `screenshot-raw`）
  /// 里取 `[x, x + width) × [y, y + height)`，转成行紧排的不透明 RGBA8888（alpha 恒 255）。
  ///
  /// 结果前面留 [headerBytes] 字节（置 0，由调用方填自己的头），像素从该偏移起，省掉调用方
  /// 再拼一次。[bgra] 可以是原生缓冲的视图（只在调用期间读）：只把矩形覆盖的那段行一次性
  /// 拷进暂存区，不拷整帧。
  Uint8List bgraToRgba8(
    Uint8List bgra, {
    required int stride,
    required int x,
    required int y,
    required int width,
    required int height,
    int headerBytes = 0,
  }) {
    if (x < 0 || y < 0 || width <= 0 || height <= 0 || headerBytes < 0) {
      throw ContractError('bad rect ($x, $y, $width, $height) / header');
    }
    if ((x + width) * 4 > stride) {
      throw ContractError.value(stride, 'stride', 'row exceeds stride');
    }
    // 矩形覆盖的字节段：首行左缘到末行右缘（中间行带上 stride 余下的部分），一次 memmove
    // 拷进暂存区；Rust 在同一块上就地去掉行尾并换通道，只用一块暂存区（截帧 isolate 每次
    // 都是新的，多一块就多一轮缺页）。
    final int start = y * stride + x * 4;
    final int span = (height - 1) * stride + width * 4;
    if (start + span > bgra.length) {
      throw ContractError.value(bgra.length, 'bgra', 'shorter than the rect');
    }
    final NativeFn<_BgraToRgbaDart> call = _bgraToRgbaFunction;
    final Pointer<Uint8> buf = NativeScratch.input.reserve(span);
    buf
        .asTypedListOutOfLine(span)
        .setRange(0, span, Uint8List.sublistView(bgra, start, start + span));
    _check(call, (f) => f(buf, span, stride, width, height));
    final int n = width * height * 4;
    return Uint8List(headerBytes + n)
      ..setRange(headerBytes, headerBytes + n, buf.asTypedListOutOfLine(n));
  }

  /// 横版背景图里主体的水平位置（`ffc_image_backdrop_subject`，判据与阈值见
  /// native/fushi_compute/src/image/backdrop.rs）：[rgba] 是行紧排的非预乘 RGBA8888
  /// （[width] × [height]，通常是缩到长边 160 像素的小图）。认出主体返回它的重心与左右缘
  /// （占图宽的比例，0 = 左缘，`start <= center <= end`）；没有清楚的主体（满幅照片、空图、
  /// 前景铺满、主体过宽、图太小）返回 null。
  ///
  /// 尺寸非正或 [rgba] 不够 `width * height * 4` 字节是调用方的错，抛 [ContractError]。
  ({double center, double start, double end})? backdropSubject(
    Uint8List rgba,
    int width,
    int height,
  ) {
    if (width <= 0 || height <= 0 || rgba.length < width * height * 4) {
      throw ContractError(
        'expected ${width * height * 4} RGBA bytes for ${width}x$height, '
        'got ${rgba.length}',
      );
    }
    final NativeFn<_BackdropSubjectDart> call = _backdropSubjectFunction;
    final int n = width * height * 4;
    final Pointer<Uint8> src = NativeScratch.input.reserve(n);
    src.asTypedListOutOfLine(n).setRange(0, n, rgba);
    // 输出槽：3 个 f64（重心 / 左缘 / 右缘）后接 1 个 i32（认出主体与否）。
    final Pointer<Uint8> out = NativeScratch.output.reserve(32);
    final Pointer<Double> values = out.cast<Double>();
    final Pointer<Int32> found = (out + 24).cast<Int32>();
    _check(call, (f) => f(src, n, width, height, values, found));
    if (found.value == 0) return null;
    return (center: values[0], start: values[1], end: values[2]);
  }

  /// 一次最多要的候选种子色个数（`ffc_image_seed_colors` 的 `MAX_DESIRED`：量化最多出
  /// 这么多个颜色）。
  static const int seedColorsMaxDesired = 128;

  /// 从非预乘 RGBA8888 像素（每像素 4 字节，不需要行列信息）里取最多 [desired] 个候选主题
  /// 种子色（`ffc_image_seed_colors`：Celebi 量化 + Score，算法与口径见
  /// native/fushi_compute/src/image/seed_color.rs）。返回 ARGB（alpha 恒 0xFF），按适合程度
  /// 排序、彼此色相错开；整张图都是灰阶时只有一个灰；没有可用像素（全透明 / 空输入）返回空表。
  ///
  /// 112×112 的图约 8～18 ms，放后台 isolate 调。[desired] 不在 `1..=seedColorsMaxDesired`
  /// 抛 [ContractError]。
  List<int> seedColors(Uint8List rgba, int desired) {
    if (desired < 1 || desired > seedColorsMaxDesired) {
      throw ContractError.value(
        desired,
        'desired',
        'must be 1..$seedColorsMaxDesired',
      );
    }
    final NativeFn<_SeedColorsDart> call = _seedColorsFunction;
    final int n = rgba.length;
    final Pointer<Uint8> src = NativeScratch.input.reserve(n);
    src.asTypedListOutOfLine(n).setRange(0, n, rgba);
    // 输出槽：desired 个 u32（候选色）后接 1 个 u32（实际个数）。
    final Pointer<Uint32> out = NativeScratch.output
        .reserve((desired + 1) * 4)
        .cast<Uint32>();
    final Pointer<Uint32> count = out + desired;
    _check(call, (f) => f(src, n, desired, out, count));
    return <int>[for (int i = 0; i < count.value; i++) out[i]];
  }

  /// 就地给 RGBA8888 缓冲 [rgba] 打码。[rects] 每项是已夹进图像的像素范围
  /// `[x0, x1) × [y0, y1)`，[blockSize] 为块边长。
  void mosaicRgba8(
    Uint8List rgba,
    int width,
    int height,
    int blockSize,
    List<({int x0, int y0, int x1, int y1})> rects,
  ) {
    if (width <= 0 || height <= 0 || rgba.length != width * height * 4) {
      throw ContractError(
        'expected ${width * height * 4} RGBA bytes for ${width}x$height, '
        'got ${rgba.length}',
      );
    }
    if (blockSize <= 0) throw ContractError.value(blockSize, 'blockSize');
    if (rects.isEmpty) return;
    // 只搬被碰到的块所在的矩形带：网格锚在图像原点，带的左 / 上沿取块边界，右 / 下沿取块
    // 边界或图像边，带内网格与整图一致（被图像边截断的块在带里同样被截断）。
    int bandLeft = width, bandTop = height, bandRight = 0, bandBottom = 0;
    int alignedEnd(int end, int limit) =>
        math.min(limit, ((end - 1) ~/ blockSize + 1) * blockSize);
    for (final ({int x0, int y0, int x1, int y1}) r in rects) {
      if (r.x0 < 0 || r.y0 < 0 || r.x1 > width || r.y1 > height) {
        throw ContractError('mosaic rect $r outside ${width}x$height');
      }
      if (r.x1 <= r.x0 || r.y1 <= r.y0) {
        throw ContractError('empty mosaic rect $r');
      }
      bandLeft = math.min(bandLeft, r.x0 ~/ blockSize * blockSize);
      bandTop = math.min(bandTop, r.y0 ~/ blockSize * blockSize);
      bandRight = math.max(bandRight, alignedEnd(r.x1, width));
      bandBottom = math.max(bandBottom, alignedEnd(r.y1, height));
    }
    final int bw = bandRight - bandLeft;
    final int bh = bandBottom - bandTop;
    final int rowBytes = bw * 4;
    final Pointer<Uint8> buf = NativeScratch.input.reserve(rowBytes * bh);
    final Pointer<Int32> r = malloc<Int32>(rects.length * 4);
    try {
      final Uint8List view = buf.asTypedListOutOfLine(rowBytes * bh);
      for (int y = 0; y < bh; y++) {
        final int from = ((bandTop + y) * width + bandLeft) * 4;
        view.setRange(y * rowBytes, (y + 1) * rowBytes, rgba, from);
      }
      for (int i = 0; i < rects.length; i++) {
        r[i * 4] = rects[i].x0 - bandLeft;
        r[i * 4 + 1] = rects[i].y0 - bandTop;
        r[i * 4 + 2] = rects[i].x1 - bandLeft;
        r[i * 4 + 3] = rects[i].y1 - bandTop;
      }
      _check(
        _mosaic,
        (f) => f(buf, view.length, bw, bh, blockSize, r, rects.length),
      );
      for (int y = 0; y < bh; y++) {
        final int to = ((bandTop + y) * width + bandLeft) * 4;
        rgba.setRange(to, to + rowBytes, view, y * rowBytes);
      }
    } finally {
      malloc.free(r);
    }
  }

  /// 64 位 dHash（`coverDHashOfImage` 的位序），8 字节大端。
  Uint8List dHash(
    Uint8List pixels, {
    required int stride,
    required int channels,
    required int width,
    required int height,
  }) {
    _checkPixels(pixels, stride, channels, 0, 0, width, height);
    final Pointer<Uint8> src = _copyIn(pixels);
    final Pointer<Uint8> out = malloc<Uint8>(8);
    try {
      _check(
        _dhash,
        (f) => f(src, pixels.length, stride, channels, width, height, out),
      );
      return Uint8List.fromList(out.asTypedListOutOfLine(8));
    } finally {
      malloc.free(out);
    }
  }

  /// 把原生交出的缓冲拷成 Dart 字节并释放。
  Uint8List _takeBytes(Pointer<Pointer<Uint8>> ptr, Pointer<Size> len) {
    final Pointer<Uint8> data = ptr.value;
    final int n = len.value;
    try {
      return Uint8List.fromList(data.asTypedListOutOfLine(n));
    } finally {
      _lib.freeBytes(data, n);
    }
  }

  /// 解码（JPEG / PNG / GIF / WebP / BMP / TIFF / TGA / ICO / PNM / AVIF，多帧取首帧）成 uint8
  /// RGB（不透明）或 RGBA；[orient] 时按 EXIF 方向转正。认不出 / 解不开返回 null。
  FfcDecodedImage? decode(Uint8List bytes, {bool orient = true}) {
    final Pointer<Uint8> src = _copyIn(bytes);
    final Pointer<Pointer<Uint8>> outPtr = malloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = malloc<Size>();
    final Pointer<Uint32> meta = malloc<Uint32>(4);
    try {
      final NativeCallException? failed = _lib.calls.failure(
        _decode,
        (f) => f(src, bytes.length, orient ? 1 : 0, outPtr, outLen, meta),
      );
      if (failed != null) {
        if (failed.status == FfiStatus.badInput) return null;
        throw failed;
      }
      return (
        pixels: _takeBytes(outPtr, outLen),
        width: meta[0],
        height: meta[1],
        channels: meta[2],
        format: FfcImageFormat.values[meta[3] - 1],
      );
    } finally {
      malloc.free(outPtr);
      malloc.free(outLen);
      malloc.free(meta);
    }
  }

  /// 只读头的宽高（[orient] 时按 EXIF 方向换算）与格式；认不出返回 null。
  ({int width, int height, FfcImageFormat format})? probe(
    Uint8List bytes, {
    bool orient = true,
  }) {
    final Pointer<Uint8> src = _copyIn(bytes);
    final Pointer<Uint32> meta = malloc<Uint32>(3);
    try {
      final NativeCallException? failed = _lib.calls.failure(
        _probe,
        (f) => f(src, bytes.length, orient ? 1 : 0, meta),
      );
      if (failed != null) {
        if (failed.status == FfiStatus.badInput) return null;
        throw failed;
      }
      return (
        width: meta[0],
        height: meta[1],
        format: FfcImageFormat.values[meta[2] - 1],
      );
    } finally {
      malloc.free(meta);
    }
  }

  /// 解码（转正）后编码成 JPEG（4:4:4，[quality] 1..100，忽略 alpha）；解不开返回 null。
  Uint8List? toJpeg(Uint8List bytes, {required int quality}) {
    if (quality < 1 || quality > 100) {
      throw ContractError.value(quality, 'quality', 'must be 1..100');
    }
    final Pointer<Uint8> src = _copyIn(bytes);
    final Pointer<Pointer<Uint8>> outPtr = malloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = malloc<Size>();
    try {
      final NativeCallException? failed = _lib.calls.failure(
        _toJpeg,
        (f) => f(src, bytes.length, quality, outPtr, outLen),
      );
      if (failed != null) {
        if (failed.status == FfiStatus.badInput) return null;
        throw failed;
      }
      return _takeBytes(outPtr, outLen);
    } finally {
      malloc.free(outPtr);
      malloc.free(outLen);
    }
  }

  /// 解码（转正 EXIF / TIFF 方向）后无损编码成 PNG（灰度源出 8 位灰度 PNG，16 位截成
  /// 8 位，多页 TIFF 只取首页）；认不出 / 解不开返回 null。漫画导入把 TIFF 页图落盘成 PNG 用。
  Uint8List? toPng(Uint8List bytes) {
    final NativeFn<_ToPngDart> toPng = _toPngFunction;
    final Pointer<Uint8> src = _copyIn(bytes);
    final Pointer<Pointer<Uint8>> outPtr = malloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = malloc<Size>();
    try {
      final NativeCallException? failed = _lib.calls.failure(
        toPng,
        (f) => f(src, bytes.length, outPtr, outLen),
      );
      if (failed != null) {
        if (failed.status == FfiStatus.badInput) return null;
        throw failed;
      }
      return _takeBytes(outPtr, outLen);
    } finally {
      malloc.free(outPtr);
      malloc.free(outLen);
    }
  }

  /// 原始 uint8 像素（[channels] = 1 灰度 / 2 灰度+A / 3 RGB / 4 RGBA，紧排无行填充）
  /// 无损编码成 PNG；尺寸或长度非法返回 null。
  Uint8List? rawToPng(
    Uint8List pixels, {
    required int width,
    required int height,
    required int channels,
  }) {
    if (width <= 0 ||
        height <= 0 ||
        channels < 1 ||
        channels > 4 ||
        pixels.length != width * height * channels) {
      return null;
    }
    final NativeFn<_RawToPngDart> rawToPng = _rawToPngFunction;
    final Pointer<Uint8> src = _copyIn(pixels);
    final Pointer<Pointer<Uint8>> outPtr = malloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = malloc<Size>();
    try {
      final NativeCallException? failed = _lib.calls.failure(
        rawToPng,
        (f) => f(src, pixels.length, width, height, channels, outPtr, outLen),
        inputStatuses: const <int>{FfiStatus.invalidArgument},
      );
      if (failed != null) {
        if (failed is NativeInputRejected) return null;
        throw failed;
      }
      return _takeBytes(outPtr, outLen);
    } finally {
      malloc.free(outPtr);
      malloc.free(outLen);
    }
  }

  /// 按显示尺寸降采样成 JPEG：解码（转正）→ 面积平均缩到 [width] × [height] → JPEG
  /// （[quality] 1..100，4:4:4；灰度源编单通道）。只缩不放。解不开、带 alpha、或目标
  /// 尺寸大于源图时返回 null——调用方原样交出源字节。
  Uint8List? fitJpeg(
    Uint8List bytes, {
    required int width,
    required int height,
    required int quality,
  }) {
    if (quality < 1 || quality > 100) {
      throw ContractError.value(quality, 'quality', 'must be 1..100');
    }
    if (width <= 0 || height <= 0) return null;
    final Pointer<Uint8> src = _copyIn(bytes);
    final Pointer<Pointer<Uint8>> outPtr = malloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = malloc<Size>();
    try {
      final NativeCallException? failed = _lib.calls.failure(
        _fitJpeg,
        (f) => f(src, bytes.length, width, height, quality, outPtr, outLen),
        // 坏数据（badInput）与尺寸 / 参数被内核拒收（invalidArgument，值来自图片本身）都是输入被拒收。
        inputStatuses: const <int>{FfiStatus.invalidArgument},
      );
      if (failed != null) {
        if (failed is NativeInputRejected) return null;
        throw failed;
      }
      return _takeBytes(outPtr, outLen);
    } finally {
      malloc.free(outPtr);
      malloc.free(outLen);
    }
  }

  /// 画质缩放成 JPEG：解码（转正）→ [filter] 可分离重采样（核按缩放比放宽，网点不出摩尔纹）→
  /// JPEG（[quality] 1..100，4:4:4；灰度源编单通道）。**可以放大**（每边至多 4 倍、输出至多
  /// 4800 万像素）。解不开、带 alpha、或尺寸越界返回 null——调用方原样交出源字节。
  ///
  /// [textAwareGammaBoxes] 非 null 时做文字感知的 Gamma 校正：每 4 个数是一个归一化文字框
  /// `[x0, y0, x1, y1]`（0..1，相对整页），框内在 sRGB 编码值上重采样（细笔画不变淡），框外在线性光
  /// 里（网点明度准），羽化混合；空列表等同 sRGB（没有文字框就不做线性光）。长度须是 4 的倍数，
  /// 至多 [kFitHqMaxTextBoxes] 个框。
  Uint8List? fitJpegHq(
    Uint8List bytes, {
    required int width,
    required int height,
    required int quality,
    FfcResampleFilter filter = FfcResampleFilter.lanczos3,
    Float32List? textAwareGammaBoxes,
  }) {
    if (quality < 1 || quality > 100) {
      throw ContractError.value(quality, 'quality', 'must be 1..100');
    }
    final Float32List? boxes = textAwareGammaBoxes;
    if (boxes != null &&
        (boxes.length % 4 != 0 || boxes.length ~/ 4 > kFitHqMaxTextBoxes)) {
      throw ContractError.value(
        boxes.length,
        'textAwareGammaBoxes',
        'must hold 4 floats per box, at most $kFitHqMaxTextBoxes boxes',
      );
    }
    if (width <= 0 || height <= 0) return null;
    final Pointer<Uint8> src = _copyIn(bytes);
    final Pointer<Pointer<Uint8>> outPtr = malloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = malloc<Size>();
    final int boxFloats = boxes?.length ?? 0;
    final Pointer<Float> boxPtr = boxFloats == 0
        ? nullptr
        : malloc<Float>(boxFloats);
    if (boxFloats > 0) boxPtr.asTypedListOutOfLine(boxFloats).setAll(0, boxes!);
    try {
      final NativeCallException? failed = _lib.calls.failure(
        _fitJpegHq,
        (f) => f(
          src,
          bytes.length,
          width,
          height,
          quality,
          filter.code,
          boxes == null ? 0 : _kFitHqTextAwareGamma,
          boxPtr,
          boxFloats ~/ 4,
          outPtr,
          outLen,
        ),
        // 坏数据（badInput）与尺寸 / 参数被内核拒收（invalidArgument，值来自图片本身）都是输入被拒收。
        inputStatuses: const <int>{FfiStatus.invalidArgument},
      );
      if (failed != null) {
        if (failed is NativeInputRejected) return null;
        throw failed;
      }
      return _takeBytes(outPtr, outLen);
    } finally {
      if (boxPtr != nullptr) malloc.free(boxPtr);
      malloc.free(outPtr);
      malloc.free(outLen);
    }
  }

  /// 解码、转正 [bytes]，合白底并缩到 [width] × [height]，一次合成整页 straight RGBA
  /// [overlay] 后编码成 JPEG（4:4:4）。不放大源图，宽高各限 1..1280，质量限 1..100。
  /// 坏图或非法尺寸 / 覆盖层长度返回 null；缺库 / 缺符号抛硬依赖异常。失败不可改发原图。
  /// 此操作须由调用方放后台 isolate，覆盖层长度恰为 `width * height * 4`。
  NativeFn<_AiCropsRgbaDart>? _aiCropsRgba;

  NativeFn<_AiCropsRgbaDart> get _aiCropsRgbaFunction {
    try {
      return _aiCropsRgba ??= NativeFn(
        'ffc_image_ai_crops_rgba',
        (String s) =>
            _lib.library.lookupFunction<_AiCropsRgbaC, _AiCropsRgbaDart>(s),
      );
    } on ArgumentError catch (e) {
      throw _lib.missingSymbols('image ai crops rgba', e.message ?? e);
    }
  }

  NativeFn<_BgraEncodeDart>? _bgraEncode;

  NativeFn<_BgraEncodeDart> get _bgraEncodeFunction {
    try {
      return _bgraEncode ??= NativeFn(
        'ffc_image_bgra_encode',
        (String s) =>
            _lib.library.lookupFunction<_BgraEncodeC, _BgraEncodeDart>(s),
      );
    } on ArgumentError catch (e) {
      throw _lib.missingSymbols('image bgra encode', e.message ?? e);
    }
  }

  /// 不透明 BGRA8888（[width]×[height]，行跨度 [stride]，缺省紧排 `width * 4`；PDFium 渲染出的
  /// 页图就是这个布局）原尺寸编码成 [encoding]（JPEG 用 [quality] 1..100）。alpha 丢弃。
  /// 一次跨 FFI 完成换通道与编码；整页 1600 宽约几十毫秒，调用方放后台 isolate。参数不合法抛
  /// [ArgumentError]。
  Uint8List bgraEncode(
    Uint8List bgra, {
    required int width,
    required int height,
    int? stride,
    required FfcBgraEncoding encoding,
    int quality = 90,
  }) {
    final int rowBytes = stride ?? width * 4;
    if (width <= 0 ||
        height <= 0 ||
        width > 0xFFFF ||
        height > 0xFFFF ||
        rowBytes < width * 4 ||
        bgra.length < (height - 1) * rowBytes + width * 4 ||
        quality < 1 ||
        quality > 100) {
      throw ArgumentError(
        'invalid BGRA encode: ${width}x$height stride $rowBytes '
        '(${bgra.length} B) q$quality',
      );
    }
    final NativeFn<_BgraEncodeDart> encode = _bgraEncodeFunction;
    final Pointer<Uint8> src = _copyIn(bgra);
    final Pointer<Pointer<Uint8>> outPtr = malloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = malloc<Size>();
    try {
      _check(
        encode,
        (f) => f(
          src,
          bgra.length,
          width,
          height,
          rowBytes,
          encoding.code,
          quality,
          outPtr,
          outLen,
        ),
      );
      return _takeBytes(outPtr, outLen);
    } finally {
      malloc.free(outPtr);
      malloc.free(outLen);
    }
  }

  NativeFn<_RgbaFitJpegDart>? _rgbaFitJpeg;

  NativeFn<_RgbaFitJpegDart> get _rgbaFitJpegFunction {
    try {
      return _rgbaFitJpeg ??= NativeFn(
        'ffc_image_rgba_fit_jpeg',
        (String s) =>
            _lib.library.lookupFunction<_RgbaFitJpegC, _RgbaFitJpegDart>(s),
      );
    } on ArgumentError catch (e) {
      throw _lib.missingSymbols('image rgba fit jpeg', e.message ?? e);
    }
  }

  /// 不透明 RGBA（[width]×[height]，行跨度 [stride]，缺省紧排 `width * 4`）→ 面积平均缩到
  /// [dstWidth]×[dstHeight]（与源同尺寸则不缩）→ RGB JPEG（[quality] 1..100，4:4:4，alpha
  /// 丢弃）。不经整帧编码 / 解码；只缩不放，参数不合法抛 [ContractError]。
  Uint8List rgbaFitJpeg(
    Uint8List rgba, {
    required int width,
    required int height,
    int? stride,
    required int dstWidth,
    required int dstHeight,
    required int quality,
  }) {
    final int rowBytes = stride ?? width * 4;
    if (width <= 0 ||
        height <= 0 ||
        rowBytes < width * 4 ||
        rgba.length < (height - 1) * rowBytes + width * 4 ||
        dstWidth <= 0 ||
        dstHeight <= 0 ||
        dstWidth > width ||
        dstHeight > height ||
        quality < 1 ||
        quality > 100) {
      throw ContractError(
        'invalid RGBA fit: ${width}x$height stride $rowBytes '
        '(${rgba.length} B) -> ${dstWidth}x$dstHeight q$quality',
      );
    }
    final NativeFn<_RgbaFitJpegDart> fit = _rgbaFitJpegFunction;
    final Pointer<Uint8> src = _copyIn(rgba);
    final Pointer<Pointer<Uint8>> outPtr = malloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = malloc<Size>();
    try {
      _check(
        fit,
        (f) => f(
          src,
          rgba.length,
          width,
          height,
          rowBytes,
          dstWidth,
          dstHeight,
          quality,
          outPtr,
          outLen,
        ),
      );
      return _takeBytes(outPtr, outLen);
    } finally {
      malloc.free(outPtr);
      malloc.free(outLen);
    }
  }

  Uint8List? compositeRgbaJpeg(
    Uint8List bytes,
    Uint8List overlay, {
    required int width,
    required int height,
    required int quality,
  }) {
    if (width <= 0 ||
        height <= 0 ||
        width > 1280 ||
        height > 1280 ||
        quality < 1 ||
        quality > 100 ||
        bytes.isEmpty ||
        overlay.length != width * height * 4) {
      return null;
    }
    final NativeFn<_CompositeRgbaJpegDart> composite =
        _compositeRgbaJpegFunction;
    final Pointer<Uint8> src = _copyIn(bytes);
    // 两份输入不能共用 NativeScratch.input；覆盖层单独分配、调用结束立即释放。
    final Pointer<Uint8> layer = malloc<Uint8>(overlay.length);
    final Pointer<Pointer<Uint8>> outPtr = malloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = malloc<Size>();
    try {
      layer.asTypedListOutOfLine(overlay.length).setAll(0, overlay);
      final NativeCallException? failed = _lib.calls.failure(
        composite,
        (f) => f(
          src,
          bytes.length,
          layer,
          overlay.length,
          width,
          height,
          quality,
          outPtr,
          outLen,
        ),
        // 坏数据（badInput）与尺寸 / 参数被内核拒收（invalidArgument，值来自图片本身）都是输入被拒收。
        inputStatuses: const <int>{FfiStatus.invalidArgument},
      );
      if (failed != null) {
        if (failed is NativeInputRejected) return null;
        throw failed;
      }
      return _takeBytes(outPtr, outLen);
    } finally {
      malloc.free(layer);
      malloc.free(outPtr);
      malloc.free(outLen);
    }
  }

  /// 两张图（编码字节）左图右缘与右图左缘的相似度（`EpubEdgeMatcher.compareEdges`）；
  /// 任一张解不开返回 null。
  double? edgeSimilarity(
    Uint8List left,
    Uint8List right, {
    required int stripWidth,
    required int sampleHeight,
  }) {
    if (stripWidth < 0 || sampleHeight <= 0) {
      throw ContractError('invalid strip $stripWidth / height $sampleHeight');
    }
    // 两份输入不能共用一块暂存区：右图单独 malloc。
    final Pointer<Uint8> l = _copyIn(left);
    final Pointer<Uint8> r = malloc<Uint8>(right.isEmpty ? 1 : right.length);
    final Pointer<Double> out = malloc<Double>();
    try {
      r.asTypedListOutOfLine(right.length).setAll(0, right);
      final NativeCallException? failed = _lib.calls.failure(
        _edge,
        (f) =>
            f(l, left.length, r, right.length, stripWidth, sampleHeight, out),
      );
      if (failed != null) {
        if (failed.status == FfiStatus.badInput) return null;
        throw failed;
      }
      return out.value;
    } finally {
      malloc.free(r);
      malloc.free(out);
    }
  }

  /// DB 概率图连通域（4 连通、`> thresh`），滤掉均值 `< boxThresh` 与外接矩形宽 / 高
  /// `< 2` 的域，按扫描序返回（`ppDetPostprocess` 的洪泛部分）。
  List<FfcDbComponent> dbComponents(
    Float32List prob,
    int width,
    int height, {
    required double thresh,
    required double boxThresh,
  }) {
    if (width <= 0 || height <= 0 || prob.length != width * height) {
      throw ContractError(
        'prob has ${prob.length} values, expected ${width}x$height',
      );
    }
    final Pointer<Float> src = NativeScratch.input
        .reserve(prob.length * 4)
        .cast();
    final Pointer<Pointer<Uint8>> outPtr = malloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = malloc<Size>();
    try {
      src.asTypedListOutOfLine(prob.length).setAll(0, prob);
      _check(
        _db,
        (f) => f(
          src,
          prob.length,
          width,
          height,
          thresh,
          boxThresh,
          outPtr,
          outLen,
        ),
      );
      final int bytes = outLen.value;
      final Pointer<Uint8> data = outPtr.value;
      try {
        // 没有连通域时原生交出的是空切片的悬空指针（只按 1 字节对齐）：`cast<Double>()`
        // 的 asTypedList 即便长度 0 也查 8 字节对齐，会抛 ArgumentError。
        if (bytes == 0) return const <FfcDbComponent>[];
        final Float64List v = data.cast<Double>().asTypedListOutOfLine(
          bytes ~/ 8,
        );
        return <FfcDbComponent>[
          for (int i = 0; i + 11 <= v.length; i += 11)
            (
              minX: v[i].toInt(),
              minY: v[i + 1].toInt(),
              maxX: v[i + 2].toInt(),
              maxY: v[i + 3].toInt(),
              count: v[i + 4].toInt(),
              sum: v[i + 5],
              mx: v[i + 6],
              my: v[i + 7],
              mxx: v[i + 8],
              myy: v[i + 9],
              mxy: v[i + 10],
            ),
        ];
      } finally {
        _lib.freeBytes(data, bytes);
      }
    } finally {
      malloc.free(outPtr);
      malloc.free(outLen);
    }
  }

  /// 只认 PNG、按 `package:image` `decodePng` 的通道布局解码（灰度 1 通道、灰度 + alpha 2 通道、
  /// RGB 3、RGBA 4；调色板展开），不转方向。不是 PNG / 解不开返回 null。与 `decodePng` 的差别
  /// 只在 16 位与 1/2/4 位灰度（这里一律给 8 位，见 image.rs `decode_png_layout`）。
  ({Uint8List pixels, int width, int height, int channels})? decodePng(
    Uint8List bytes,
  ) {
    final Pointer<Uint8> src = _copyIn(bytes);
    final Pointer<Pointer<Uint8>> outPtr = malloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = malloc<Size>();
    final Pointer<Uint32> meta = malloc<Uint32>(3);
    try {
      final NativeCallException? failed = _lib.calls.failure(
        _decodePng,
        (f) => f(src, bytes.length, outPtr, outLen, meta),
      );
      if (failed != null) {
        if (failed.status == FfiStatus.badInput) return null;
        throw failed;
      }
      return (
        pixels: _takeBytes(outPtr, outLen),
        width: meta[0],
        height: meta[1],
        channels: meta[2],
      );
    } finally {
      malloc.free(outPtr);
      malloc.free(outLen);
      malloc.free(meta);
    }
  }

  /// 封面比对网格边长（image.rs `COVER_GRID`）。
  static const int coverGrid = 32;

  /// 解码（按 EXIF 转正）并算封面比对特征：按面积平均缩成 32×32 灰度（BT.601，0–1，行优先），
  /// 空格子取同行左侧最近的非空格（`cover_compare.dart` 的口径）。解不开返回 null。
  Float64List? coverSignature(Uint8List bytes) {
    final Pointer<Uint8> src = _copyIn(bytes);
    final Pointer<Double> out = malloc<Double>(coverGrid * coverGrid);
    try {
      final NativeCallException? failed = _lib.calls.failure(
        _coverSig,
        (f) => f(src, bytes.length, out),
      );
      if (failed != null) {
        if (failed.status == FfiStatus.badInput) return null;
        throw failed;
      }
      return Float64List.fromList(
        out.asTypedListOutOfLine(coverGrid * coverGrid),
      );
    } finally {
      malloc.free(out);
    }
  }

  /// 两份封面特征（各 32×32）的整体 NCC 与「去掉 9×8 粗格均值后」的细节 NCC。
  ({double ncc, double detailNcc}) compareCoverSignatures(
    Float64List a,
    Float64List b,
  ) {
    const int n = coverGrid * coverGrid;
    if (a.length != n || b.length != n) {
      throw ContractError('cover signatures must have $n values');
    }
    final Pointer<Double> pa = malloc<Double>(n * 2 + 2);
    try {
      final Pointer<Double> pb = pa + n;
      final Pointer<Double> out = pa + n * 2;
      pa.asTypedListOutOfLine(n).setAll(0, a);
      pb.asTypedListOutOfLine(n).setAll(0, b);
      _check(_coverCmp, (f) => f(pa, pb, out));
      return (ncc: out[0], detailNcc: out[1]);
    } finally {
      malloc.free(pa);
    }
  }

  /// 解码整页（按 EXIF 转正）并裁出 [boxes]（每条 ltrb，坐标系为 [pageWidth]×[pageHeight]，
  /// `<= 0` 时按解码尺寸）：外扩 [padding]，长边超过 [maxSide] 均值缩小、短边不足 [minSide]
  /// 立方放大（`package:image` 的 cubic 逐位复刻），各编码成 PNG。裁不出的块为 null；整页解
  /// 不开返回 null。坐标换算后非有限抛 [FormatException]（[_throwAiCropsFailure]）。
  List<Uint8List?>? aiCrops(
    Uint8List bytes, {
    required double pageWidth,
    required double pageHeight,
    required List<({double left, double top, double right, double bottom})>
    boxes,
    required int padding,
    required int maxSide,
    required int minSide,
  }) {
    final Pointer<Uint8> src = _copyIn(bytes);
    final Pointer<Double> rects = malloc<Double>(math.max(1, boxes.length * 4));
    final Pointer<Pointer<Uint8>> outPtr = malloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = malloc<Size>();
    try {
      for (int i = 0; i < boxes.length; i++) {
        rects[i * 4] = boxes[i].left;
        rects[i * 4 + 1] = boxes[i].top;
        rects[i * 4 + 2] = boxes[i].right;
        rects[i * 4 + 3] = boxes[i].bottom;
      }

      final NativeCallException? failed = _lib.calls.failure(
        _aiCrops,
        (f) => f(
          src,
          bytes.length,
          pageWidth,
          pageHeight,
          rects,
          boxes.length,
          padding,
          maxSide,
          minSide,
          outPtr,
          outLen,
        ),
        inputStatuses: const <int>{FfiStatus.invalidArgument},
      );
      if (failed != null) {
        if (failed.status == FfiStatus.badInput) return null;
        _throwAiCropsFailure(failed);
      }
      final Uint8List blob = _takeBytes(outPtr, outLen);
      final ByteData view = ByteData.sublistView(blob);
      final List<Uint8List?> crops = <Uint8List?>[];
      int o = 0;
      for (int i = 0; i < boxes.length; i++) {
        final int n = view.getUint32(o, Endian.host);
        o += 4;
        if (n == 0xFFFFFFFF) {
          crops.add(null);
          continue;
        }
        crops.add(Uint8List.sublistView(blob, o, o + n));
        o += n;
      }
      return crops;
    } finally {
      malloc.free(rects);
      malloc.free(outPtr);
      malloc.free(outLen);
    }
  }

  /// [aiCrops] 的原始像素版：输入是**不透明** RGBA（[width]×[height]，行跨度 [stride]，缺省
  /// 紧排），不经解码；裁出的块编成 RGB PNG。尺寸 / 跨度 / 长度不合法抛 [ArgumentError]，
  /// 坐标换算后非有限抛 [FormatException]（同 [aiCrops]）。
  List<Uint8List?> aiCropsRgba(
    Uint8List rgba, {
    required int width,
    required int height,
    int? stride,
    required double pageWidth,
    required double pageHeight,
    required List<({double left, double top, double right, double bottom})>
    boxes,
    required int padding,
    required int maxSide,
    required int minSide,
  }) {
    final int rowBytes = stride ?? width * 4;
    if (width <= 0 ||
        height <= 0 ||
        rowBytes < width * 4 ||
        rgba.length < (height - 1) * rowBytes + width * 4) {
      throw ContractError(
        'invalid RGBA page: ${width}x$height stride $rowBytes '
        '(${rgba.length} B)',
      );
    }
    final NativeFn<_AiCropsRgbaDart> crop = _aiCropsRgbaFunction;
    final Pointer<Uint8> src = _copyIn(rgba);
    final Pointer<Double> rects = malloc<Double>(math.max(1, boxes.length * 4));
    final Pointer<Pointer<Uint8>> outPtr = malloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = malloc<Size>();
    try {
      for (int i = 0; i < boxes.length; i++) {
        rects[i * 4] = boxes[i].left;
        rects[i * 4 + 1] = boxes[i].top;
        rects[i * 4 + 2] = boxes[i].right;
        rects[i * 4 + 3] = boxes[i].bottom;
      }

      final NativeCallException? failed = _lib.calls.failure(
        crop,
        (f) => f(
          src,
          rgba.length,
          width,
          height,
          rowBytes,
          pageWidth,
          pageHeight,
          rects,
          boxes.length,
          padding,
          maxSide,
          minSide,
          outPtr,
          outLen,
        ),
        inputStatuses: const <int>{FfiStatus.invalidArgument},
      );
      if (failed != null) _throwAiCropsFailure(failed);
      final Uint8List blob = _takeBytes(outPtr, outLen);
      final ByteData view = ByteData.sublistView(blob);
      final List<Uint8List?> crops = <Uint8List?>[];
      int o = 0;
      for (int i = 0; i < boxes.length; i++) {
        final int n = view.getUint32(o, Endian.host);
        o += 4;
        if (n == 0xFFFFFFFF) {
          crops.add(null);
          continue;
        }
        crops.add(Uint8List.sublistView(blob, o, o + n));
        o += n;
      }
      return crops;
    } finally {
      malloc.free(rects);
      malloc.free(outPtr);
      malloc.free(outLen);
    }
  }
}

/// [FushiComputeImage.fitJpegHq] 一次最多接受的文字框数（原生 `FIT_HQ_MAX_TEXT_BOXES`）。
const int kFitHqMaxTextBoxes = 4096;

/// 原生 `FIT_HQ_TEXT_AWARE_GAMMA` 标志位。
const int _kFitHqTextAwareGamma = 1;

/// [FushiComputeImage.fitJpegHq] 的重采样核（与原生 `ffc_image_fit_jpeg_hq` 的 `filter` 码一一对应）。
enum FfcResampleFilter {
  /// 面积平均（盒式核，按缩放比放宽）。
  box(0),

  /// Lanczos 窗口 sinc（a = 3）。
  lanczos3(1),

  /// Catmull-Rom 三次。
  catmullRom(2);

  const FfcResampleFilter(this.code);

  /// 原生侧的核编码。
  final int code;
}
