/// 应用内识字选取页：截屏识字（iOS 截自己的窗口）与拍照查词（Android / iOS 相机）
/// 的识别结果都在这里点字查词。
///
/// Android 截屏识字不走这里：它用 MediaProjection 截整屏，识别与选取层都在原生侧
/// （同一条流程服务应用内与应用外）。
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/floating_ball/screen_ocr_card_image.dart';
import 'package:fushi/src/floating_ball/screen_ocr_text_block.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_lookup_host.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show FushiFloatingPill, fushiFloatingToolbarPalette;
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_status_bar_color_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/visual_search/visual_search_flow.dart'
    show searchImageBytes;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// 一次点选的结果：哪一行、行内第几个 UTF-16 码元、被点字符的框（逻辑像素）。
class ScreenOcrHit {
  const ScreenOcrHit({
    required this.line,
    required this.charIndex,
    required this.charRect,
    required this.lineRect,
  });

  final SystemOcrTextLine line;
  final int charIndex;
  final Rect charRect;
  final Rect lineRect;
}

/// 把点在屏幕上的 [point]（逻辑像素）映射到识别结果里的某一行某个字。
///
/// [scale] = 逻辑像素 / 送检图像素（截图是物理像素，等于 1 / devicePixelRatio）。
/// 行带词框（[SystemOcrTextLine.segments]，Windows OCR 给）时先按词框定位到被点的
/// 那个词，再在词内等分（BUG-4367：整行等分在日英混排、行内有空隙时会差出好几个
/// 字）；只有行框时按行内等分估计：竖排沿高度、横排沿宽度。点在行框外（含
/// [slop] 容差）返回 null。
///
/// 多行框都盖住落点时（反馈 Eemf0HOZhj，BUG-4069）：先要落点真在框里（只靠 [slop]
/// 容差够到的排后），再取落点离「行的中线」最近的那一行（横排看上下、竖排看左右），
/// 最后才比面积。以前直接取面积最小的那一行：识别器把下划线 / 分隔线读成一条扁长的
/// 「ー」行、压在文字行的下半截上时，它面积更小，点这一行任何字都命中「ー」——
/// 查出来永远是「ー」。人点字点的是字身，离文字行的中线近、离下划线的中线远。
ScreenOcrHit? screenOcrHitTest({
  required List<SystemOcrTextLine> lines,
  required Offset point,
  required double scale,
  double slop = 4,
}) {
  SystemOcrTextLine? best;
  Rect? bestRect;
  ({bool outside, double offCenter, double area})? bestKey;
  for (final SystemOcrTextLine line in lines) {
    final Rect rect = _scaleRect(line.rect, scale);
    if (!rect.inflate(slop).contains(point)) continue;
    final ({bool outside, double offCenter, double area}) key = (
      outside: !rect.contains(point),
      offCenter: line.isVertical
          ? (point.dx - rect.center.dx).abs()
          : (point.dy - rect.center.dy).abs(),
      area: rect.width * rect.height,
    );
    if (bestKey == null || _closerLine(key, bestKey)) {
      best = line;
      bestRect = rect;
      bestKey = key;
    }
  }
  if (best == null || bestRect == null) return null;
  if (best.segments.isNotEmpty) {
    final ScreenOcrHit? bySegment = _hitBySegment(
      line: best,
      lineRect: bestRect,
      point: point,
      scale: scale,
    );
    if (bySegment != null) return bySegment;
  }
  final List<String> glyphs = best.text.characters.toList();
  if (glyphs.isEmpty) return null;
  final int count = glyphs.length;
  final double fraction = best.isVertical
      ? (point.dy - bestRect.top) / bestRect.height
      : (point.dx - bestRect.left) / bestRect.width;
  final int glyph = (fraction.clamp(0.0, 1.0) * count).floor().clamp(
    0,
    count - 1,
  );
  int charIndex = 0;
  for (int i = 0; i < glyph; i++) {
    charIndex += glyphs[i].length;
  }
  final Rect charRect = best.isVertical
      ? Rect.fromLTWH(
          bestRect.left,
          bestRect.top + bestRect.height * glyph / count,
          bestRect.width,
          bestRect.height / count,
        )
      : Rect.fromLTWH(
          bestRect.left + bestRect.width * glyph / count,
          bestRect.top,
          bestRect.width / count,
          bestRect.height,
        );
  return ScreenOcrHit(
    line: best,
    charIndex: charIndex,
    charRect: charRect,
    lineRect: bestRect,
  );
}

