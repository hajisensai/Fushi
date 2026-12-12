import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show FushiRubySpan;
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/reader/reader_selection_data.dart';

void main() {
  test(
    'sentence readings use full-source UTF-16 offsets and survive media resolution',
    () {
      final ReaderSelectionData data = ReaderSelectionData.fromJson(
        <String, dynamic>{
          'text': '読む',
          'rubyReadings': [
            {'s': 0, 'e': 1, 'r': 'よ'},
          ],
          'sentence': '📖本を読む。',
          'sentenceRubyReadings': [
            {'s': 2, 'e': 3, 'r': 'ほん'},
            {'s': 4, 'e': 5, 'r': 'よ'},
          ],
        },
      );
      final ({String furigana, String reading}) ruby = MiningSentenceDraft()
          .composeRuby(data.sentence, data.sentenceRubySpans);
      final AnkiMiningContext resolved = AnkiMiningContext(
        sentence: data.sentence,
        sentenceFurigana: ruby.furigana,
        sentenceReading: ruby.reading,
      ).withMediaRefs(coverRef: null, sentenceAudioRef: null);
      expect(
        AnkiHandlebarRenderer.render(
          '{sentence-furigana}|{sentence-reading}',
          const AnkiMiningPayload(expression: '読む'),
          resolved,
        ),
        '📖 本[ほん]を 読[よ]む。|📖ほんをよむ。',
      );
    },
  );

  test(
    'edits invalidate only their own source readings, and plain text is escaped',
    () {
      final MiningSentenceDraft draft = MiningSentenceDraft()
        ..setContext(
          prev: const <MiningDraftSentence>[
            MiningDraftSentence(
              sentence: '前。',
              rubySpans: [FushiRubySpan(start: 0, end: 1, reading: 'まえ')],
            ),
          ],
        );
      draft.editSentence(
        slot: SentenceContextSlot.current,
        index: 0,
        text: '<new> [x]',
      );
      expect(
        draft.composeRuby('昨日', const [
          FushiRubySpan(start: 0, end: 2, reading: 'きのう'),
        ]),
        (
          furigana: '前[まえ]。<br>&lt;new&gt; &#91;x&#93;',
          reading: 'まえ。<br>&lt;new&gt; &#91;x&#93;',
        ),
      );
      draft.clear();
      expect(
        draft.composeRuby('今日', const [
          FushiRubySpan(start: 0, end: 3, reading: 'invalid'),
        ]),
        (furigana: '', reading: ''),
      );
      expect(draft.composeRuby('今日', const []), (furigana: '', reading: ''));
    },
  );

  test(
    'only phonetic dictionary data fills IPA, and missing source readings stay empty',
    () {
      const AnkiMiningPayload payload = AnkiMiningPayload(
        expression: 'book',
        reading: 'book',
        phoneticTranscriptions: '<ul><li>[bʊk]</li></ul>',
      );
      const AnkiMiningContext context = AnkiMiningContext(sentence: '本を読む。');
      final String ipa = FushiCardNoteType.defaultFieldMappings['IPA']!;
      expect(
        AnkiHandlebarRenderer.render(ipa, payload, context),
        payload.phoneticTranscriptions,
      );
      expect(FushiCardBlock.reading.fields, contains('IPA'));
      expect(kFushiCardBackTemplate, contains('{{#IPA}}'));
      expect(
        AnkiHandlebarRenderer.render(
          '{sentence-furigana}{sentence-reading}$ipa',
          const AnkiMiningPayload(
            expression: '本',
            reading: 'ほん',
            furiganaPlain: '本[ほん]',
            pitchPositions: '1',
          ),
          context,
        ),
        isEmpty,
      );
    },
  );
}
