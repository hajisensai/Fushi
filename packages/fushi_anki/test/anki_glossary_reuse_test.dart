import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';

void main() {
  test(
    'parsed CSS is shared but changed selectors, styles and text are fresh',
    () {
      final GlossaryRuleCache rules = GlossaryRuleCache(maxEntries: 2);
      String card(String word, String color, {GlossaryRuleCache? cache}) {
        final String html =
            '<div class="yomitan-glossary"><ol><li data-dictionary="A"><span data-sc-id="$word">$word</span></li></ol><style>.yomitan-glossary [data-dictionary="A"] [data-sc-id="甲"]{color:$color}</style></div>';
        final String output = slimMiningGlossaries((
          combined: html,
          first: html,
          singles: {'A': html},
        ), rules: cache ?? rules).combined;
        expect(output, slimAnkiGlossaryHtml(html));
        return output;
      }

      expect(card('甲', 'red'), contains('red'));
      expect(card('乙', 'red'), isNot(contains('red')));
      expect(rules.hits, 1);
      expect(card('甲', 'blue'), contains('blue'));
      card('甲', 'red');
      card('甲', 'green');
      expect(rules.length, 2);
      card('甲', 'blue');
      expect(rules.hits, 2);
      final GlossaryRuleCache tiny = GlossaryRuleCache(maxCharacters: 5);
      card('甲', 'red', cache: tiny);
      expect(tiny.length, 0);
    },
  );

  test('scoped selector reuse preserves siblings and independent glossaries', () {
    const String a =
        '<li data-dictionary="A"><span data-sc-id="a">甲</span></li>';
    const String b = '<li data-dictionary="B"><span>乙</span></li>';
    const String style =
        '<style>.yomitan-glossary [data-dictionary="A"] [data-sc-id="a"]{color:red}'
        '.yomitan-glossary [data-dictionary="A"] + li{color:green}'
        '.yomitan-glossary [data-dictionary="A"] [data-sc-id="absent"]{color:pink}</style>';
    String wrap(String body) =>
        '<div class="yomitan-glossary"><ol>$body</ol>$style</div>';
    final MiningGlossaries r = slimMiningGlossaries((
      combined: wrap(a + b),
      first: wrap(a),
      singles: {'A': wrap(a), 'B': wrap(b)},
    ));
    expect(r.combined, contains('green'));
    expect(r.combined, contains('red'));
    expect(r.combined, isNot(contains('pink')));
    expect(r.first, r.singles['A']);
    expect(r.first, isNot(contains('green')));
    expect(r.singles['B'], isNot(contains('red')));
  });
}
