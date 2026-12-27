import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 整段塑形可查词文本的共享几何与装饰原语（BUG-6504）。
///
/// 纯布局与绘制层，与设计系统（M3E / Cupertino）无关。
///
/// 动机：视频字幕（`video_subtitle_overlay.dart`）、源文本查词条
/// （`clipboard_lookup_text_panel.dart`）、Galgame 台词行
/// （`texthooker_page.dart`）曾把句子按字素簇拆成逐个独立 `Text(char)` 放进
/// `Wrap` / `Row`。HarfBuzz 无法跨 widget 做阿拉伯 / 波斯 / 乌尔都 / 叙利亚等
/// 连写脚本的上下文塑形（每个字母退化成孤立形态），同时破坏 `لا` 必连字、
/// 印度系合字、成对标点镜像与 UAX#9 换行后双向重排。
///
/// 根本解：整行交给 `Text.rich` / `RichText` 一次塑形，按需从已布局的
/// [RenderParagraph] 读取每个字素簇的真实盒（`getBoxesForSelection`），承接
/// 逐字命中、查词底色高亮、悬停高亮与选词光标环——不复制 `TextPainter` 重排。

/// 一个字素簇在段落文本里的 UTF-16 码元半开区间 `[start, end)`。
typedef GraphemeUtf16Range = ({int start, int end});

/// 逐字素簇列出 [text] 中每个字位对应的 UTF-16 区间（与 `text.characters` 同序）。
List<GraphemeUtf16Range> graphemeUtf16Ranges(String text) {
  final List<GraphemeUtf16Range> ranges = <GraphemeUtf16Range>[];
  int offset = 0;
  for (final String grapheme in text.characters) {
    final int end = offset + grapheme.length;
    ranges.add((start: offset, end: end));
    offset = end;
  }
  return ranges;
}

/// 在 [root] 及其后代里找第一个 [RenderParagraph]（跨过 `Text.rich` /
/// `ImageFiltered` / `Semantics` / `Transform` 等包装层）。
RenderParagraph? findDescendantRenderParagraph(RenderObject? root) {
  if (root == null) return null;
  if (root is RenderParagraph) return root;
  RenderParagraph? found;
  void visit(RenderObject child) {
    if (found != null) return;
    if (child is RenderParagraph) {
      found = child;
      return;
    }
    child.visitChildren(visit);
  }

  root.visitChildren(visit);
  return found;
}

/// 把 [ui.TextBox] 规范成 `left <= right` 的 [Rect]。
Rect normalizeTextBoxRect(ui.TextBox box) => Rect.fromLTRB(
  math.min(box.left, box.right),
  box.top,
  math.max(box.left, box.right),
  box.bottom,
);

/// 合并一组 [ui.TextBox] 的包围盒；空或全为空矩形返回 [Rect.zero]。
Rect paragraphUnionBoxes(List<ui.TextBox> boxes) {
  Rect? union;
  for (final ui.TextBox box in boxes) {
    final Rect r = normalizeTextBoxRect(box);
    if (r.isEmpty) continue;
    union = union == null ? r : union.expandToInclude(r);
  }
  return union ?? Rect.zero;
}

/// 单个 HarfBuzz 塑形簇回退扩展的上限（UTF-16 码元）。
const int _kMaxClusterUnits = 12;

