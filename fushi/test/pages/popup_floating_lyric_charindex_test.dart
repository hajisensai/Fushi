import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

/// Behaviour test for the Dart half of the BUG-214 fix: the popup must segment
/// the *tapped* word from the supplied charIndex, instead of always searching
/// from the sentence head.
///
/// popup_main._extractWord delegates the actual segmentation to
/// [JapaneseLanguage.wordFromIndex] (a command to the dictionary engine
/// isolate). No dictionary is loaded here, so the longest match is 0 and
/// wordFromIndex returns the single tapped character. That degraded
/// path is exactly what proves the regression contract: the *index* is the
/// anchor that decides where the word is cut.
///
/// Before the fix the Android native popup discarded charIndex entirely and
/// fed FushiDicts the whole sentence, so its longest-match always started at
/// offset 0 ("点哪都查句首"). These assertions pin that wordFromIndex actually
/// consumes the index — different indices yield different anchors, and the
/// out-of-range / negative sentinel falls back to "no per-character word"
/// (which _extractWord maps to a whole-sentence search, matching the system
/// PROCESS_TEXT path).
void main() {
  tearDownAll(FushiDicts.shutdown);

  final JapaneseLanguage language = JapaneseLanguage.instance;

  group('BUG-214 wordFromIndex consumes the tapped charIndex', () {
    const String sentence = '今日は良い天気ですね';

    test('different tap indices anchor on different characters', () async {
      // Each tap must resolve to the glyph under the finger, not offset 0.
      final String head = await language.wordFromIndex(
        text: sentence,
        index: 0,
      );
      final String middle = await language.wordFromIndex(
        text: sentence,
        index: 4,
      );
      final String later = await language.wordFromIndex(
        text: sentence,
        index: 7,
      );

      expect(head, isNotEmpty);
      expect(
        head,
        equals(sentence[0]),
        reason: 'index 0 anchors on the first glyph',
      );
      expect(
        middle,
        equals(sentence[4]),
        reason:
            'a mid-sentence tap must anchor mid-sentence, not at the '
            'head — this is the exact regression ("点哪都查句首")',
      );
      expect(later, equals(sentence[7]));
      expect(
        middle,
        isNot(equals(head)),
        reason:
            'the index must change the result; if it were ignored every '
            'tap would return the same head word',
      );
    });

    test('negative / out-of-range index returns empty so the caller falls '
        'back to the whole sentence', () async {
      // _extractWord uses an empty result as the signal to search the full
      // text — this preserves the system PROCESS_TEXT (charIndex == -1) path.
      expect(await language.wordFromIndex(text: sentence, index: -1), isEmpty);
      expect(
        await language.wordFromIndex(text: sentence, index: sentence.length),
        isEmpty,
      );
      expect(
        await language.wordFromIndex(
          text: sentence,
          index: sentence.length + 5,
        ),
        isEmpty,
      );
    });
  });
}
