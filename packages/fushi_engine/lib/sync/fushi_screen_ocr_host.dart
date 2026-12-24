/// 截屏识字：互联对端（Steam Deck 游戏内识字插件等）把一帧截图交给 host，host 用
/// 本机 OCR 读出逐行文字、行框与逐字框，对端据此画框、点字查词。
///
/// 端点（走 FushiSyncServer 的既有鉴权，不豁免）：
/// - `POST /api/ocr/screen[?region=x,y,w,h]`，body = 截图字节（JPEG / PNG / WebP）
///   → `{width, height, ms, vertical, lines: [{text, box, glyphs?}]}`
///
/// 识别走「整帧当一块文字图」那条现成路径（[MangaOcrTextImageSession]：PP 行检测 +
/// 逐行识别，不建漫画检测器）——Steam Deck 实测（2026-11-04，CHAOS;HEAD NOAH 40 帧）
/// 中位 0.5 s、逐字准确，漫画整页管线反而漏掉淡色字。会话常驻复用（建会话约 0.7 s），
/// 空闲 [idleTimeout] 后关掉释放 ORT 内存，下次请求再建。
///
/// 外部引擎（[ScreenOcrExternalEngine]，app 注入）：host 用户在 OCR 设置里选了 Google
/// Lens 时，每帧交给它识别，不走本机模型（也就不要求本机下载模型）。按请求现选，
/// 用户改完设置立刻生效。
///
/// 独立文件而非写进 `fushi_sync_server.dart`：server 是共享热点，只留路由分发与
/// capabilities 两处接线。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart'
    show FfcDecodedImage, FfcImageFormat, FushiComputeImage;
import 'package:shelf/shelf.dart' as shelf;

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/ocr/ocr_types.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// 互联路径与 capabilities 键（wire 冻结）。
const String kScreenOcrPath = '/api/ocr/screen';
const String kScreenOcrCapability = 'screenOcrV1';

/// 一帧截图的字节上限：4K JPEG 约 1 MB、PNG 约 9 MB，16 MB 足够且挡住误传大文件。
const int kScreenOcrMaxBodyBytes = 16 * 1024 * 1024;

/// 解码后的像素上限（宽 × 高）：8K 以内，挡住解压炸弹。
const int kScreenOcrMaxPixels = 7680 * 4320;