/// 在 [paragraph] 中读取 `[utf16Start, utf16End)` 的选区盒；当 Dart 的
/// `characters` 把高棉 / 缅甸 / 印度系合字（Unicode 15.1 GB9c `InCB=Linker`
/// 辅音连缀，如高棉 `ស្តី`、缅甸 `င်္ဂ`）拆成多个子字素簇，导致 SkParagraph 对
/// 单个子区间返回空列表时，向左右扩展到包含该子区间的最小非空 HarfBuzz 塑形簇
/// （不跨越空白 / 换行 / 占位符，最多扩至 12 个 UTF-16 码元）。
List<ui.TextBox> _selectionBoxesWithClusterFallback(
  RenderParagraph paragraph,
  int utf16Start,
  int utf16End, {
  required ui.BoxHeightStyle boxHeightStyle,
}) {
  final List<ui.TextBox> direct = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: utf16Start, extentOffset: utf16End),
    boxHeightStyle: boxHeightStyle,
  );
  if (direct.any((ui.TextBox b) => !normalizeTextBoxRect(b).isEmpty)) {
    return direct;
  }
  final String plain = paragraph.text.toPlainText(
    includeSemanticsLabels: false,
  );
  if (utf16Start < 0 || utf16End > plain.length || utf16End <= utf16Start) {
    return direct;
  }
  bool isClusterBarrier(int codeUnit) =>
      codeUnit == 0x20 ||
      codeUnit == 0x09 ||
      codeUnit == 0x0A ||
      codeUnit == 0x0D ||
      codeUnit == 0x00A0 ||
      codeUnit == 0xFFFC;
  for (int i = utf16Start; i < utf16End; i++) {
    if (isClusterBarrier(plain.codeUnitAt(i))) return direct;
  }
  int minStart = utf16Start;
  while (minStart > 0 &&
      utf16End - minStart < _kMaxClusterUnits &&
      !isClusterBarrier(plain.codeUnitAt(minStart - 1))) {
    minStart--;
  }
  int maxEnd = utf16End;
  while (maxEnd < plain.length &&
      maxEnd - utf16Start < _kMaxClusterUnits &&
      !isClusterBarrier(plain.codeUnitAt(maxEnd))) {
    maxEnd++;
  }
  // 按扩幅从小到大寻找最小非空塑形簇。
  final int maxSpan = math.min(_kMaxClusterUnits, maxEnd - minStart);
  for (int span = (utf16End - utf16Start) + 1; span <= maxSpan; span++) {
    final int sMin = math.max(minStart, utf16End - span);
    final int sMax = math.min(utf16Start, maxEnd - span);
    for (int s = sMax; s >= sMin; s--) {
      final int e = s + span;
      if (e < utf16End || e > maxEnd) continue;
      final List<ui.TextBox> expanded = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: s, extentOffset: e),
        boxHeightStyle: boxHeightStyle,
      );
      if (expanded.any((ui.TextBox b) => !normalizeTextBoxRect(b).isEmpty)) {
        return expanded;
      }
    }
  }
  return direct;
}

/// 已布局的 [paragraph] 中 UTF-16 区间 `[utf16Start, utf16End)` 的局部包围盒。
Rect paragraphRangeLocalRect(
  RenderParagraph paragraph,
  int utf16Start,
  int utf16End, {
  ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.max,
}) {
  if (!paragraph.attached || !paragraph.hasSize || utf16End <= utf16Start) {
    return Rect.zero;
  }
  final List<ui.TextBox> boxes = _selectionBoxesWithClusterFallback(
    paragraph,
    utf16Start,
    utf16End,
    boxHeightStyle: boxHeightStyle,
  );
  if (boxes.isEmpty) return Rect.zero;
  final List<Rect> lineRuns = mergeParagraphBoxesByLine(boxes);
  if (lineRuns.length <= 1) {
    return lineRuns.isEmpty ? Rect.zero : lineRuns.single;
  }
  // 软换行边界上的组合标记（如老挝文 `ດີ`）在 SkParagraph 下可能同时产出上一行
  // 越出 `paragraph.size.width` 的幽灵盒与下一行实际盒；丢弃越界幽灵盒，避免单字
  // 命中区跨两行吞掉无关字符。
  final double maxWidth = paragraph.size.width;
  final List<Rect> inBounds = <Rect>[
    for (final Rect r in lineRuns)
      if (r.left >= -1.0 && r.right <= maxWidth + 1.0) r,
  ];
  final List<Rect> effective = inBounds.isNotEmpty ? inBounds : lineRuns;
  Rect union = effective.first;
  for (int i = 1; i < effective.length; i++) {
    union = union.expandToInclude(effective[i]);
  }
  return union;
}

/// 已布局的 [paragraph] 中 UTF-16 区间 `[utf16Start, utf16End)` 的全局屏幕包围盒。
Rect paragraphRangeGlobalRect(
  RenderParagraph paragraph,
  int utf16Start,
  int utf16End, {
  ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.max,
}) {
  final Rect local = paragraphRangeLocalRect(
    paragraph,
    utf16Start,
    utf16End,
    boxHeightStyle: boxHeightStyle,
  );
  if (local.isEmpty) return Rect.zero;
  return MatrixUtils.transformRect(paragraph.getTransformTo(null), local);
}

