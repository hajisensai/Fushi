@Tags(<String>['chrome'])
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/lyrics_mode_html.dart';
import 'package:fushi/src/pages/implementations/reader_fushi/controllers/reader_selection_controller.dart';
import 'package:fushi/src/reader/lyrics_cue_selection.dart';
import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi/src/reader/reader_selection_data.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_compute/fushi_compute.dart' show ChapterTextMap;
import 'package:fushi_engine/epub/epub_book.dart';

import '../helpers/node_runtime.dart';

const String _chapter =
    '<body><p>青い ABC 𠮷。</p>'
    '<p>「<ruby>鍵穴<rt>かぎあな</rt></ruby>、鍵穴。」</p>'
    '<p>窓を閉めた。</p><p>机の上だ。</p></body>';

AudioCue _cue(int index, int start, int end) => AudioCue()
  ..id = index + 1
  ..sentenceIndex = index
  ..textFragmentId = SubtitleRematchCodec.encodeHit(
    sectionIndex: 1,
    normCharStart: start,
    normCharEnd: end,
  )
  ..text = '音声側の別の文。';

final List<AudioCue> _cues = <AudioCue>[_cue(0, 7, 11), _cue(1, 16, 20)];

ReaderMenuSelection _snapshot(
  ReaderSelectionData data,
  List<AudioCue> cues, {
  int Function(AudioCue cue)? chapterOf,
}) {
  final ChapterTextMap map = ReaderResourceSanitizer.chapterTextMap(_chapter)!;
  return ReaderMenuSelection.lyrics(
    data,
    resolveLyricsStudySelection(
      rows: data.lyricsRows!,
      window: cues,
      text: data.text,
      mapFor: (int section) => section == 1 ? map : null,
      chapterOf: chapterOf ?? (AudioCue cue) => 1,
    ),
  );
}