/// 识别区域（截图像素坐标，左上原点）。
class ScreenOcrRegion {
  const ScreenOcrRegion({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final int x;
  final int y;
  final int width;
  final int height;

  /// 解析 `x,y,w,h`；格式错返回 null。是否落在图内由调用方按图尺寸再判。
  static ScreenOcrRegion? tryParse(String value) {
    final List<String> parts = value.split(',');
    if (parts.length != 4) return null;
    final List<int?> v = <int?>[
      for (final String part in parts) int.tryParse(part.trim()),
    ];
    if (v.any((int? n) => n == null)) return null;
    final ScreenOcrRegion region = ScreenOcrRegion(
      x: v[0]!,
      y: v[1]!,
      width: v[2]!,
      height: v[3]!,
    );
    if (region.x < 0 || region.y < 0 || region.width < 1 || region.height < 1) {
      return null;
    }
    return region;
  }

  bool fitsIn(int imageWidth, int imageHeight) =>
      x + width <= imageWidth && y + height <= imageHeight;
}

/// 一行识别结果（坐标都是整张截图的像素坐标）。
class ScreenOcrLine {
  const ScreenOcrLine({required this.text, required this.box, this.glyphs});

  final String text;
  final OcrRect box;

  /// 逐字框，`start` / `end` 是 [text] 内的 UTF-16 区间；null = 这一行没有字级几何
  /// （竖排行等），对端退回按行均分。
  final List<OcrGlyphBox>? glyphs;

  Map<String, Object?> toJson() => <String, Object?>{
    'text': text,
    'box': box.toJson(),
    if (glyphs != null)
      'glyphs': <Map<String, dynamic>>[
        for (final OcrGlyphBox glyph in glyphs!) glyph.toJson(),
      ],
  };
}

/// 把整块识别结果拆成逐行：块文字是各行无分隔拼接，逐字框的区间按拼接后的文字记，
/// 这里按行切开并改成行内区间；坐标平移 [dx] / [dy]（区域识别时回到整张截图）。
///
/// 没有行几何（识别器只给整块文字）时整块当一行、框取 [fallbackBox]。
List<ScreenOcrLine> screenOcrLines(
  OcrRecognition result, {
  required OcrRect fallbackBox,
  double dx = 0,
  double dy = 0,
}) {
  OcrRect shift(OcrRect r) => OcrRect(
    left: r.left + dx,
    top: r.top + dy,
    right: r.right + dx,
    bottom: r.bottom + dy,
  );
  final List<String>? lines = result.lines;
  final List<OcrRect>? boxes = result.lineBoxes;
  if (lines == null || boxes == null) {
    if (result.text.isEmpty) return const <ScreenOcrLine>[];
    return <ScreenOcrLine>[
      ScreenOcrLine(text: result.text, box: shift(fallbackBox)),
    ];
  }
  final List<OcrGlyphBox>? glyphs = result.glyphBoxes;
  final List<ScreenOcrLine> out = <ScreenOcrLine>[];
  int offset = 0;
  for (int i = 0; i < lines.length; i++) {
    final String text = lines[i];
    final int end = offset + text.length;
    List<OcrGlyphBox>? lineGlyphs;
    if (glyphs != null) {
      lineGlyphs = <OcrGlyphBox>[
        for (final OcrGlyphBox g in glyphs)
          if (g.start >= offset && g.end <= end)
            OcrGlyphBox(
              start: g.start - offset,
              end: g.end - offset,
              rect: shift(g.rect),
            ),
      ];
      if (lineGlyphs.isEmpty) lineGlyphs = null;
    }
    out.add(
      ScreenOcrLine(text: text, box: shift(boxes[i]), glyphs: lineGlyphs),
    );
    offset = end;
  }
  return out;
}

/// 外部识别结果（Mokuro 形状：Google Lens 的逐页识别产出它）→ 逐行。
///
/// 一个块 = 一行：Lens 的一段（paragraph）可能跨多行显示，但字级框 [MokuroBlock.regions]
/// 逐字给出，对端按字定位不受影响。区间按块内各行无分隔拼接记，正是这一行的 text。
List<ScreenOcrLine> screenOcrLinesFromMokuro(
  MokuroImage page, {
  double dx = 0,
  double dy = 0,
}) {
  OcrRect rect(MokuroRect r) => OcrRect(
    left: r.left + dx,
    top: r.top + dy,
    right: r.right + dx,
    bottom: r.bottom + dy,
  );
  final List<ScreenOcrLine> out = <ScreenOcrLine>[];
  for (final MokuroBlock block in page.blocks) {
    final String text = block.lines.join();
    if (text.trim().isEmpty) continue;
    final List<OcrGlyphBox> glyphs = <OcrGlyphBox>[
      for (final MangaOcrTextRegion region
          in block.regions ?? const <MangaOcrTextRegion>[])
        if (region.utf16Start >= 0 &&
            region.utf16End > region.utf16Start &&
            region.utf16End <= text.length)
          OcrGlyphBox(
            start: region.utf16Start,
            end: region.utf16End,
            rect: rect(region.rectangle),
          ),
    ];
    out.add(
      ScreenOcrLine(
        text: text,
        box: rect(block.rectangle),
        glyphs: glyphs.isEmpty ? null : glyphs,
      ),
    );
  }
  return out;
}

/// 不用本机模型、整帧交出去识别的引擎（Google Lens 等，app 注入）。
abstract interface class ScreenOcrExternalEngine {
  /// 引擎名（响应的 `engine` 字段，便于对端显示 / 排障）。
  String get id;

  /// 现在能否识别：null = 能；否则是拒绝原因（wire 冻结，例如 `lens_consent` =
  /// host 用户还没同意把截屏发给 Google Lens）。
  Future<String?> blockedReason();

  /// 识别一张编码好的图（整帧原字节，或区域裁图的 PNG），坐标按这张图的像素。
  Future<MokuroImage> recognize(Uint8List image);
}

/// 每次请求现选外部引擎：null = 用本机模型。
typedef ScreenOcrEngineSelector = ScreenOcrExternalEngine? Function();

/// 解码好的 RGBA 帧（在后台 isolate 里解，避免占住 server 的事件循环）。
class _DecodedFrame {
  const _DecodedFrame(
    this.rgba,
    this.width,
    this.height, {
    required this.imageWidth,
    required this.imageHeight,
    this.encodedCrop,
  });

  /// 识别用的像素（有区域时是区域裁图）。
  final Uint8List rgba;
  final int width;
  final int height;

  /// 整张截图的尺寸。
  final int imageWidth;
  final int imageHeight;

  /// 有区域且要交给外部引擎时：区域裁图编码成的 PNG。
  final Uint8List? encodedCrop;
}

/// 解码失败 / 过大（返回 null 时调用方报 400）。
_DecodedFrame? _decodeFrame(
  Uint8List bytes,
  ScreenOcrRegion? region, {
  bool encodeCrop = false,
}) {
  if (bytes.isEmpty) return null;
  final FushiComputeImage kernel = FushiComputeImage.instance;
  final ({int width, int height, FfcImageFormat format})? info = kernel.probe(
    bytes,
    orient: false,
  );
  if (info == null ||
      info.width <= 0 ||
      info.height <= 0 ||
      info.width * info.height > kScreenOcrMaxPixels) {
    return null;
  }
  if (region != null && !region.fitsIn(info.width, info.height)) {
    return null;
  }
  final FfcDecodedImage? decoded = kernel.decode(bytes, orient: false);
  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
    return null;
  }
  final int imageWidth = decoded.width;
  final int imageHeight = decoded.height;
  Uint8List pixels = decoded.pixels;
  int width = imageWidth;
  int height = imageHeight;
  if (region != null) {
    if (!region.fitsIn(imageWidth, imageHeight)) return null;
    pixels = _cropTightPixels(
      pixels,
      srcWidth: imageWidth,
      channels: decoded.channels,
      x: region.x,
      y: region.y,
      width: region.width,
      height: region.height,
    );
    width = region.width;
    height = region.height;
  }
  if (encodeCrop) {
    // 外部引擎吃编码图、不吃 RGBA：不做无用的像素转换。
    final Uint8List? encodedCrop = region == null
        ? null
        : kernel.rawToPng(
            pixels,
            width: width,
            height: height,
            channels: decoded.channels,
          );
    if (region != null && encodedCrop == null) return null;
    return _DecodedFrame(
      Uint8List(0),
      width,
      height,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
      encodedCrop: encodedCrop,
    );
  }
  final Uint8List rgba = decoded.channels == 4
      ? pixels
      : kernel.toRgba8(pixels, decoded.channels, width, height);
  return _DecodedFrame(
    rgba,
    width,
    height,
    imageWidth: imageWidth,
    imageHeight: imageHeight,
  );
}

Uint8List _cropTightPixels(
  Uint8List src, {
  required int srcWidth,
  required int channels,
  required int x,
  required int y,
  required int width,
  required int height,
}) {
  final int srcStride = srcWidth * channels;
  final int dstStride = width * channels;
  if (x == 0 && width == srcWidth) {
    return Uint8List.sublistView(src, y * srcStride, (y + height) * srcStride);
  }
  final Uint8List out = Uint8List(height * dstStride);
  for (int row = 0; row < height; row++) {
    final int srcOff = (y + row) * srcStride + x * channels;
    out.setRange(row * dstStride, (row + 1) * dstStride, src, srcOff);
  }
  return out;
}

/// 截屏识字的 host 侧：持有一个常驻文字图会话，处理 [kScreenOcrPath]。
class ScreenOcrHost {
  ScreenOcrHost({
    required MangaOcrService service,
    required Directory workDir,
    this.idleTimeout = const Duration(minutes: 5),
    ScreenOcrEngineSelector? externalEngine,
  }) : _service = service,
       _workDir = workDir,
       _externalEngine = externalEngine;

