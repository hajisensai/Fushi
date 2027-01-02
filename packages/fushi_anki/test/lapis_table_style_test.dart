import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';

/// Issue #6284：Lapis 笔记模板上的词典表格宽度与列对齐守卫。
///
/// Lapis 上游 `LapisNoteType.css` 逐字节 vendored 自 donkuri/lapis v1.7.0，
/// 不能直接改动；Fushi 侧表格护栏放在 [LapisNoteType.fushiCssOverride] 并随
/// [LapisNoteType.template.css] 推送到 Anki。
void main() {
  String stripCssComments(String css) =>
      css.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');

  List<({String selector, String body})> parseRules(String css) =>
      <({String selector, String body})>[
        for (final RegExpMatch m in RegExp(
          r'([^{}]+)\{([^{}]*)\}',
        ).allMatches(stripCssComments(css)))
          (
            selector: m.group(1)!.trim().replaceAll(RegExp(r'\s+'), ' '),
            body: m.group(2)!,
          ),
      ];

  group('LapisNoteType 词典表格样式护栏（Issue #6284）', () {
    test('vendored LapisNoteType.css 不被改动，护栏只写在 fushiCssOverride', () {
      expect(LapisNoteType.css, isNot(contains('gloss-sc-table-container')));
      expect(LapisNoteType.css, isNot(contains('.definition table')));
      expect(LapisNoteType.fushiCssOverride, contains('.definition table'));
      expect(
        LapisNoteType.template.css,
        '${LapisNoteType.css}\n${LapisNoteType.fushiCssOverride}',
      );
    });

    test('fushiCssOverride 为表格容器与表格提供防溢出与列对齐规则', () {
      final List<({String selector, String body})> rules = parseRules(
        LapisNoteType.fushiCssOverride,
      );

      String bodyFor(String selector) {
        final String joined = rules
            .where((r) => r.selector == selector)
            .map((r) => r.body)
            .join('\n');
        expect(joined, isNotEmpty, reason: '缺少 $selector 规则');
        return joined;
      }

      final String defBody = bodyFor('.definition');
      expect(defBody, contains('box-sizing: border-box'));
      expect(defBody, contains('overflow-wrap: break-word'));
      // 不得对 .definition 设 overflow-x: auto（会隐式把 overflow-y 变成 auto 裁切首行振假名）。
      expect(defBody, isNot(contains('overflow-x')));

      final String containerBody = bodyFor(
        '.definition .gloss-sc-table-container',
      );
      expect(containerBody, contains('display: block'));
      expect(containerBody, contains('max-width: 100%'));
      expect(containerBody, contains('overflow-x: auto'));
      expect(containerBody, contains('-webkit-overflow-scrolling: touch'));
      expect(containerBody, contains('box-sizing: border-box'));

      final String tableBody = bodyFor('.definition table');
      expect(tableBody, contains('border-collapse: collapse'));
      expect(tableBody, contains('max-width: 100%'));
      expect(tableBody, contains('box-sizing: border-box'));
      // 表格本体绝不能设 display: block，否则 thead 与 tbody 脱离同一列网格导致表头错位。
      expect(tableBody, isNot(contains('display:')));

      final String headerBody = bodyFor(
        '.definition thead, .definition tfoot, .definition th',
      );
      expect(headerBody, contains('font-weight: bold'));

      final String cellBody = bodyFor('.definition th, .definition td');
      expect(cellBody, contains('box-sizing: border-box'));
      expect(cellBody, contains('vertical-align: top'));
      expect(cellBody, contains('overflow-wrap: break-word'));
      // 单元格不写 display，避免覆盖词典 CSS（如 NLT.css）用 display: none 隐藏列。
      expect(cellBody, isNot(contains('display:')));
    });
  });
}
