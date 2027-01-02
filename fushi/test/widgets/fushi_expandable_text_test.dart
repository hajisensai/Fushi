import 'package:flutter/rendering.dart' show RenderEditable;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_expandable_text.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final String long = List<String>.filled(30, '長い説明文です').join();
  const Key textKey = ValueKey<String>('body');
  const Key toggleKey = ValueKey<String>('toggle');

  Widget host(
    String text, {
    bool selectable = false,
    TextDirection direction = TextDirection.ltr,
    int minHiddenLines = 1,
    double width = 300,
  }) => TranslationProvider(
    child: MaterialApp(
      home: Directionality(
        textDirection: direction,
        child: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: width,
              child: FushiExpandableText(
                text,
                style: const TextStyle(fontSize: 14, height: 1.5),
                selectable: selectable,
                minHiddenLines: minHiddenLines,
                textKey: textKey,
                toggleKey: toggleKey,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  double height(WidgetTester tester) =>
      tester.getSize(find.byType(FushiExpandableText)).height;

  testWidgets('不超行时没有按钮', (WidgetTester tester) async {
    await tester.pumpWidget(host('短い'));
    expect(find.byKey(toggleKey), findsNothing);
    expect(find.text(t.collection_expand), findsNothing);
  });

  testWidgets('藏不住几行的不折叠', (WidgetTester tester) async {
    final String four = List<String>.filled(4, '行').join('\n');
    await tester.pumpWidget(host(four, minHiddenLines: 2));
    expect(find.byKey(toggleKey), findsNothing);
    await tester.pumpWidget(host(four));
    expect(find.byKey(toggleKey), findsOneWidget);
  });

  for (final TextDirection direction in TextDirection.values) {
    testWidgets('「展开」在末行里，展开时已有文字不动（${direction.name}）', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(host(long, direction: direction));
      expect(height(tester), closeTo(63, 1.5));
      final Rect box = tester.getRect(find.byType(FushiExpandableText));
      final Rect label = tester.getRect(find.text(t.collection_expand));
      expect(box.inflate(0.5).contains(label.topLeft), isTrue);
      expect(box.inflate(0.5).contains(label.bottomRight), isTrue);
      final Offset at = tester.getTopLeft(find.byKey(textKey));
      final Size laidOut = tester.getSize(find.byKey(textKey));

      await tester.tap(find.byKey(toggleKey));
      double last = height(tester);
      for (int i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.getTopLeft(find.byKey(textKey)), at);
        expect(tester.getSize(find.byKey(textKey)), laidOut);
        expect(height(tester), greaterThanOrEqualTo(last - 0.01));
        last = height(tester);
      }
      expect(last, greaterThanOrEqualTo(laidOut.height));
      expect(find.text(t.collection_collapse), findsOneWidget);
      expect(find.text(t.collection_expand), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('整段可点；可选文字只有按钮可点', (WidgetTester tester) async {
    await tester.pumpWidget(host(long));
    final double folded = height(tester);
    await tester.tapAt(
      tester.getTopLeft(find.byType(FushiExpandableText)) +
          const Offset(20, 10),
    );
    await tester.pumpAndSettle();
    expect(height(tester), greaterThan(folded));

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(host(long, selectable: true));
    await tester.tapAt(
      tester.getTopLeft(find.byType(FushiExpandableText)) +
          const Offset(20, 10),
    );
    await tester.pumpAndSettle();
    expect(height(tester), folded);
    await tester.tap(find.byKey(toggleKey));
    await tester.pumpAndSettle();
    expect(height(tester), greaterThan(folded));
  });

  // 可选文字按「宽 − 光标位」折行，量位置时也得这么折；差一个字「收起」就压在字上。
  testWidgets('可选文字：任何宽度下「收起」都不压住末行文字', (WidgetTester tester) async {
    for (double width = 280; width < 310; width++) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(host(long, selectable: true, width: width));
      await tester.tap(find.byKey(toggleKey));
      await tester.pumpAndSettle();
      final RenderEditable editable = tester
          .state<EditableTextState>(find.byType(EditableText))
          .renderEditable;
      final Rect label = tester.getRect(find.text(t.collection_collapse));
      for (final TextBox box in editable.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: 1 << 20),
      )) {
        final Rect line = box.toRect().shift(
          editable.localToGlobal(Offset.zero),
        );
        final Rect hit = line.intersect(label);
        expect(
          // 上下相邻两行的字形框本来就略有重叠，过半才是同一行。
          hit.width > 0.5 && hit.height > label.height / 2,
          isFalse,
          reason: '宽 $width：$label 压住了 $line',
        );
      }
      expect(
        height(tester),
        greaterThanOrEqualTo(editable.size.height - 0.5),
        reason: '宽 $width：末行被裁',
      );
    }
  });

  testWidgets('键盘可展开收起，焦点留在原处；读屏报展开状态', (WidgetTester tester) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    await tester.pumpWidget(host(long));
    final double folded = height(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(height(tester), greaterThan(folded));
    expect(
      tester.getSemantics(find.bySemanticsLabel(t.collection_collapse)),
      isSemantics(isButton: true, isExpanded: true, hasTapAction: true),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(height(tester), folded);
    semantics.dispose();
  });
}