  final MangaOcrService _service;

  /// host 选了外部引擎（Google Lens）时返回它；null 选择器 / 返回 null = 本机模型。
  final ScreenOcrEngineSelector? _externalEngine;

  /// 会话要一个图片目录参数（文字图会话不读写它），给 host 自己的工作目录。
  final Directory _workDir;

  /// 最后一次请求后多久关掉常驻会话。
  final Duration idleTimeout;

  Future<MangaOcrPageSession>? _session;
  Timer? _idleTimer;
  bool _disposed = false;

  /// 正在用常驻会话识别的请求数：大于 0 时空闲计时不得关会话（关了会把在跑的
  /// 识别一起拒掉），归零时才开始计空闲。
  int _inFlight = 0;

  /// capabilities 用：选了外部引擎，或本平台能跑、模型已下载、服务支持文字图会话。
  ///
  /// 探测本身失败（模型目录解析不了、目录不可读等）按「不可用」报，并记日志：
  /// 这是 `/api/capabilities` 里一个可选能力位，它的探测异常不能把整份能力协商
  /// 打成 500（所有对端都会因此连不上），与 `mangaOcr` 能力位同一语义。真正发帧
  /// 时 [handle] 仍按原样把异常抛给 server。
  Future<bool> isAvailable() async {
    if (_externalEngine?.call() != null) return true;
    try {
      return await _localAvailable();
    } on Object catch (e, st) {
      engineLog.log('ScreenOcrHost.isAvailable', e, st);
      return false;
    }
  }

