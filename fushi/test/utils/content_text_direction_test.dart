import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/content_text_direction.dart';

/// BUG-6163：内容方向的唯一判定（UAX#9 段落方向：第一个强方向字符）。
void main() {
  group('contentTextDirection', () {
    test('第一个强方向字符决定方向', () {
      expect(contentTextDirection('Hello world'), TextDirection.ltr);
      expect(contentTextDirection('夜空ノムコウ'), TextDirection.ltr);
      expect(contentTextDirection('שלום עולם'), TextDirection.rtl);
      expect(contentTextDirection('مرحبا بالعالم'), TextDirection.rtl);
      expect(contentTextDirection('Hello שלום'), TextDirection.ltr);
      expect(contentTextDirection('שלום hello'), TextDirection.rtl);
    });

    test('数字、标点、空白是弱 / 中性字符，跳过', () {
      expect(contentTextDirection('12 مرحبا'), TextDirection.rtl);
      expect(contentTextDirection('「…」 (3) abc'), TextDirection.ltr);
      // 阿拉伯-印度数字（U+0660 起）落在 RTL 码位区，但不是字母，不定方向。
      expect(contentTextDirection('٣ abc'), TextDirection.ltr);
      expect(contentTextDirection('، שלום'), TextDirection.rtl);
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
      expect(isRtlContent('Hello مرحبا'), isFalse);
      expect(isRtlContent('...'), isFalse);
    });
  });

  group('contentDirectionRuns', () {
    List<String> describe(List<String> units, TextDirection base) => <String>[
      for (final ContentDirectionRun run in contentDirectionRuns(units, base))
        '${run.direction.name}:${units.sublist(run.start, run.end).join()}',
    ];

    test('全行同向只有一段', () {
      expect(describe(<String>['AB ', 'CD'], TextDirection.ltr), <String>[
        'ltr:AB CD',
      ]);
      expect(describe(<String>['שלום ', 'עולם'], TextDirection.rtl), <String>[
        'rtl:שלום עולם',
      ]);
      expect(contentDirectionRuns(<String>[], TextDirection.ltr), isEmpty);
    });

    test('RTL 行里连着的多个 LTR 词是一段', () {
      expect(
        describe(<String>['שלום ', 'hello ', 'world'], TextDirection.rtl),
        <String>['rtl:שלום ', 'ltr:hello world'],
      );
      expect(
        describe(<String>['a ', 'שלום ', 'עולם ', 'b'], TextDirection.ltr),
        <String>['ltr:a ', 'rtl:שלום עולם ', 'ltr:b'],
      );
    });

    test('中性单位夹在同向之间跟它们走，否则归整行方向', () {
      // 逐字素：空格夹在两个英文字母之间 → 归英文段；夹在希伯来与英文之间 → 归行。
      expect(
        describe(<String>['א', ' ', 'a', ' ', 'b'], TextDirection.rtl),
        <String>['rtl:א ', 'ltr:a b'],
      );
      expect(
        describe(<String>['a', '!', 'א', '!'], TextDirection.ltr),
        <String>['ltr:a!', 'rtl:א', 'ltr:!'],
      );
    });

    test('数字恒从左往右，但不定整行方向', () {
      expect(contentTextDirection('12 אב'), TextDirection.rtl);
      expect(
        describe(<String>['אב ', '12 ', 'גד'], TextDirection.rtl),
        <String>['rtl:אב ', 'ltr:12 ', 'rtl:גד'],
      );
    });
  });

  testWidgets('ContentDirectionWrap / Row：反向段自成一体，段内按段方向排', (
    WidgetTester tester,
  ) async {
    double x(String s) => tester.getCenter(find.text(s)).dx;
    for (final TextDirection ui in TextDirection.values) {
      await tester.pumpWidget(
        Directionality(
          textDirection: ui,
          child: Center(
            child: ContentDirectionWrap(
              texts: const <String>['שלום ', 'hello ', 'world'],
              children: const <Widget>[
                Text('שלום '),
                Text('hello '),
                Text('world'),
              ],
            ),
          ),
        ),
      );
      // 读序：שלום（最右）→ hello → world；英文两词之间保持从左往右。
      expect(x('hello '), lessThan(x('world')));
      expect(x('world'), lessThan(x('שלום ')));

      await tester.pumpWidget(
        Directionality(
          textDirection: ui,
          child: Center(
            child: ContentDirectionRow(
              texts: const <String>['א', 'ב', ' ', 'X', 'Y'],
              children: const <Widget>[
                Text('א'),
                Text('ב'),
                Text(' '),
                Text('X'),
                Text('Y'),
              ],
            ),
          ),
        ),
      );
      expect(x('א'), greaterThan(x('ב')));
      expect(x('ב'), greaterThan(x('Y')));
      expect(x('X'), lessThan(x('Y')));
    }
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
    }
  });
}