/// 按局部坐标在一组字素簇矩形里反查命中的下标：先精确包含，miss 时在半字宽 /
/// [minTolerance] 欧氏容差（[_squaredHitTolerance]）内取最近字；空矩形跳过，无命中返回 -1。
int resolveGraphemeRectHit(
  List<Rect> graphemeRects,
  Offset point, {
  double minTolerance = 4.0,
}) {
  for (int i = 0; i < graphemeRects.length; i++) {
    final Rect r = graphemeRects[i];
    if (r.isEmpty) continue;
    if (r.contains(point)) return i;
  }
  int bestIndex = -1;
  double bestDistance = double.infinity;
  for (int i = 0; i < graphemeRects.length; i++) {
    final Rect r = graphemeRects[i];
    if (r.isEmpty) continue;
    final double distance = _squaredDistanceToRect(r, point);
    if (distance >= bestDistance) continue;
    if (distance <= _squaredHitTolerance(r, minTolerance)) {
      bestDistance = distance;
      bestIndex = i;
    }
  }
  return bestIndex;
}

/// 在已布局的 [paragraph] 里按局部坐标 [point] 反查命中的字素簇：结果与「对全部
/// [ranges] 求 [paragraphRangeLocalRect] 再交 [resolveGraphemeRectHit]」一致，但只算指针
/// 附近的字位。鼠标每移动一次都要反查，长台词 / 源文逐字量全文会卡。
///
/// 沿逻辑序二分：先问一段文字的行带离指针多远，够不着就整段跳过，剩下
/// [_kGraphemeHitLeaf] 个以内才逐字量。判据是真实选区盒，不经
/// `getPositionForOffset`——那一层在双向混排的方向边界上会落到视觉不相邻的字。
({int index, Rect rect})? hitParagraphGrapheme(
  RenderParagraph paragraph,
  List<GraphemeUtf16Range> ranges,
  Offset point, {
  double minTolerance = 4.0,
}) {
  if (ranges.isEmpty || !paragraph.attached || !paragraph.hasSize) return null;

  // 第 [from, to) 个字位所在的行带。前后各放宽一个塑形簇，跨段边界的合字也算在内。
  List<Rect> bandsOf(int from, int to) => mergeParagraphBoxesByLine(
    paragraph.getBoxesForSelection(
      TextSelection(
        baseOffset: math.max(0, ranges[from].start - _kMaxClusterUnits),
        extentOffset: math.min(
          ranges.last.end,
          ranges[to - 1].end + _kMaxClusterUnits,
        ),
      ),
      boxHeightStyle: ui.BoxHeightStyle.max,
    ),
  );

  final Map<int, Rect> measured = <int, Rect>{};
  Rect rectAt(int i) => measured.putIfAbsent(
    i,
    () => paragraphRangeLocalRect(paragraph, ranges[i].start, ranges[i].end),
  );

  // 只留行带满足 [reachable] 的叶段，按逻辑序返回其字位下标。
  Iterable<int> near(bool Function(Rect band) reachable) sync* {
    final List<({int from, int to})> stack = <({int from, int to})>[
      (from: 0, to: ranges.length),
    ];
    while (stack.isNotEmpty) {
      final ({int from, int to}) part = stack.removeLast();
      if (!bandsOf(part.from, part.to).any(reachable)) continue;
      if (part.to - part.from <= _kGraphemeHitLeaf) {
        for (int i = part.from; i < part.to; i++) {
          yield i;
        }
        continue;
      }
      final int mid = (part.from + part.to) >> 1;
      stack
        ..add((from: mid, to: part.to))
        ..add((from: part.from, to: mid));
    }
  }

  for (final int i in near((Rect band) => band.contains(point))) {
    final Rect r = rectAt(i);
    if (!r.isEmpty && r.contains(point)) return (index: i, rect: r);
  }

  // 字缝 / 行尾：行带的容差是带内任一字位容差的上界，够不着就整段跳过。
  ({int index, Rect rect})? best;
  double bestDistance = double.infinity;
  bool reachable(Rect band) {
    final double d = _squaredDistanceToRect(band, point);
    return d < bestDistance && d <= _squaredHitTolerance(band, minTolerance);
  }

  for (final int i in near(reachable)) {
    final Rect r = rectAt(i);
    if (r.isEmpty) continue;
    final double d = _squaredDistanceToRect(r, point);
    if (d < bestDistance && d <= _squaredHitTolerance(r, minTolerance)) {
      bestDistance = d;
      best = (index: i, rect: r);
    }
  }
  return best;
}

/// [hitParagraphGrapheme] 逐字量的叶段大小。
const int _kGraphemeHitLeaf = 8;

