import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/shaped_lookup_text.dart';
import 'package:material_ui/material_ui.dart';

/// 整段塑形可查词文本测试辅助（BUG-6391）：按真实 [RenderParagraph] 的
/// `getBoxesForSelection` 读取任意字素簇的屏幕矩形、视觉行拆行与对应 `TextSpan` 样式。

/// 在 [within]（缺省整棵树）下收集全部 [RenderParagraph]，可选按 [predicate] 过滤。
List<RenderParagraph> findRenderParagraphs(
  WidgetTester tester, {
  Finder? within,
  bool Function(RenderParagraph paragraph)? predicate,
}) {
  final Finder base = within == null
      ? find.byType(RichText)
      : find.descendant(of: within, matching: find.byType(RichText));
  final List<RenderParagraph> out = <RenderParagraph>[];
  for (final Element e in base.evaluate()) {
    final RenderObject? ro = e.renderObject;
    if (ro is! RenderParagraph || !ro.attached || !ro.hasSize) continue;
    if (predicate != null && !predicate(ro)) continue;
    out.add(ro);
  }
  return out;
}

/// 在 [within] 下的填充层（非 stroke）段落里定位第 [occurrence] 个 [grapheme] 的全局矩形。
///
/// 当有两遍绘制（描边遍 + 填充遍）时默认跳过描边遍（`foreground?.style == stroke`），
/// 使两遍叠画不把同一字数两遍。
Rect shapedGraphemeRect(
  WidgetTester tester,
  String grapheme, {
  Finder? within,
  int occurrence = 0,
  bool strokePass = false,
}) {
  int seen = 0;
  for (final RenderParagraph rp in findRenderParagraphs(
    tester,
    within: within,
  )) {
    final bool isStroke = _isStrokeSpan(rp.text);
    if (isStroke != strokePass) continue;
    final String plain = rp.text.toPlainText(includeSemanticsLabels: false);
    final List<String> chars = plain.characters.toList(growable: false);
    final List<GraphemeUtf16Range> ranges = graphemeUtf16Ranges(plain);
    for (int i = 0; i < chars.length; i++) {
      if (chars[i] != grapheme) continue;
      if (seen == occurrence) {
        return paragraphRangeGlobalRect(rp, ranges[i].start, ranges[i].end);
      }
      seen++;
    }
  }
  fail(
    'Grapheme "$grapheme" (occurrence $occurrence, strokePass=$strokePass) '
    'not found in any RenderParagraph',
  );
}

/// [shapedGraphemeRect] 的中心点，供 `tester.tapAt` / `gesture.moveTo` 使用。
Offset shapedGraphemeCenter(
  WidgetTester tester,
  String grapheme, {
  Finder? within,
  int occurrence = 0,
}) => shapedGraphemeRect(
  tester,
  grapheme,
  within: within,
  occurrence: occurrence,
).center;

/// [within] 下第一个折了行的段落里，末行最后一个字右侧、仍在文字框内的空白点。
Offset shapedRowTrailingBlank(WidgetTester tester, {required Finder within}) {
  for (final RenderParagraph rp in findRenderParagraphs(
    tester,
    within: within,
  )) {
    final String plain = rp.text.toPlainText(includeSemanticsLabels: false);
    if (plain.isEmpty) continue;
    final GraphemeUtf16Range last = graphemeUtf16Ranges(plain).last;
    final Rect r = paragraphRangeLocalRect(rp, last.start, last.end);
    if (r.top < 1 || rp.size.width - r.right < r.width * 2) continue;
    return rp.localToGlobal(
      Offset((r.right + r.width + rp.size.width) / 2, r.center.dy),
    );
  }
  fail('No wrapped paragraph with trailing blank space');
}

/// 在 [within] 下的 [RenderParagraph] 里按视觉位置重建可视行（按 dy 分行、行内按 dx 排）。
List<String> shapedVisualLines(WidgetTester tester, {Finder? within}) {
  final List<({double dy, double dx, int order, String ch})> glyphs =
      <({double dy, double dx, int order, String ch})>[];
  int order = 0;
  for (final RenderParagraph rp in findRenderParagraphs(
    tester,
    within: within,
  )) {
    if (_isStrokeSpan(rp.text)) continue;
    final String plain = rp.text.toPlainText(includeSemanticsLabels: false);
    final List<String> chars = plain.characters.toList(growable: false);
    final List<GraphemeUtf16Range> ranges = graphemeUtf16Ranges(plain);
    for (int i = 0; i < chars.length; i++) {
      if (chars[i] == '\uFFFC') continue;
      // 用 BoxHeightStyle.max 取统一行高行顶：高棉 / 老挝 / 缅甸等带上标元音的字素簇
      // 与同行的无标辅音共享同一 dy，不会被误判到不同行。
      final Rect r = paragraphRangeGlobalRect(
        rp,
        ranges[i].start,
        ranges[i].end,
        boxHeightStyle: ui.BoxHeightStyle.max,
      );
      if (r.isEmpty) continue;
      glyphs.add((dy: r.top, dx: r.left, order: order++, ch: chars[i]));
    }
  }
  glyphs.sort((
    ({double dy, double dx, int order, String ch}) a,
    ({double dy, double dx, int order, String ch}) b,
  ) {
    final int byY = (a.dy - b.dy).abs() <= 1.0 ? 0 : a.dy.compareTo(b.dy);
    if (byY != 0) return byY;
    final int byX = (a.dx - b.dx).abs() <= 0.1 ? 0 : a.dx.compareTo(b.dx);
    return byX != 0 ? byX : a.order.compareTo(b.order);
  });
  final List<String> lines = <String>[];
  double? lineY;
  StringBuffer buf = StringBuffer();
  for (final ({double dy, double dx, int order, String ch}) g in glyphs) {
    if (lineY == null || (g.dy - lineY).abs() > 1.0) {
      if (buf.isNotEmpty) lines.add(buf.toString());
      buf = StringBuffer();
      lineY = g.dy;
    }
    buf.write(g.ch);
  }
  if (buf.isNotEmpty) lines.add(buf.toString());
  return lines;
}

