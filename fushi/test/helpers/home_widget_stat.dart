import 'package:flutter/rendering.dart' show MatrixUtils, RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/home_widget_rows.dart';
import 'package:material_ui/material_ui.dart';

/// 一行被省略、横向裁切、或缩放后落到卡片外，find.text 都还能找到。
void expectWholeStat(WidgetTester tester, Finder cell, Finder card) {
  final HomeWidgetStat stat = tester.widget<HomeWidgetStat>(cell);
  for (final String s in <String>[stat.value, stat.label]) {
    final Finder text = find.descendant(of: cell, matching: find.text(s));
    expect(text, findsOneWidget);
    final RenderParagraph p = tester.renderObject<RenderParagraph>(text);
    expect(p.didExceedMaxLines, isFalse, reason: s);
    expect(
      p.size.width,
      greaterThanOrEqualTo(p.getMaxIntrinsicWidth(double.infinity) - 0.5),
      reason: s,
    );
    final Rect painted = MatrixUtils.transformRect(
      p.getTransformTo(null),
      Offset.zero & p.size,
    );
    expect(painted.isEmpty, isFalse, reason: s);
    for (final Finder boundary in <Finder>[cell, card]) {
      final Rect bounds = tester.getRect(boundary).inflate(0.5);
      expect(
        bounds.contains(painted.topLeft) &&
            bounds.contains(painted.bottomRight),
        isTrue,
        reason: '$s $painted outside $bounds',
      );
    }
  }
}