/// 两行都盖住落点时 [a] 是否比 [b] 更像被点的那行（见 [screenOcrHitTest]）。
bool _closerLine(
  ({bool outside, double offCenter, double area}) a,
  ({bool outside, double offCenter, double area}) b,
) {
  if (a.outside != b.outside) return !a.outside;
  if (a.offCenter != b.offCenter) return a.offCenter < b.offCenter;
  return a.area < b.area;
}

/// 按词框定位：找包含落点的词，落在词与词之间的空隙 / 行框容差里时取离落点最近
/// 的词（平面距离：Lens 一段跨好几行显示，同一段里上下两行的字沿阅读方向的区间
/// 是重叠的，只比阅读方向会点到上一行去）；词内按字等分（词通常只有一两个字，
/// 误差远小于整行等分）。
ScreenOcrHit? _hitBySegment({
  required SystemOcrTextLine line,
  required Rect lineRect,
  required Offset point,
  required double scale,
}) {
  final bool vertical = line.isVertical;
  SystemOcrTextSegment? picked;
  Rect? pickedRect;
  double pickedDistance = double.infinity;
  for (final SystemOcrTextSegment segment in line.segments) {
    final Rect rect = _scaleRect(segment.rect, scale);
    final double dx = point.dx < rect.left
        ? rect.left - point.dx
        : point.dx > rect.right
        ? point.dx - rect.right
        : 0.0;
    final double dy = point.dy < rect.top
        ? rect.top - point.dy
        : point.dy > rect.bottom
        ? point.dy - rect.bottom
        : 0.0;
    final double distance = dx * dx + dy * dy;
    if (distance < pickedDistance) {
      picked = segment;
      pickedRect = rect;
      pickedDistance = distance;
      if (distance == 0) break;
    }
  }
  if (picked == null || pickedRect == null) return null;
  final List<String> glyphs = line.text
      .substring(picked.start, picked.end)
      .characters
      .toList();
  if (glyphs.isEmpty) return null;
  final int count = glyphs.length;
  final double fraction = vertical
      ? (point.dy - pickedRect.top) / pickedRect.height
      : (point.dx - pickedRect.left) / pickedRect.width;
  final int glyph = (fraction.clamp(0.0, 1.0) * count).floor().clamp(
    0,
    count - 1,
  );
  int charIndex = picked.start;
  for (int i = 0; i < glyph; i++) {
    charIndex += glyphs[i].length;
  }
  final Rect charRect = vertical
      ? Rect.fromLTWH(
          pickedRect.left,
          pickedRect.top + pickedRect.height * glyph / count,
          pickedRect.width,
          pickedRect.height / count,
        )
      : Rect.fromLTWH(
          pickedRect.left + pickedRect.width * glyph / count,
          pickedRect.top,
          pickedRect.width / count,
          pickedRect.height,
        );
  return ScreenOcrHit(
    line: line,
    charIndex: charIndex,
    charRect: charRect,
    lineRect: lineRect,
  );
}

Rect _scaleRect(Rect rect, double scale) => Rect.fromLTRB(
  rect.left * scale,
  rect.top * scale,
  rect.right * scale,
  rect.bottom * scale,
);

/// 送检图在选取页上怎么摆。
enum ScreenOcrImageFit {
  /// 截屏：截的就是当前窗口，与页面同形——贴宽、顶对齐，和截屏前的画面重合。
  window,

  /// 照片：形状任意，等比缩放后整张放进页面并居中（上下或左右留黑边）。
  contain,
}

/// 送检图在选取页上的位置：[origin] 是图左上角（逻辑像素），[scale] = 逻辑像素 /
/// 送检图像素。行框、点击坐标都经它换算。
class ScreenOcrImageLayout {
  const ScreenOcrImageLayout({required this.origin, required this.scale});