/// 通过真实拖动手势滚动 [viewport]，直到 [grapheme] 的字素簇中心落进视口内。
Future<void> scrollShapedGraphemeIntoViewport(
  WidgetTester tester, {
  required Finder viewport,
  required String grapheme,
  double step = 250,
  int maxDrags = 40,
}) async {
  for (int i = 0; i < maxDrags; i++) {
    final Rect vpRect = tester.getRect(viewport);
    final Rect glyphRect = shapedGraphemeRect(
      tester,
      grapheme,
      within: viewport,
    );
    if (vpRect.contains(glyphRect.center)) return;
    final double dy = glyphRect.center.dy > vpRect.bottom ? -step : step;
    await tester.drag(viewport, Offset(0, dy));
    await tester.pump();
  }
  fail(
    'Grapheme "$grapheme" did not scroll into viewport after $maxDrags drags',
  );
}

/// 查找包含第 [occurrence] 个 [grapheme] 的 [RichText] [Element]（可区分描边遍 / 填充遍）。
Element? findShapedRichTextElement(
  WidgetTester tester,
  String grapheme, {
  Finder? within,
  bool strokePass = false,
  int occurrence = 0,
}) {
  final Finder base = within == null
      ? find.byType(RichText)
      : find.descendant(of: within, matching: find.byType(RichText));
  int seen = 0;
  for (final Element e in base.evaluate()) {
    final RenderObject? ro = e.renderObject;
    if (ro is! RenderParagraph || !ro.attached || !ro.hasSize) continue;
    if (_isStrokeSpan(ro.text) != strokePass) continue;
    final String plain = ro.text.toPlainText(includeSemanticsLabels: false);
    for (final String ch in plain.characters) {
      if (ch != grapheme) continue;
      if (seen == occurrence) return e;
      seen++;
    }
  }
  return null;
}

/// 统计 [within] 下包含 [grapheme] 的渲染遍数（0 = 不在屏，1 = 仅填充，2 = 描边+填充）。
int shapedGraphemePassCount(
  WidgetTester tester,
  String grapheme, {
  Finder? within,
}) {
  int count = 0;
  for (final RenderParagraph rp in findRenderParagraphs(
    tester,
    within: within,
  )) {
    final String plain = rp.text.toPlainText(includeSemanticsLabels: false);
    if (plain.characters.contains(grapheme)) count++;
  }
  return count;
}

/// 查找覆盖 [grapheme] 的有效 [TextStyle]（合并了祖先 `TextSpan.style`）。
TextStyle shapedGraphemeStyle(
  WidgetTester tester,
  String grapheme, {
  Finder? within,
  bool strokePass = false,
  int occurrence = 0,
}) {
  final TextStyle? found = maybeShapedGraphemeStyle(
    tester,
    grapheme,
    within: within,
    strokePass: strokePass,
    occurrence: occurrence,
  );
  if (found != null) return found;
  fail(
    'Style for grapheme "$grapheme" (occurrence $occurrence, '
    'strokePass=$strokePass) not found',
  );
}

/// 同 [shapedGraphemeStyle]，未找到时返回 null（便于断言无描边遍）。
TextStyle? maybeShapedGraphemeStyle(
  WidgetTester tester,
  String grapheme, {
  Finder? within,
  bool strokePass = false,
  int occurrence = 0,
}) {
  int seen = 0;
  for (final RenderParagraph rp in findRenderParagraphs(
    tester,
    within: within,
  )) {
    final bool isStroke = _isStrokeSpan(rp.text);
    if (isStroke != strokePass) continue;
    TextStyle? found;
    void walk(InlineSpan span, TextStyle? inherited) {
      if (found != null) return;
      if (span is TextSpan) {
        final TextStyle? merged = inherited == null
            ? span.style
            : inherited.merge(span.style);
        final String? t = span.text;
        if (t != null && t.isNotEmpty) {
          for (final String ch in t.characters) {
            if (ch == grapheme) {
              if (seen == occurrence) {
                found = merged ?? const TextStyle();
                return;
              }
              seen++;
            }
          }
        }
        final List<InlineSpan>? children = span.children;
        if (children != null) {
          for (final InlineSpan child in children) {
            walk(child, merged);
            if (found != null) return;
          }
        }
      }
    }

    walk(rp.text, null);
    if (found != null) return found;
  }
  return null;
}

bool _isStrokeSpan(InlineSpan span) {
  bool hasStroke = false;
  void walk(InlineSpan s) {
    if (hasStroke) return;
    if (s is TextSpan) {
      if (s.style?.foreground?.style == PaintingStyle.stroke) {
        hasStroke = true;
        return;
      }
      final List<InlineSpan>? children = s.children;
      if (children != null) {
        for (final InlineSpan child in children) {
          walk(child);
        }
      }
    }
  }

  walk(span);
  return hasStroke;
}