  Future<bool> _localAvailable() async {
    final MangaOcrService service = _service;
    if (service is! MangaOcrPageService) return false;
    if (!service.isSupportedPlatform) return false;
    return (await service.modelStatus()).canRun;
  }

  Future<MangaOcrTextImageSession> _textSession() async {
    // server 已停：不再新建常驻会话（否则停机后还会留下一个没人关的 ORT 会话）。
    if (_disposed) throw StateError('Screen OCR stopped');
    final Future<MangaOcrPageSession> session = _session ??= () async {
      final MangaOcrService service = _service;
      if (service is! MangaOcrPageService) {
        throw StateError('OCR service has no page sessions');
      }
      await _workDir.create(recursive: true);
      return (service as MangaOcrPageService).openPageSession(
        imageDirPath: _workDir.path,
        textImagesOnly: true,
      );
    }();
    try {
      final MangaOcrPageSession opened = await session;
      if (opened is! MangaOcrTextImageSession) {
        throw StateError('OCR session cannot read text images');
      }
      return opened as MangaOcrTextImageSession;
    } on Object {
      // 建会话失败不缓存：下次请求重建（模型可能刚下载好）。
      if (identical(_session, session)) _session = null;
      rethrow;
    }
  }

  void _armIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = null;
    if (_inFlight > 0) return;
    _idleTimer = Timer(idleTimeout, () => unawaited(_closeSession()));
  }

