import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/mining_audio_clip.dart';
import 'package:fushi/src/reader/reader_selection_data.dart';
import 'package:fushi_audio/fushi_audio.dart';

void main() {
  test('audio resolves the second repeated sentence after a Latin prefix', () {
    // Learning units collapse ABC to one unit, whereas audio retains ABC.
    final ReaderSelectionData data =
        ReaderSelectionData.fromJson(<String, dynamic>{
          'text': '猫だ',
          'sentence': '猫だ',
          'normalizedOffset': 3,
          'normalizedLength': 2,
          'matchableOffset': 5,
          'matchableLength': 2,
          'sentenceMatchableOffset': 5,
          'sentenceMatchableLength': 2,
        });
    final List<AudioCue> cues = <AudioCue>[
      _cue('ABC', 0, 3),
      _cue('猫だ', 3, 5),
      _cue('猫だ', 5, 7),
    ];
    final List<AudioCue> hits = miningSentenceCueSpan(
      cues: cues,
      cue: null,
      sentence: data.sentence,
      sectionIndex: 0,
      sentenceNormCharOffset: data.sentenceMatchableOffset,
      sentenceNormCharLength: data.sentenceMatchableLength,
    );
    expect(hits, <AudioCue>[cues.last]);
    expect(data.normalizedOffset, 3);
  });

  test(
    'legacy selection does not promote learning units into audio positions',
    () {
      final ReaderSelectionData data =
          ReaderSelectionData.fromJson(<String, dynamic>{
            'text': '猫だ',
            'sentence': '猫だ',
            'normalizedOffset': 3,
            'normalizedLength': 2,
            'sentenceNormalizedOffset': 3,
            'sentenceNormalizedLength': 2,
          });
      expect(data.matchableOffset, isNull);
      expect(data.matchableLength, isNull);
      expect(data.sentenceMatchableOffset, isNull);
      expect(data.sentenceMatchableLength, isNull);
    },
  );

  test(
    'lookup, context menu and audio export keep coordinate domains separate',
    () {
      const String directory = 'lib/src/pages/implementations/reader_fushi/';
      for (final String file in <String>[
        'lookup.part.dart',
        'chrome.part.dart',
      ]) {
        final String source = File('$directory$file').readAsStringSync();
        expect(
          source,
          isNot(contains('MatchableOffset(data.normalizedOffset!')),
        );
      }
      // 音频坐标选区归 ReaderSelectionController：正文选区（chrome.part 的共用写点经
      // adoptSelectionData）与歌词点词（lookup.part 经 adoptLyricsTap）都从 payload 的
      // matchable 坐标取，不拿学习单位坐标冒充。
      expect(
        File(
          '${directory}chrome.part.dart',
        ).readAsStringSync().replaceAll(RegExp(r'\s+'), ''),
        contains('_selection.adoptSelectionData(data,'),
      );
      expect(
        File('${directory}lookup.part.dart').readAsStringSync(),
        contains('_selection.adoptLyricsTap(data);'),
      );
      final String selection = File(
        '${directory}controllers/reader_selection_controller.dart',
      ).readAsStringSync();
      final String adoptMatchable = selection.substring(
        selection.indexOf('  void _adoptMatchable(ReaderSelectionData data) {'),
        selection.indexOf('  Object get imagesOwner'),
      );
      expect(adoptMatchable, contains('data.matchableOffset'));
      expect(adoptMatchable, contains('data.sentenceMatchableOffset'));
      expect(adoptMatchable, isNot(contains('normalizedOffset')));
      // 查词 / 选区操作条的 cue 回退共用 chrome.part 的 [_cueForSelectionData]；
      // 偏移域在它的函数体里钉（见下）。tap 查词经共用写点
      // `_applyLookupStateFromSelectionData` 取 cue（BUG-4824），不自己解析。
      expect(
        File('${directory}chrome.part.dart').readAsStringSync(),
        contains('_cueForSelectionData(data)'),
      );
      expect(
        File('${directory}lookup.part.dart').readAsStringSync(),
        contains('_applyLookupStateFromSelectionData(data);'),
      );
      final String chrome = File(
        '${directory}chrome.part.dart',
      ).readAsStringSync();
      final int helperAt = chrome.indexOf(
        'AudioCue? _cueForSelectionData(ReaderSelectionData data) {',
      );
      expect(helperAt, isNonNegative);
      final String helper = chrome.substring(
        helperAt,
        chrome.indexOf('\n  }\n', helperAt),
      );
      expect(helper, contains('_audioCues.cueForOffset('));
      expect(helper, contains('MatchableOffset(data.matchableOffset!)'));
      expect(helper, isNot(contains('normalizedOffset')));
      final String audio = File(
        '${directory}audiobook.part.dart',
      ).readAsStringSync();
      final String span = selection.substring(
        selection.indexOf('  ({int offset, int length})? get matchableSpan {'),
        selection.indexOf('  /// 关弹窗 / 清查词结果'),
      );
      expect(span, contains('_matchableSentenceRange'));
      expect(span, contains('_matchableSelectionRange'));
      expect(span, isNot(contains(' _sentenceRange')));
      expect(span, isNot(contains(' _selectionRange')));
      final String export = audio.substring(
        audio.indexOf('  _buildAudiobookClipPlan('),
        audio.indexOf('    final String sentence = resolvedSelection.text;'),
      );
      expect(export, contains('_selection.matchableSelectionRange'));
    },
  );
}

AudioCue _cue(String text, int start, int end) => AudioCue()
  ..bookKey = 'book'
  ..chapterHref = 'chapter.xhtml'
  ..sentenceIndex = start
  ..textFragmentId = SubtitleRematchCodec.encodeHit(
    sectionIndex: 0,
    normCharStart: start,
    normCharEnd: end,
  )
  ..text = text
  ..startMs = start * 1000
  ..endMs = end * 1000
  ..audioFileIndex = 0;
