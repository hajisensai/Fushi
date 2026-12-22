import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_fit_title.dart';
import 'package:fushi/src/utils/components/fushi_generated_cover.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart'
    show ShelfCoverPlaceholder;
import 'package:material_ui/material_ui.dart';

// 设计稿 G2 / V1 / M2 对色块组件本身的约束：
// - G2：大字水印装在盒子里、整段完整显示，只给带封面的块；
// - V1：背景剧照按原比例靠右铺，悬停只放大不横移；
// - M2：无封面按标题生成封面。
void main() {
  const ValueKey<String> blockKey = ValueKey<String>('block');

  Future<void> pumpBlock(
    WidgetTester tester,
    FushiCoverBlock block, {
    Size size = const Size(480, 220),
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              key: blockKey,
              width: size.width,
              height: size.height,
              child: block,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> hover(WidgetTester tester) async {
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byKey(blockKey)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
  }

  Finder fitPaint(String text) => find.byWidgetPredicate(
    (Widget w) =>
        w is CustomPaint &&
        w.painter is FushiFitTitlePainter &&
        (w.painter! as FushiFitTitlePainter).text == text,
  );

  group('G2 装盒大字', () {
    test('取盒子放得下的最大字号；最小字号都放不下返回 null', () {
      const TextStyle style = TextStyle(
        fontWeight: FontWeight.w900,
        height: 0.92,
      );
      const Size box = Size(300, 120);
      final double? size = fushiFitTitleFontSize(
        text: 'Watermark title here',
        style: style,
        box: box,
        minSize: 10,
        maxSize: 200,
        direction: TextDirection.ltr,
      );
      expect(size, isNotNull);
      TextPainter layout(
        double s, {
        String text = 'Watermark title here',
        double? width,
      }) => TextPainter(
        text: TextSpan(
          text: text,
          style: style.copyWith(fontSize: s, letterSpacing: -0.04 * s),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: width ?? box.width);
      final TextPainter fit = layout(size!);
      // 原型 `span { padding-top: .1em }`：总高 + 0.1 × 字号不超过盒高。
      expect(
        fit.height + size * kFushiFitTitleTopPad,
        lessThanOrEqualTo(box.height),
      );
      // 词不拆开：最长的词整个放得进盒宽。
      expect(fit.minIntrinsicWidth, lessThanOrEqualTo(box.width + 0.5));
      // 再大一档就放不下（取的是最大值）：要么超高，要么得把词拆开。
      final TextPainter bigger = layout(size * 1.05);
      expect(
        bigger.height + size * 1.05 * kFushiFitTitleTopPad > box.height ||
            bigger.minIntrinsicWidth > box.width + 0.5,
        isTrue,
      );
      fit.dispose();
      bigger.dispose();

      // 最小字号下单词都放不进盒宽时退回词内换行，仍完整显示（不是不画）。
      const String longWord = 'Supercalifragilisticexpialidocious';
      const Size narrow = Size(120, 200);
      final double? broken = fushiFitTitleFontSize(
        text: longWord,
        style: style,
        box: narrow,
        minSize: 10,
        maxSize: 100,
        direction: TextDirection.ltr,
      );
      expect(broken, isNotNull);
      final TextPainter brokenLayout = layout(
        broken!,
        text: longWord,
        width: narrow.width,
      );
      expect(brokenLayout.height, lessThanOrEqualTo(narrow.height));
      brokenLayout.dispose();

      expect(
        fushiFitTitleFontSize(
          text: 'A very long title that cannot fit in a tiny box at all',
          style: style,
          box: const Size(40, 12),
          minSize: 10,
          maxSize: 100,
          direction: TextDirection.ltr,
        ),
        isNull,
      );
    });

    testWidgets('水印整段画在盒子里（不出血、不裁成半个字），语义只读一遍标题', (WidgetTester tester) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      const String title = 'K-ON!! ORIGINAL SOUND TRACK';
      await pumpBlock(
        tester,
        const FushiCoverBlock(
          title: title,
          art: FushiCoverBlockArt.square,
          cover: ColoredBox(color: Colors.teal),
        ),
      );
      expect(fitPaint(title), findsOneWidget);
      final Rect canvas = tester.getRect(fitPaint(title));
      final FushiFitTitlePainter painter =
          tester.widget<CustomPaint>(fitPaint(title)).painter!
              as FushiFitTitlePainter;
      final Rect text = painter.titleRect(canvas.size).shift(canvas.topLeft);
      final Rect block = tester.getRect(find.byKey(blockKey));
      expect(canvas.left, greaterThanOrEqualTo(block.left));
      expect(text.left, greaterThanOrEqualTo(canvas.left - 0.5));
      expect(text.right, lessThanOrEqualTo(canvas.right + 0.5));
      expect(text.bottom, lessThanOrEqualTo(canvas.bottom + 0.5));
      expect(find.bySemanticsLabel(title), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('没封面（生成封面）时不画水印', (WidgetTester tester) async {
      await pumpBlock(
        tester,
        const FushiCoverBlock(
          title: 'No cover',
          art: FushiCoverBlockArt.square,
          cover: null,
        ),
      );
      expect(fitPaint('No cover'), findsNothing);
    });
  });

  group('M2 生成封面', () {
    test('取 1–2 个字形：拉丁取同一词前两个，其余取首个，跳过开头括号', () {
      expect(fushiGeneratedCoverInitials('SAKURA♪SONG 02'), 'SA');
      expect(fushiGeneratedCoverInitials('「超かぐや姫！」特典CD'), '超');
      expect(fushiGeneratedCoverInitials('blast!'), 'BL');
      expect(fushiGeneratedCoverInitials('K-ON!!'), 'K');
      expect(fushiGeneratedCoverInitials('  [  ] '), '');
    });

    test('色相由标题定：同标题恒同、不同标题分得开', () {
      expect(
        fushiGeneratedCoverHue('Here, the world!'),
        fushiGeneratedCoverHue('Here, the world!'),
      );
      final Set<double> hues = <double>{
        for (final String t in <String>['A', 'B', 'C', 'Blast!', 'Re:結束バンド'])
          fushiGeneratedCoverHue(t),
      };
      expect(hues.length, greaterThan(3));
    });

    testWidgets('没有封面时画生成封面，不画图标占位', (WidgetTester tester) async {
      await pumpBlock(
        tester,
        const FushiCoverBlock(
          title: 'SAKURA♪SONG 02',
          art: FushiCoverBlockArt.square,
          cover: null,
        ),
      );
      expect(find.byType(FushiGeneratedCover), findsOneWidget);
      expect(find.byType(ShelfCoverPlaceholder), findsNothing);
      // 标题文字仍只有色块文字区那一份（封面大字是画出来的）。
      expect(find.text('SAKURA♪SONG 02'), findsOneWidget);
    });
  });

  group('V1 背景剧照', () {
    const ValueKey<String> backdropKey = ValueKey<String>('backdrop');

    testWidgets('槽宽 = 块高 × 宽高比，靠右；悬停只放大、右缘不内收', (WidgetTester tester) async {
      const Size size = Size(480, 220);
      await pumpBlock(
        tester,
        const FushiCoverBlock(
          title: 'Backdrop',
          art: FushiCoverBlockArt.portrait,
          backdrop: ColoredBox(key: backdropKey, color: Colors.indigo),
          backdropAspectRatio: 16 / 9,
          cover: ColoredBox(color: Colors.teal),
        ),
        size: size,
      );
      final Rect block = tester.getRect(find.byKey(blockKey));
      final Rect rest = tester.getRect(find.byKey(backdropKey));
      expect(rest.width, moreOrLessEquals(size.height * 16 / 9));
      expect(rest.height, moreOrLessEquals(size.height));
      expect(rest.right, moreOrLessEquals(block.right));

      await hover(tester);
      final Rect hovered = tester.getRect(find.byKey(backdropKey));
      expect(hovered.right, moreOrLessEquals(block.right, epsilon: 0.5));
      expect(hovered.width, greaterThan(rest.width));
    });

    testWidgets('不给比例且取不到图源时按 16:9', (WidgetTester tester) async {
      await pumpBlock(
        tester,
        const FushiCoverBlock(
          title: 'Landscape',
          art: FushiCoverBlockArt.landscape,
          cover: ColoredBox(key: backdropKey, color: Colors.indigo),
        ),
        size: const Size(600, 204),
      );
      expect(
        tester.getSize(find.byKey(backdropKey)).width,
        moreOrLessEquals(204 * 16 / 9),
      );
    });
  });
}
