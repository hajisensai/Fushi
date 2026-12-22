import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_fit_title.dart';
import 'package:material_ui/material_ui.dart';

/// 装盒大字（[fushiFitTitleFontSize]）的换行规则：拉丁单词不在词中间断开，中日文
/// 照常逐字换行，单词在最小字号下仍放不进盒宽时才退回词内换行。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('fit()：拉丁单词不拆开、中日文照常逐字换行', () {
    const TextStyle style = TextStyle(fontWeight: FontWeight.w900, height: .92);

    TextPainter layout(String text, double size, double width) => TextPainter(
      text: TextSpan(
        text: text,
        style: style.copyWith(fontSize: size, letterSpacing: -0.04 * size),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: width);

    test('「SUPERSTAR - EP」：最长的词整个放进一行，顶上留 0.1em', () {
      // 用户截图里的海报大字盒（420×204 块：封面右侧约 175 宽）。
      const Size box = Size(175, 136);
      const String text = 'SUPERSTAR - EP';
      final double size = fushiFitTitleFontSize(
        text: text,
        style: style,
        box: box,
        minSize: 10,
        maxSize: 61,
        direction: TextDirection.ltr,
      )!;
      final TextPainter p = layout(text, size, box.width);
      expect(p.minIntrinsicWidth, lessThanOrEqualTo(box.width + 0.5));
      // 首行恰好以整个「SUPERSTAR」结束，不在词中间断开。
      final TextRange firstLine = p.getLineBoundary(
        const TextPosition(offset: 0),
      );
      expect(
        text.substring(firstLine.start, firstLine.end).trim(),
        startsWith('SUPERSTAR'),
      );
      expect(
        p.height + size * kFushiFitTitleTopPad,
        lessThanOrEqualTo(box.height),
      );
      p.dispose();
    });

    test('中日文没有词边界，照常逐字换行（不被压成一行小字）', () {
      const Size box = Size(175, 136);
      const String text = '十一月的萧邦';
      final double size = fushiFitTitleFontSize(
        text: text,
        style: style,
        box: box,
        minSize: 10,
        maxSize: 61,
        direction: TextDirection.ltr,
      )!;
      // 一行排下 6 个字最多 175 / 6 ≈ 29；逐字换行能拿到更大的字号。
      expect(size, greaterThan(box.width / text.length + 5));
    });

    test('单词在最小字号（10 px）下仍放不进盒宽时才词内换行，照样完整显示', () {
      const Size box = Size(60, 200);
      const String text = 'Supercalifragilisticexpialidocious';
      final double? size = fushiFitTitleFontSize(
        text: text,
        style: style,
        box: box,
        minSize: 10,
        maxSize: 60,
        direction: TextDirection.ltr,
      );
      expect(size, isNotNull);
      final TextPainter p = layout(text, size!, box.width);
      expect(p.height, lessThanOrEqualTo(box.height));
      p.dispose();
    });
  });
}
