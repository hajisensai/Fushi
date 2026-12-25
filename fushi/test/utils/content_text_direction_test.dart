import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/content_text_direction.dart';

/// BUG-6191 / BUG-6504：内容方向的唯一判定（UAX#9 段落方向：第一个强方向字符）。
void main() {
  group('contentTextDirection', () {
    test('第一个强方向字符决定方向', () {
      expect(contentTextDirection('Hello world'), TextDirection.ltr);
      expect(contentTextDirection('夜空ノムコウ'), TextDirection.ltr);
      expect(contentTextDirection('שלום עולם'), TextDirection.rtl);
      expect(contentTextDirection('مرحبا بالعالم'), TextDirection.rtl);
      expect(
        contentTextDirection('و تو رو مسئول همه کارا قرار داد'),
        TextDirection.rtl,
      );
      expect(contentTextDirection('Hello שלום'), TextDirection.ltr);
      expect(contentTextDirection('שלום hello'), TextDirection.rtl);
    });

    test('数字、标点、空白是弱 / 中性字符，跳过', () {
      expect(contentTextDirection('12 مرحبا'), TextDirection.rtl);
      expect(contentTextDirection('「…」 (3) abc'), TextDirection.ltr);
      // 阿拉伯-印度数字（U+0660 起）落在 RTL 码位区，但不是字母，不定方向。
      expect(contentTextDirection('٣ abc'), TextDirection.ltr);
      expect(contentTextDirection('، שלום'), TextDirection.rtl);
      expect(contentTextDirection('(سلام)'), TextDirection.rtl);
    });

    test('没有强方向字符时取 fallback', () {
      expect(contentTextDirection(''), TextDirection.ltr);
      expect(contentTextDirection('... 123'), TextDirection.ltr);
      expect(
        contentTextDirection('... 123', fallback: TextDirection.rtl),
        TextDirection.rtl,
      );
    });

    test('表现形式区与增补平面的 RTL 文字', () {
      // U+FB2A HEBREW LETTER SHIN WITH SHIN DOT、U+FE8D ARABIC LETTER ALEF ISOLATED。
      expect(contentTextDirection('\uFB2A'), TextDirection.rtl);
      expect(contentTextDirection('\uFE8D'), TextDirection.rtl);
      // U+1E900 ADLAM CAPITAL LETTER ALIF、U+10D00 HANIFI ROHINGYA LETTER A。
      expect(
        contentTextDirection(String.fromCharCode(0x1E900)),
        TextDirection.rtl,
      );
      expect(
        contentTextDirection(String.fromCharCode(0x10D00)),
        TextDirection.rtl,
      );
      // 增补平面的 LTR 字母（U+20000 CJK 扩展 B）。
      expect(
        contentTextDirection(String.fromCharCode(0x20000)),
        TextDirection.ltr,
      );
    });

    test('isRtlContent 与 contentTextDirection 同口径', () {
      expect(isRtlContent('שלום'), isTrue);
      expect(isRtlContent('مسئول'), isTrue);
      expect(isRtlContent('Hello مرحبا'), isFalse);
      expect(isRtlContent('...'), isFalse);
    });
  });

  testWidgets('ContentDirectionality 让子树按内容方向排，不继承界面方向', (
    WidgetTester tester,
  ) async {
    Future<TextDirection> directionOf(String text, TextDirection ui) async {
      late TextDirection seen;
      await tester.pumpWidget(
        Directionality(
          textDirection: ui,
          child: ContentDirectionality(
            text: text,
            child: Builder(
              builder: (BuildContext context) {
                seen = Directionality.of(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      return seen;
    }

    for (final TextDirection ui in TextDirection.values) {
      expect(await directionOf('Hello', ui), TextDirection.ltr);
      expect(await directionOf('日本語', ui), TextDirection.ltr);
      expect(await directionOf('שלום', ui), TextDirection.rtl);
      expect(
        await directionOf('و تو رو مسئول همه کارا قرار داد', ui),
        TextDirection.rtl,
      );
    }
  });
}