/// 点在字形盒外多远仍算点中这个字（平方）：半字宽，不低于 [minTolerance]，并以一个行高
/// 封顶（正常字形半宽到不了一个行高；不封顶的话，一整行的行带会把容差放大到半行宽，
/// [hitParagraphGrapheme] 就排除不掉远处的行）。
double _squaredHitTolerance(Rect r, double minTolerance) {
  final double t = math.max(math.min(r.width / 2, r.height), minTolerance);
  return t * t;
}

double _squaredDistanceToRect(Rect r, Offset point) {
  final double dx = point.dx.clamp(r.left, r.right) - point.dx;
  final double dy = point.dy.clamp(r.top, r.bottom) - point.dy;
  return dx * dx + dy * dy;
}

/// 把选区盒按视觉行合并成连续矩形带（按 y 从上到下排列）。
///
/// 双向混排（如 RTL 行内嵌 LTR 词）里 `getBoxesForSelection` 会在同一视觉行产出
/// 多个方向段盒；逐条按垂直中心容差归并，保证同一视觉行合为一条连续色带。
List<Rect> mergeParagraphBoxesByLine(List<ui.TextBox> boxes) {
  final List<Rect> runs = <Rect>[];
  for (final ui.TextBox box in boxes) {
    final Rect rect = normalizeTextBoxRect(box);
    if (rect.isEmpty) continue;
    int mergedIndex = -1;
    for (int i = 0; i < runs.length; i++) {
      final Rect existing = runs[i];
      if ((existing.center.dy - rect.center.dy).abs() <
          math.max(existing.height, rect.height) / 2) {
        mergedIndex = i;
        break;
      }
    }
    if (mergedIndex >= 0) {
      runs[mergedIndex] = runs[mergedIndex].expandToInclude(rect);
    } else {
      runs.add(rect);
    }
  }
  runs.sort((Rect a, Rect b) => a.top.compareTo(b.top));
  return runs;
}

/// 一条视觉行高亮带最终交给画布的几何：已外扩的矩形、物理圆角、物理外扩量。
typedef ParagraphHighlightShape = ({
  Rect rect,
  BorderRadius radius,
  EdgeInsets outsets,
});

/// 把各视觉行矩形解析成方向感知的圆角与外扩形状。
///
/// - 单行：行首与行尾都在本行，左右均外扩 [bleedX]、四角均收 [cornerRadius]。
/// - 多行：首行在逻辑起点侧（LTR 左 / RTL 右）外扩与收圆角；末行在逻辑终点侧
///   （LTR 右 / RTL 左）外扩与收圆角；中间行水平不外扩、方角相接。每行上下均
///   外扩 [bleedY]。
List<ParagraphHighlightShape> resolveParagraphHighlightShapes({
  required List<Rect> lineRuns,
  required TextDirection textDirection,
  required double cornerRadius,
  double bleedX = 0,
  double bleedY = 0,
  bool roundStart = true,
  bool roundEnd = true,
}) {
  final Radius radius = Radius.circular(cornerRadius);
  final List<ParagraphHighlightShape> shapes = <ParagraphHighlightShape>[];
  for (int i = 0; i < lineRuns.length; i++) {
    final bool isFirst = roundStart && i == 0;
    final bool isLast = roundEnd && i == lineRuns.length - 1;
    final EdgeInsets outsets = EdgeInsetsDirectional.fromSTEB(
      isFirst ? bleedX : 0,
      bleedY,
      isLast ? bleedX : 0,
      bleedY,
    ).resolve(textDirection);
    final BorderRadius borderRadius = BorderRadiusDirectional.horizontal(
      start: isFirst ? radius : Radius.zero,
      end: isLast ? radius : Radius.zero,
    ).resolve(textDirection);
    shapes.add((
      rect: outsets.inflateRect(lineRuns[i]),
      radius: borderRadius,
      outsets: outsets,
    ));
  }
  return shapes;
}

/// 段落底色高亮规格（查词命中 / 悬停底色共用）。
@immutable
class ShapedParagraphHighlightSpec {
  const ShapedParagraphHighlightSpec({
    required this.utf16Start,
    required this.utf16End,
    required this.color,
    required this.textDirection,
    this.cornerRadius = 4,
    this.bleedX = 0,
    this.bleedY = 0,
    this.roundStart = true,
    this.roundEnd = true,
    this.boxHeightStyle = ui.BoxHeightStyle.max,
  });