  factory ScreenOcrImageLayout.of({
    required Size box,
    required int imageWidth,
    required int imageHeight,
    required ScreenOcrImageFit fit,
  }) {
    if (imageWidth <= 0 || imageHeight <= 0) {
      return const ScreenOcrImageLayout(origin: Offset.zero, scale: 1);
    }
    switch (fit) {
      case ScreenOcrImageFit.window:
        // 截图宽 = 窗口宽 × dpr；按宽换算，高度方向同一比例（截图与窗口同形）。
        return ScreenOcrImageLayout(
          origin: Offset.zero,
          scale: box.width / imageWidth,
        );
      case ScreenOcrImageFit.contain:
        final double scale = math.min(
          box.width / imageWidth,
          box.height / imageHeight,
        );
        return ScreenOcrImageLayout(
          origin: Offset(
            (box.width - imageWidth * scale) / 2,
            (box.height - imageHeight * scale) / 2,
          ),
          scale: scale,
        );
    }
  }

  final Offset origin;
  final double scale;

  /// 送检图像素坐标的框 → 页面坐标。
  Rect toPage(Rect imageRect) => _scaleRect(imageRect, scale).shift(origin);

  /// 整张图在页面上占的框。
  Rect imageRect(int imageWidth, int imageHeight) =>
      origin & Size(imageWidth * scale, imageHeight * scale);
}

/// 截图 / 照片 + 识别结果的全屏选取页。图按 [fit] 摆放（截屏与窗口重合，照片
/// 等比居中），行框描边；点字把整行交给应用内查词弹窗（弹窗宿主挂在导航之上，
/// 盖在本页上面）。点空白或关闭钮退出。
class ScreenOcrPickerPage extends StatelessWidget {
  const ScreenOcrPickerPage({
    required this.imageBytes,
    required this.result,
    this.fit = ScreenOcrImageFit.window,
    super.key,
  });

  final Uint8List imageBytes;
  final SystemOcrPageResult result;
  final ScreenOcrImageFit fit;

