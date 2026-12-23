@Tags(<String>['chrome'])
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/lyrics_mode_html.dart';
import 'package:fushi/src/media/audiobook/mining_audio_clip.dart';
import 'package:fushi/src/reader/lyrics_cue_selection.dart';
import 'package:fushi/src/reader/reader_selection_data.dart';
import 'package:fushi_audio/fushi_audio.dart';

import '../helpers/node_runtime.dart';

AudioCue _cue(
  int i,
  String text,
  int start,
  int end, {
  int section = 0,
  int file = 0,
}) => AudioCue()
  ..id = i + 1
  ..bookKey = 'book'
  ..chapterHref = 'chapter'
  ..sentenceIndex = i
  ..textFragmentId = SubtitleRematchCodec.encodeHit(
    sectionIndex: section,
    normCharStart: start,
    normCharEnd: end,
  )
  ..text = text
  ..startMs = i * 1000
  ..endMs = i * 1000 + 900
  ..audioFileIndex = file;

/// 第 0 句与第 1 句同文：旧实现按文本反查，会认到更早的那一句。
final List<AudioCue> _cues = <AudioCue>[
  _cue(0, 'なんで、なんで。', 0, 6),
  _cue(1, 'なんで、なんで。', 10, 16),
  _cue(2, 'なんであんな話を聞いただけで、こんな夢を見ることになるんだろう。', 16, 46),
  _cue(3, 'きっかけははっきりと覚えている。', 52, 67),
];

LyricsCueSelection _resolve(
  List<({int index, String fragmentId})> rows,
  List<AudioCue> window, {
  int? leading,
  int? trailing,
}) => resolveLyricsCueSelection(
  rows: LyricsSelectionRows(
    cues: rows,
    leadingGapAfter: leading,
    trailingGapAfter: trailing,
  ),
  window: window,
  text: 'x',
);

({int index, String fragmentId}) _row(int index, AudioCue cue) =>
    (index: index, fragmentId: cue.textFragmentId);

void main() {
  test('歌词页拖选两句：导出的 cue 与音频窗正好是这两句', () async {
    final String? node = resolveNodeExecutable();
    if (node == null) {
      markTestSkipped('node not found on PATH');
      return;
    }
    final NodeHarnessResult run = await runNodeHarness(
      node,
      'test/reader/lyrics_selection_rows_harness.mjs',
      <String, Object>{
        'html': LyricsModeHtml.generate(
          documentId: 1,
          cues: _cues,
          currentIndex: 3,
          backgroundColor: 'transparent',
          textColor: '#888888',
          accentColor: '#3366cc',
          fontSize: 24,
          vertical: true,
        ),
      },
      timeout: const Duration(seconds: 50),
    );
    if (run.exitCode == 77) {
      markTestSkipped('Chrome unavailable');
      return;
    }
    expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
    final String line = const LineSplitter()
        .convert(run.stdout)
        .firstWhere((String l) => l.startsWith('RESULT '));
    final Map<String, dynamic> result =
        jsonDecode(line.substring(7)) as Map<String, dynamic>;
    expect(result['hasReader'], isFalse, reason: '歌词文档没有章内坐标');

    LyricsCueSelection selection(String name) {
      final ReaderSelectionData data = ReaderSelectionData.fromJson(
        result[name] as Map<String, dynamic>,
      );
      expect(data.matchableOffset, isNull);
      return resolveLyricsCueSelection(
        rows: data.lyricsRows!,
        window: _cues,
        text: data.text,
      );
    }

    final LyricsCueSelection two = selection('twoLines');
    expect(two.cues, <AudioCue>[_cues[1], _cues[2]]);
    expect(two.text, _cues[1].text + _cues[2].text);
    final AudioPlaybackRange range = clipExportGlobalRange(
      span: singleFileCueSpan(two.cues),
      allCues: _cues,
      headPadMs: 0,
      tailPadMs: 0,
    )!;
    expect((range.startMs, range.endMs), (1000, 2900));

    expect(selection('partial').cues, <AudioCue>[_cues[1], _cues[2]]);
    expect(selection('edgeOnly').cues, <AudioCue>[_cues[1]]);
    final LyricsCueSelection gap = selection('trailingGap');
    expect(gap.cues, <AudioCue>[_cues[2]]);
    expect((gap.normStart, gap.normEnd), (16, 52));
    expect(selection('gapOnly').cues, isEmpty);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('窗口拼接后行号错位：按 fragment id 认句，认不出就丢弃', () {
    expect(_resolve([_row(0, _cues[2])], _cues).cues, <AudioCue>[_cues[2]]);
    expect(_resolve([_row(0, _cue(9, '別', 900, 901))], _cues).cues, isEmpty);
  });

  test('选区从灰显行开始：区间往前含到上一条 cue 的末尾', () {
    final LyricsCueSelection s = _resolve(
      [_row(3, _cues[3])],
      _cues,
      leading: 2,
    );
    expect((s.normStart, s.normEnd), (46, 67));
  });

  test('跨章不给章内区间；跨音频文件拒绝导出', () {
    final AudioCue other = _cue(4, '次', 0, 1, section: 1, file: 1);
    final List<AudioCue> window = <AudioCue>[..._cues, other];
    final LyricsCueSelection s = _resolve([
      _row(3, _cues[3]),
      _row(4, other),
    ], window);
    expect(s.cues, hasLength(2));
    expect(s.normStart, isNull);
    expect(singleFileCueSpan(s.cues), isEmpty);
  });
}