  final int utf16Start;
  final int utf16End;
  final Color color;
  final TextDirection textDirection;
  final double cornerRadius;
  final double bleedX;
  final double bleedY;
  final bool roundStart;
  final bool roundEnd;
  final ui.BoxHeightStyle boxHeightStyle;

  bool get isValid => utf16End > utf16Start;

  @override
  bool operator ==(Object other) =>
      other is ShapedParagraphHighlightSpec &&
      other.utf16Start == utf16Start &&
      other.utf16End == utf16End &&
      other.color == color &&
      other.textDirection == textDirection &&
      other.cornerRadius == cornerRadius &&
      other.bleedX == bleedX &&
      other.bleedY == bleedY &&
      other.roundStart == roundStart &&
      other.roundEnd == roundEnd &&
      other.boxHeightStyle == boxHeightStyle;

  @override
  int get hashCode => Object.hash(
    utf16Start,
    utf16End,
    color,
    textDirection,
    cornerRadius,
    bleedX,
    bleedY,
    roundStart,
    roundEnd,
    boxHeightStyle,
  );
}

/// 段落选词光标规格（视频字幕 2px 前景框环 / 字幕列表底色光标共用）。
@immutable
class ShapedParagraphCaretSpec {
  const ShapedParagraphCaretSpec({
    required this.utf16Start,
    required this.utf16End,
    required this.color,
    this.borderWidth = 2,
    this.cornerRadius = 4,
    this.filled = false,
    this.boxHeightStyle = ui.BoxHeightStyle.max,
  });

  final int utf16Start;
  final int utf16End;
  final Color color;
  final double borderWidth;
  final double cornerRadius;

  /// true = 垫在字形之下的填充底块；false = 画在字形之上的描边圆角框。
  final bool filled;
  final ui.BoxHeightStyle boxHeightStyle;

  bool get isValid => utf16End > utf16Start;

  @override
  bool operator ==(Object other) =>
      other is ShapedParagraphCaretSpec &&
      other.utf16Start == utf16Start &&
      other.utf16End == utf16End &&
      other.color == color &&
      other.borderWidth == borderWidth &&
      other.cornerRadius == cornerRadius &&
      other.filled == filled &&
      other.boxHeightStyle == boxHeightStyle;

  @override
  int get hashCode => Object.hash(
    utf16Start,
    utf16End,
    color,
    borderWidth,
    cornerRadius,
    filled,
    boxHeightStyle,
  );
}

/// 包裹整段塑形文本（及其可选的 `ImageFiltered` / `Transform`）的装饰层。
///
/// 纯布局与绘制层，与设计系统无关。不改变子树布局几何、不另建 `TextPainter`：
/// 绘制期直接向后代 [RenderParagraph] 查询 `getBoxesForSelection`，先画底色高亮与
/// 悬停态，再绘子文本，最后画前景光标环。挂在 `ImageFiltered` 之外时，高亮不被
/// 描边高斯模糊糊掉。
class ShapedParagraphDecoration extends SingleChildRenderObjectWidget {
  const ShapedParagraphDecoration({
    required super.child,
    this.highlight,
    this.hover,
    this.caret,
    super.key,
  });

  final ShapedParagraphHighlightSpec? highlight;
  final ShapedParagraphHighlightSpec? hover;
  final ShapedParagraphCaretSpec? caret;

  @override
  RenderShapedParagraphDecoration createRenderObject(BuildContext context) =>
      RenderShapedParagraphDecoration(
        highlight: highlight,
        hover: hover,
        caret: caret,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderShapedParagraphDecoration renderObject,
  ) {
    renderObject
      ..highlight = highlight
      ..hover = hover
      ..caret = caret;
  }
}

/// [ShapedParagraphDecoration] 的渲染对象（公开仅便于测试精确断言绘制几何）。
class RenderShapedParagraphDecoration extends RenderProxyBox {
  RenderShapedParagraphDecoration({
    ShapedParagraphHighlightSpec? highlight,
    ShapedParagraphHighlightSpec? hover,
    ShapedParagraphCaretSpec? caret,
  }) : _highlight = highlight,
       _hover = hover,
       _caret = caret;

  ShapedParagraphHighlightSpec? _highlight;
  ShapedParagraphHighlightSpec? get highlight => _highlight;
  set highlight(ShapedParagraphHighlightSpec? value) {
    if (_highlight == value) return;
    _highlight = value;
    markNeedsPaint();
  }