  @override
  Widget build(BuildContext context) {
    final _OcrLineFrameStyle frame = _OcrLineFrameStyle.of(context);
    final Color lineFill = frame.fill;
    final Color lineStroke = frame.stroke;
    return FushiStatusBarColorScope(
      background: Colors.black,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final ScreenOcrImageLayout layout = ScreenOcrImageLayout.of(
              box: constraints.biggest,
              imageWidth: result.imageWidth,
              imageHeight: result.imageHeight,
              fit: fit,
            );
            return GestureDetector(
              key: const ValueKey<String>('screen_ocr_picker_surface'),
              behavior: HitTestBehavior.opaque,
              onTapUp: (TapUpDetails details) {
                final ScreenOcrHit? hit = screenOcrHitTest(
                  lines: result.lines,
                  point: details.localPosition - layout.origin,
                  scale: layout.scale,
                );
                if (hit == null) {
                  Navigator.of(context).maybePop();
                  return;
                }
                // BUG-4707：查词文字 = 被点行 + 同一文本块后续行的续文（词折到下一行
                // 时不在行尾截断）；制卡例句 = 块里含被点字的整句（反馈 1Mwaro8UTC）。
                final ScreenOcrBlockLookup lookup = screenOcrBlockLookupForHit(
                  lines: result.lines,
                  hit: hit.line,
                  charIndex: hit.charIndex,
                );
                FloatingLyricLookupNotifier.instance.requestLookup(
                  lookup.text,
                  hit.charIndex,
                  selectionRect: hit.charRect.shift(layout.origin),
                  sentence: lookup.sentence,
                  // 反馈 Gz7z6Y6Mbr：识别用的这张图 + 所点文本块，制卡时裁成卡图。
                  cardImage: screenOcrCardImageForHit(
                    bytes: imageBytes,
                    lines: result.lines,
                    hit: hit.line,
                  ),
                );
              },
              child: Stack(
                children: <Widget>[
                  Positioned.fromRect(
                    rect: layout.imageRect(
                      result.imageWidth,
                      result.imageHeight,
                    ),
                    child: Image.memory(
                      imageBytes,
                      fit: BoxFit.fill,
                      gaplessPlayback: true,
                    ),
                  ),
                  Positioned.fill(
                    child: ColoredBox(
                      color: Colors.black.withValues(alpha: 0.18),
                    ),
                  ),
                  for (final SystemOcrTextLine line in result.lines)
                    Positioned.fromRect(
                      rect: layout.toPage(line.rect).inflate(2),
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: lineFill,
                            border: Border.all(color: lineStroke, width: 1.5),
                            // 两套设计系统都给行框 4 圆角（M3E 不再是直角框）。
                            borderRadius: const BorderRadius.all(
                              Radius.circular(4),
                            ),
                          ),
                        ),
                      ),
                    ),
                  SafeArea(
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        // 浮动胶囊弹簧上浮淡入（减弱动态效果 / 墨水屏下静止）。
                        child: FushiStaggeredEntrance(
                          index: 0,
                          child: _hintPill(
                            context,
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                FushiIconButtonControl(
                                  key: const ValueKey<String>(
                                    'screen_ocr_picker_close',
                                  ),
                                  tooltip: MaterialLocalizations.of(
                                    context,
                                  ).closeButtonTooltip,
                                  icon: const FushiIcon(FushiIcons.close),
                                  onPressed: () =>
                                      Navigator.of(context).maybePop(),
                                ),
                                Flexible(
                                  child: Text(
                                    t.floating_ball_ocr_pick_hint,
                                    style: context.fushiType.labelLarge
                                        .copyWith(color: frame.hintColor),
                                  ),
                                ),
                                // 认错 / 漏认的字：裁出来用图片搜索认。
                                FushiIconButtonControl(
                                  key: const ValueKey<String>(
                                    'screen_ocr_picker_visual_search',
                                  ),
                                  tooltip: t.visual_search_action,
                                  icon: const FushiIcon(FushiIcons.imageSearch),
                                  onPressed: () => unawaited(
                                    searchImageBytes(context, imageBytes),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// 左上角「关闭 + 提示」胶囊：浮在截图上的控件层。MD3 是 M3E 悬浮胶囊；Apple 是液态玻璃胶囊（截图本身是 Flutter 图像，玻璃能折射到它），
  /// 降低透明度时由 [fushiGlassSettings] 回落实色。
  Widget _hintPill(BuildContext context, Widget child) {
    return FushiSkinSwitch(
      apple: (BuildContext context) => GlassContainer(
        useOwnLayer: true,
        quality: fushiGlassQuality(context),
        settings: fushiGlassSettings(context),
        shape: const LiquidRoundedSuperellipse(borderRadius: 22),
        child: child,
      ),
      material: (BuildContext context) {
        // M3E 悬浮工具栏同一套胶囊（surfaceContainer + Elevation 3 投影，墨水屏
        // 改描边），与阅读器 / 首页的浮动工具栏一致。
        return FushiFloatingPill(
          color: fushiFloatingToolbarPalette(context).container,
          padding: EdgeInsets.zero,
          child: child,
        );
      },
    );
  }
}

/// 识别行框的样式契约：MD3 主题色描边 + 浅主题色底。Apple 单色强调色（浅色黑 /
/// 深色白）压在任意截图上不保证看得见，行框改成「实况文本」那样的白色半透明底 +
/// 白描边——截图已压暗 18%，白框在亮暗两种画面上都分得出来。
@immutable
class _OcrLineFrameStyle implements FushiSkinStyle {
  const _OcrLineFrameStyle({
    required this.fill,
    required this.stroke,
    required this.hintColor,
  });

  factory _OcrLineFrameStyle.of(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return fushiStyleBySkin<_OcrLineFrameStyle>(
      context,
      material: () => _OcrLineFrameStyle(
        fill: colors.primary.withValues(alpha: 0.12),
        stroke: colors.primary,
        hintColor: fushiFloatingToolbarPalette(context).foreground,
      ),
      apple: () => _OcrLineFrameStyle(
        fill: Colors.white.withValues(alpha: 0.16),
        stroke: Colors.white.withValues(alpha: 0.9),
        hintColor: appleColorsOf(context).label,
      ),
    );
  }

  final Color fill;
  final Color stroke;

  /// 顶部提示文字色。
  final Color hintColor;
}