void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);
  test(
    'BUG-6394：原生与自绘选区都保留正文行内位置，区分重复文字',
    () async {
      final EpubBook book = EpubBook(
        title: '窓辺の箱',
        chapters: <EpubChapter>[
          for (int i = 0; i < 2; i++)
            EpubChapter(
              id: 'c$i',
              href: 'c$i.xhtml',
              mediaType: 'application/xhtml+xml',
              html: i == 0 ? '<body>前章。</body>' : _chapter,
            ),
        ],
      );
      final NodeHarnessResult run = await runNodeHarness(
        runtime.requireNode(),
        'test/reader/lyrics_selection_rows_harness.mjs',
        <String, Object>{
          'positions': true,
          'html': LyricsModeHtml.generate(
            book: book,
            documentId: 1,
            cues: _cues,
            currentIndex: 0,
            backgroundColor: 'transparent',
            textColor: '#888888',
            accentColor: '#3366cc',
            fontSize: 24,
            vertical: true,
          ),
        },
        timeout: const Duration(seconds: 50),
      );
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
      final String line = const LineSplitter()
          .convert(run.stdout)
          .firstWhere((String line) => line.startsWith('RESULT '));
      final Map<String, dynamic> result =
          jsonDecode(line.substring(7)) as Map<String, dynamic>;
      for (final String key in <String>['repeated', 'touch']) {
        final Map<String, dynamic> raw = result[key] as Map<String, dynamic>;
        final ReaderSelectionData data = ReaderSelectionData.fromJson(raw);
        expect(data.text, '鍵穴');
        expect(data.normalizedOffset, isNull);
        expect(raw['lyricsRows']['prefix'], '「鍵穴、');
        expect(raw['lyricsRows']['suffix'], '。」');
      }
      // 英文按词，𠮷 按一个学习单位。正文第 4 个单位后是第一处鍵穴，第二处从 6 开始。
      for (final MapEntry<String, (int, int)> entry in <String, (int, int)>{
        'repeated': (6, 2),
        'touch': (6, 2),
        'fromRuby': (4, 4),
        'multi': (6, 9),
        'inGap': (9, 2),
        'toGap': (6, 4),
        'fromGap': (9, 6),
      }.entries) {
        final ReaderSelectionData data = ReaderSelectionData.fromJson(
          result[entry.key] as Map<String, dynamic>,
        );
        // 选区生成后滑窗已前插一行，按身份复核。
        final ReaderMenuSelection saved = _snapshot(data, <AudioCue>[
          _cue(3, 0, 7),
          ..._cues,
        ]);
        expect(saved.data, same(data));
        expect(saved.canAnnotateInActionBar, isTrue);
        expect(saved.sectionIndex, 1, reason: entry.key);
        expect((saved.offset, saved.length), entry.value, reason: entry.key);
      }
    },
    skip: runtime.skipReason,
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test('正文保留原始选区，不取查词整句，旧歌词载荷不能挪用正文位置', () {
    final ReaderSelectionData data = ReaderSelectionData(
      text: '鍵穴',
      sentence: '鍵穴、鍵穴。',
      normalizedOffset: 6,
      normalizedLength: 2,
      sentenceNormalizedOffset: 4,
      sentenceNormalizedLength: 4,
      lyricsRows: LyricsSelectionRows(
        cues: [(index: 0, fragmentId: _cues.first.textFragmentId)],
      ),
    );
    final ReaderMenuSelection plain = ReaderMenuSelection.body(data, 4);
    expect(plain.canAnnotateInActionBar, isTrue);
    expect((plain.sectionIndex, plain.offset, plain.length), (4, 6, 2));
    final ReaderMenuSelection old = _snapshot(data, _cues);
    expect((old.sectionIndex, old.offset, old.length), (null, null, null));
    expect(old.data.text, '鍵穴');
    expect(old.canAnnotateInActionBar, isFalse);
  });

  test('端点字段类型不对仍保留原始行和文字，不伪造可批注的位置', () {
    for (final String key in <String>[
      'prefix',
      'suffix',
      'leadingGapNeighbor',
      'trailingGapNeighbor',
    ]) {
      final Map<String, Object?> rows = <String, Object?>{
        'cues': [
          {'cueIndex': 0, 'textFragmentId': _cues.first.textFragmentId},
        ],
        'prefix': '「鍵穴、',
        'suffix': '。」',
      }..[key] = 42;
      final ReaderSelectionData data = ReaderSelectionData.fromJson(
        <String, dynamic>{'text': '鍵穴', 'lyricsRows': rows},
      );
      expect(data.text, '鍵穴');
      expect(
        data.lyricsRows!.cues.single.fragmentId,
        _cues.first.textFragmentId,
      );
      final ReaderMenuSelection saved = _snapshot(data, _cues);
      expect(saved.sectionIndex, isNull, reason: key);
      expect(saved.canAnnotateInActionBar, isFalse, reason: key);
    }
  });

  test('跨章、过期的 fragment 和与正文不符的选区都不猜位置', () {
    final AudioCue other = _cue(2, 16, 20)
      ..textFragmentId = SubtitleRematchCodec.encodeHit(
        sectionIndex: 2,
        normCharStart: 0,
        normCharEnd: 4,
      );
    ReaderMenuSelection select(List<AudioCue> cues, String text) => _snapshot(
      ReaderSelectionData(
        text: text,
        sentence: '',
        lyricsRows: LyricsSelectionRows(
          cues: [
            for (final AudioCue cue in cues)
              (index: cue.sentenceIndex, fragmentId: cue.textFragmentId),
          ],
          prefix: '',
          suffix: '',
        ),
      ),
      <AudioCue>[..._cues, other],
    );
    for (final ReaderMenuSelection unknown in <ReaderMenuSelection>[
      select(<AudioCue>[_cues.first, other], '鍵穴鍵穴'),
      select(<AudioCue>[_cue(0, 6, 11)], '鍵穴鍵穴'),
    ]) {
      expect(
        (unknown.sectionIndex, unknown.offset, unknown.length),
        (null, null, null),
      );
      expect(unknown.canAnnotateInActionBar, isFalse);
    }
    // 行身份都对得上，只是文字校对不过：章号来自 cue 的片段坐标，照样可信。
    final ReaderMenuSelection mismatch = select(<AudioCue>[
      _cues.first,
    ], '鍵穴机上');
    expect(
      (mismatch.sectionIndex, mismatch.offset, mismatch.length),
      (1, null, null),
    );
    expect(mismatch.canAnnotateInActionBar, isFalse);
  });

  test('没有匹配坐标的 SRT 只在完整行能唯一定位时裁选区', () {
    final AudioCue cue = _cue(0, 0, 1)..textFragmentId = 'srt://0';
    ReaderMenuSelection select(String text, String prefix) {
      cue.text = prefix + text;
      return _snapshot(
        ReaderSelectionData(
          text: text,
          sentence: '',
          lyricsRows: LyricsSelectionRows(
            cues: [(index: 0, fragmentId: cue.textFragmentId)],
            prefix: prefix,
            suffix: '',
          ),
        ),
        <AudioCue>[cue],
      );
    }

    final ReaderMenuSelection unique = select('鍵穴', '鍵穴、');
    expect((unique.sectionIndex, unique.offset, unique.length), (1, 6, 2));
    final ReaderMenuSelection repeated = select('鍵穴', '');
    expect(
      (repeated.sectionIndex, repeated.offset, repeated.length),
      (1, null, null),
      reason: '本章有两处，定不出是哪一处，但章号是已知的',
    );
    expect(repeated.canAnnotateInActionBar, isFalse);
  });

  test('SRT 选区跨章时，首句在本章重复也不能只按首句记章号', () {
    final List<AudioCue> cues = <AudioCue>[
      _cue(0, 0, 1)
        ..textFragmentId = 'srt://0'
        ..text = '鍵穴',
      _cue(1, 0, 1)
        ..textFragmentId = 'srt://1'
        ..text = '窓を閉めた。',
    ];
    final ReaderMenuSelection saved = _snapshot(
      ReaderSelectionData(
        text: '鍵穴窓を閉めた。',
        sentence: '',
        lyricsRows: LyricsSelectionRows(
          cues: [
            for (final AudioCue cue in cues)
              (index: cue.sentenceIndex, fragmentId: cue.textFragmentId),
          ],
          prefix: '',
          suffix: '',
        ),
      ),
      cues,
      chapterOf: (AudioCue cue) => cue.sentenceIndex + 1,
    );
    expect(
      (saved.sectionIndex, saved.offset, saved.length),
      (null, null, null),
    );
    expect(saved.canAnnotateInActionBar, isFalse);
  });
}