  Future<void> _closeSession() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final Future<MangaOcrPageSession>? session = _session;
    _session = null;
    if (session == null) return;
    try {
      await (await session).close();
    } on Object {
      // 建会话就失败了的会话无需关闭。
    }
  }

  /// server stop 时调用：关掉常驻会话、之后的请求一律 503。
  Future<void> dispose() async {
    _disposed = true;
    await _closeSession();
  }

  /// 识别一帧（区域可选）。图解不开 / 区域越界抛 [FormatException]。
  ///
  /// [engine] 非 null 时整帧（或区域裁图）交给它，不走本机模型。
  Future<Map<String, Object?>> recognize(
    Uint8List bytes, {
    ScreenOcrRegion? region,
    ScreenOcrExternalEngine? engine,
  }) async {
    final Stopwatch watch = Stopwatch()..start();
    final bool external = engine != null;
    final _DecodedFrame? frame = await runIsolateWithRoots(
      () => _decodeFrame(bytes, region, encodeCrop: external),
    );
    if (frame == null) {
      throw const FormatException(
        'image could not be decoded, is too large, or region is outside it',
      );
    }
    final double dx = (region?.x ?? 0).toDouble();
    final double dy = (region?.y ?? 0).toDouble();
    if (engine != null) {
      final MokuroImage page = await engine.recognize(
        frame.encodedCrop ?? bytes,
      );
      return _response(
        frame,
        region,
        watch,
        engine: engine.id,
        vertical:
            page.blocks.isNotEmpty &&
            page.blocks.every((MokuroBlock b) => b.isVertical),
        lines: screenOcrLinesFromMokuro(page, dx: dx, dy: dy),
      );
    }
    // 先占位再拿会话：拿会话 / 识别期间空闲计时不会把这个会话关掉。
    _inFlight++;
    _idleTimer?.cancel();
    _idleTimer = null;
    final OcrRecognition result;
    try {
      final MangaOcrTextImageSession session = await _textSession();
      result = await session.recognizeTextImage(
        frame.rgba,
        width: frame.width,
        height: frame.height,
      );
    } finally {
      _inFlight--;
      _armIdleTimer();
    }
    final List<ScreenOcrLine> lines = screenOcrLines(
      result,
      fallbackBox: OcrRect(
        left: 0,
        top: 0,
        right: frame.width.toDouble(),
        bottom: frame.height.toDouble(),
      ),
      dx: dx,
      dy: dy,
    );
    return _response(
      frame,
      region,
      watch,
      engine: 'local',
      vertical: result.vertical,
      lines: lines,
    );
  }

  Map<String, Object?> _response(
    _DecodedFrame frame,
    ScreenOcrRegion? region,
    Stopwatch watch, {
    required String engine,
    required bool vertical,
    required List<ScreenOcrLine> lines,
  }) {
    return <String, Object?>{
      'width': frame.imageWidth,
      'height': frame.imageHeight,
      if (region != null)
        'region': <String, int>{
          'x': region.x,
          'y': region.y,
          'width': region.width,
          'height': region.height,
        },
      'ms': watch.elapsedMilliseconds,
      'engine': engine,
      'vertical': vertical,
      'lines': <Map<String, Object?>>[
        for (final ScreenOcrLine line in lines) line.toJson(),
      ],
    };
  }

  /// shelf 路由处理（路径已由 server 匹配为 [kScreenOcrPath]）。
  Future<shelf.Response> handle(shelf.Request request) async {
    if (request.method != 'POST') return shelf.Response(405);
    if (_disposed) return shelf.Response(503, body: 'Screen OCR stopped');
    final ScreenOcrExternalEngine? engine = _externalEngine?.call();
    if (engine != null) {
      final String? blocked = await engine.blockedReason();
      if (blocked != null) {
        return _jsonError(403, <String, String>{'reason': blocked});
      }
    } else if (_session == null && !await _localAvailable()) {
      // 会话已开着 = 模型早已就绪；只在要新建会话时查模型（modelStatus 会递归量
      // 模型目录占用，不该每帧都扫一遍磁盘）。
      return shelf.Response(503, body: 'OCR models are not ready on this host');
    }
    ScreenOcrRegion? region;
    final String? regionParam = request.url.queryParameters['region'];
    if (regionParam != null) {
      region = ScreenOcrRegion.tryParse(regionParam);
      if (region == null) {
        return shelf.Response(400, body: 'region must be x,y,w,h');
      }
    }
    final int? declared = request.contentLength;
    if (declared != null && declared > kScreenOcrMaxBodyBytes) {
      return shelf.Response(413);
    }
    final BytesBuilder body = BytesBuilder(copy: false);
    await for (final List<int> chunk in request.read()) {
      body.add(chunk);
      if (body.length > kScreenOcrMaxBodyBytes) return shelf.Response(413);
    }
    if (body.isEmpty) return shelf.Response(400, body: 'empty body');
    try {
      final Map<String, Object?> result = await recognize(
        body.takeBytes(),
        region: region,
        engine: engine,
      );
      return shelf.Response.ok(
        jsonEncode(result),
        headers: <String, String>{'content-type': 'application/json'},
      );
    } on FormatException catch (e) {
      return shelf.Response(400, body: e.message);
    } on Exception catch (e) {
      // 外部引擎（网络 / 对方服务）失败：502 让对端说清是引擎失败。本机模型的异常照旧上抛。
      if (engine == null) rethrow;
      return _jsonError(502, <String, String>{
        'reason': 'engine_failed',
        'detail': '$e',
      });
    }
  }

  static shelf.Response _jsonError(int status, Map<String, String> body) =>
      shelf.Response(
        status,
        body: jsonEncode(body),
        headers: <String, String>{'content-type': 'application/json'},
      );
}