  ShapedParagraphHighlightSpec? _hover;
  ShapedParagraphHighlightSpec? get hover => _hover;
  set hover(ShapedParagraphHighlightSpec? value) {
    if (_hover == value) return;
    _hover = value;
    markNeedsPaint();
  }

  ShapedParagraphCaretSpec? _caret;
  ShapedParagraphCaretSpec? get caret => _caret;
  set caret(ShapedParagraphCaretSpec? value) {
    if (_caret == value) return;
    _caret = value;
    markNeedsPaint();
  }

  /// 解析给定高亮规格在自身局部坐标系下的绘制形状（绘制与测试同源）。
  List<ParagraphHighlightShape> resolveHighlightShapes(
    ShapedParagraphHighlightSpec? spec,
  ) {
    if (spec == null || !spec.isValid) return const <ParagraphHighlightShape>[];
    final RenderParagraph? rp = findDescendantRenderParagraph(child);
    if (rp == null || !rp.attached || !rp.hasSize) {
      return const <ParagraphHighlightShape>[];
    }
    final List<ui.TextBox> boxes = _selectionBoxesWithClusterFallback(
      rp,
      spec.utf16Start,
      spec.utf16End,
      boxHeightStyle: spec.boxHeightStyle,
    );
    if (boxes.isEmpty) return const <ParagraphHighlightShape>[];
    final Matrix4 toSelf = rp.getTransformTo(this);
    final List<Rect> lineRuns = <Rect>[
      for (final Rect run in mergeParagraphBoxesByLine(boxes))
        MatrixUtils.transformRect(toSelf, run),
    ];
    return resolveParagraphHighlightShapes(
      lineRuns: lineRuns,
      textDirection: spec.textDirection,
      cornerRadius: spec.cornerRadius,
      bleedX: spec.bleedX,
      bleedY: spec.bleedY,
      roundStart: spec.roundStart,
      roundEnd: spec.roundEnd,
    );
  }

  /// 解析当前光标规格在自身局部坐标系下的矩形（绘制与测试同源）。
  Rect? resolveCaretRect() {
    final ShapedParagraphCaretSpec? spec = _caret;
    if (spec == null || !spec.isValid) return null;
    final RenderParagraph? rp = findDescendantRenderParagraph(child);
    if (rp == null || !rp.attached || !rp.hasSize) return null;
    final Rect local = paragraphRangeLocalRect(
      rp,
      spec.utf16Start,
      spec.utf16End,
      boxHeightStyle: spec.boxHeightStyle,
    );
    if (local.isEmpty) return null;
    return MatrixUtils.transformRect(rp.getTransformTo(this), local);
  }

  void _paintHighlight(
    Canvas canvas,
    Offset offset,
    ShapedParagraphHighlightSpec? spec,
  ) {
    if (spec == null || !spec.isValid) return;
    final List<ParagraphHighlightShape> shapes = resolveHighlightShapes(spec);
    if (shapes.isEmpty) return;
    final Paint paint = Paint()..color = spec.color;
    for (final ParagraphHighlightShape shape in shapes) {
      canvas.drawRRect(shape.radius.toRRect(shape.rect.shift(offset)), paint);
    }
  }

  void _paintCaret(
    Canvas canvas,
    Offset offset,
    ShapedParagraphCaretSpec spec,
  ) {
    final Rect? local = resolveCaretRect();
    if (local == null) return;
    final Rect target = local.shift(offset);
    final Radius radius = Radius.circular(spec.cornerRadius);
    if (spec.filled) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(target, radius),
        Paint()..color = spec.color,
      );
      return;
    }
    final double inset = spec.borderWidth / 2;
    final Rect stroked =
        target.width > spec.borderWidth && target.height > spec.borderWidth
        ? target.deflate(inset)
        : target;
    canvas.drawRRect(
      RRect.fromRectAndRadius(stroked, radius),
      Paint()
        ..color = spec.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = spec.borderWidth,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    _paintHighlight(context.canvas, offset, _hover);
    _paintHighlight(context.canvas, offset, _highlight);
    final ShapedParagraphCaretSpec? caretSpec = _caret;
    if (caretSpec != null && caretSpec.isValid && caretSpec.filled) {
      _paintCaret(context.canvas, offset, caretSpec);
    }
    super.paint(context, offset);
    if (caretSpec != null && caretSpec.isValid && !caretSpec.filled) {
      _paintCaret(context.canvas, offset, caretSpec);
    }
  }
}
