import 'dart:async';
import 'dart:collection';
import 'dart:ui';

import 'package:characters/characters.dart';
import 'package:fushi/src/media/video/graphic_subtitle_ocr_types.dart';

typedef PdfOcrHit = ({String text, int offset, Rect documentRect});

/// PDFium 的栅格和 viewer 的 pageRect 都已旋转到显示方向。按两个轴分别映射，
/// 避免对非 0° 页重复旋转，也兼容缩放和像素取整。
PdfOcrHit? pdfOcrHit(
  GraphicSubtitleOcrFrame frame,
  Rect pageRect,
  Offset point,
) {
  if (pageRect.isEmpty ||
      frame.imageSize.isEmpty ||
      !pageRect.contains(point)) {
    return null;
  }
  final double sx = pageRect.width / frame.imageSize.width;
  final double sy = pageRect.height / frame.imageSize.height;
  final Offset pixel = Offset(
    (point.dx - pageRect.left) / sx,
    (point.dy - pageRect.top) / sy,
  );
  GraphicSubtitleOcrChar? best;
  double distance = double.infinity;
  for (final GraphicSubtitleOcrChar glyph in frame.chars) {
    if (!glyph.rect.contains(pixel)) continue;
    final double d = (glyph.rect.center - pixel).distanceSquared;
    if (d < distance) {
      best = glyph;
      distance = d;
    }
  }
  if (best == null) return null;
  final Rect box = best.rect;
  return (
    text: best.sentence,
    offset: best.sentence.characters.take(best.graphemeIndex).toString().length,
    documentRect: Rect.fromLTWH(
      pageRect.left + box.left * sx,
      pageRect.top + box.top * sy,
      box.width * sx,
      box.height * sy,
    ),
  );
}

/// 一份文档一个缓存。只保留文字和字框，合并同页请求，跨页渲染串行，
/// 避免连续点多页时同时保留一堆扫描原图。关闭后丢弃队列及在途结果。
class PdfPageOcrCache {
  PdfPageOcrCache(this._read);
  final Future<GraphicSubtitleOcrFrame?> Function(int page) _read;
  final LinkedHashMap<int, GraphicSubtitleOcrFrame> _ready =
      LinkedHashMap<int, GraphicSubtitleOcrFrame>();
  final Map<int, Future<GraphicSubtitleOcrFrame?>> _pending =
      <int, Future<GraphicSubtitleOcrFrame?>>{};
  bool _closed = false;
  Future<void> _tail = Future<void>.value();

  bool isNew(int page) =>
      !_ready.containsKey(page) && !_pending.containsKey(page);

  Future<GraphicSubtitleOcrFrame?> load(int page) {
    if (_closed) return Future<GraphicSubtitleOcrFrame?>.value();
    final GraphicSubtitleOcrFrame? frame = _ready.remove(page);
    if (frame != null) {
      _ready[page] = frame;
      return Future<GraphicSubtitleOcrFrame?>.value(frame);
    }
    return _pending.putIfAbsent(page, () {
      final Completer<GraphicSubtitleOcrFrame?> done =
          Completer<GraphicSubtitleOcrFrame?>();
      _tail = _tail.then((_) async {
        try {
          final GraphicSubtitleOcrFrame? result = _closed
              ? null
              : await _read(page);
          if (!_closed && result != null) {
            _ready[page] = result;
            if (_ready.length > 8) _ready.remove(_ready.keys.first);
          }
          done.complete(_closed ? null : result);
        } catch (error, stack) {
          done.completeError(error, stack);
        } finally {
          _pending.remove(page);
        }
      });
      return done.future;
    });
  }

  void dispose() {
    _closed = true;
    _ready.clear();
  }
}
