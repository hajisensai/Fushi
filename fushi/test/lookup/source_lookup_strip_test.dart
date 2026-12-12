import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/source_lookup_strip.dart';
import 'package:fushi/src/utils/components/clipboard_lookup_text_panel.dart';
import 'package:fushi/src/utils/misc/lookup_input_limits.dart';

/// 拍板 design-clipboard-overlay-whole：覆盖窗源文本条的状态转换必须与应用内查词页
/// 源文本条同一口径（同一组纯函数），这里逐条钉住。
void main() {
  group('SourceLookupStrip.at', () {
    test('whole text starts at the first char of the trimmed text', () {
      final SourceLookupStrip strip = SourceLookupStrip.at('  猫が好き \n', 0)!;
      expect(strip.text, '猫が好き');
      expect(strip.scan, const SourceLookupScan(query: '猫が好き', charIndex: 0));
      expect(strip.highlight, const SourceLookupHighlight(start: 0, length: 1));
      expect(strip.redundant, isFalse);
      expect(strip.graphemes, <String>['猫', 'が', '好', 'き']);
    });

    test('blank text, out-of-range index and blank tail are refused', () {
      expect(SourceLookupStrip.at('   ', 0), isNull);
      expect(SourceLookupStrip.at('猫', 1), isNull);
      expect(SourceLookupStrip.at('猫', -1), isNull);
      expect(SourceLookupStrip.at('猫 ', 1), isNull);
    });

    test(
      'tap point follows the in-app strip rules (Latin word start, blanks)',
      () {
        // 拉丁单词里任一字母都从词首起查。
        final SourceLookupStrip latin = SourceLookupStrip.at('I like cats', 4)!;
        expect(
          latin.scan,
          const SourceLookupScan(query: 'like cats', charIndex: 2),
        );
        // 点在空白上：查询串 trim，起点折到下一个字。
        final SourceLookupStrip blank = SourceLookupStrip.at('猫 犬', 1)!;
        expect(blank.scan, const SourceLookupScan(query: '犬', charIndex: 2));
        // 与应用内 SourceLookupTextPanel 用的 sourceLookupSuffixAt 同一后缀。
        expect(
          SourceLookupStrip.at('猫が好き', 2)!.scan.query,
          sourceLookupSuffixAt('猫が好き', 2)!.suffix,
        );
      },
    );

    test('graphemes share the in-app cap and segmentation', () {
      final String long = '😀' * (kMaxLookupInputChars + 5);
      final SourceLookupStrip strip = SourceLookupStrip.at(long, 0)!;
      expect(strip.graphemes, sourceLookupStripGraphemes(long));
      expect(strip.graphemes, hasLength(kMaxLookupInputChars));
      expect(strip.graphemes.first, '😀');
    });
  });

  group('settle / tapAt', () {
    test('engine match length widens the highlight and picks the sentence', () {
      final SourceLookupStrip strip = SourceLookupStrip.at(
        '猫が好き。犬も好き。',
        0,
      )!.settle(matchedUnits: 1, leadingStripUnits: 0);
      expect(strip.highlight, const SourceLookupHighlight(start: 0, length: 1));
      expect(strip.redundant, isFalse);
      expect(strip.miningSentence, '猫が好き。');

      final SourceLookupStrip tapped = strip
          .tapAt(5)!
          .settle(matchedUnits: 1, leadingStripUnits: 0);
      expect(tapped.text, strip.text);
      expect(tapped.scan.query, '犬も好き。');
      expect(
        tapped.highlight,
        const SourceLookupHighlight(start: 5, length: 1),
      );
      expect(tapped.miningSentence, '犬も好き。');
    });

    test('leading punctuation stripped by the engine shifts the highlight', () {
      final SourceLookupStrip strip = SourceLookupStrip.at(
        '「猫が好き」',
        0,
      )!.settle(matchedUnits: 1, leadingStripUnits: 1);
      expect(strip.highlight, const SourceLookupHighlight(start: 1, length: 1));
    });

    test('a strip that only repeats the headword is redundant', () {
      final SourceLookupStrip strip = SourceLookupStrip.at(
        '好き',
        0,
      )!.settle(matchedUnits: 2, leadingStripUnits: 0);
      expect(strip.redundant, isTrue);
      expect(strip.miningSentence, '');
    });

    test('render map carries chars and highlight in grapheme units', () {
      final SourceLookupStrip strip = SourceLookupStrip.at(
        '猫が好き',
        2,
      )!.settle(matchedUnits: 2, leadingStripUnits: 0);
      expect(strip.toRenderMap(), <String, Object?>{
        'chars': <String>['猫', 'が', '好', 'き'],
        'highlight': <String, int>{'start': 2, 'length': 2},
      });
    });
  });
}
