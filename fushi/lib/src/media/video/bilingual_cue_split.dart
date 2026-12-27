import 'package:characters/characters.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/media/video/subtitle/bilingual_line_layout.dart';

/// 双语字幕（每句两行）播放时怎么拆成主副（拍板 3g6YdW5W91-rest 第 3 项）。偏好里存
/// [name]，名字冻结。
enum VideoBilingualSplitMode {
  /// 不拆（默认）：两行都在主字幕里。
  none,

  /// 上行作主字幕，下行作副字幕。
  topPrimary,

  /// 下行作主字幕，上行作副字幕。
  bottomPrimary;

  static VideoBilingualSplitMode fromName(Object? name) =>
      values.asNameMap()[name] ?? none;
}

/// [cue] 的正文，行与行之间是 `\n`。解析层把字幕文件里的换行（ASS `\N`、srt / vtt 的
/// 换行）折成空格、断点另记在 `markup.lineBreakGraphemes`，所以 `cue.text` 本身看不出
/// 有几行；凡是要按行判断的地方（双语识别、拆日语）都读这个。
String subtitleCueTextWithLineBreaks(AudioCue cue) => <String>[
  for (final ({int start, int end}) line in _lineRanges(cue))
    cue.text.characters.getRange(line.start, line.end).string,
].join('\n');

/// [cue] 各行的 grapheme 区间（不含分隔符），空行不算。
List<({int start, int end})> _lineRanges(AudioCue cue) {
  final List<String> graphemes = cue.text.characters.toList(growable: false);
  final Set<int> breaks = <int>{
    if (cue.markup case final SubtitleMarkup markup
        when markup.plainText == cue.text)
      ...markup.lineBreakGraphemes,
  };
  final List<({int start, int end})> out = <({int start, int end})>[];
  int start = 0;
  for (int i = 0; i <= graphemes.length; i++) {
    final bool atBreak =
        i == graphemes.length ||
        breaks.contains(i) ||
        graphemes[i] == '\n' ||
        graphemes[i] == '\r\n';
    if (!atBreak) continue;
    if (graphemes.getRange(start, i).any((String g) => g.trim().isNotEmpty)) {
      out.add((start: start, end: i));
    }
    start = i + 1;
  }
  return out;
}

/// 相邻且起止时间完全相同的 cue 是同屏的一句（ASS 里日文、中文各一条事件的写法）。
List<List<AudioCue>> _sentences(List<AudioCue> cues) {
  final List<List<AudioCue>> out = <List<AudioCue>>[];
  for (final AudioCue cue in cues) {
    if (out.isNotEmpty &&
        out.last.first.startMs == cue.startMs &&
        out.last.first.endMs == cue.endMs) {
      out.last.add(cue);
    } else {
      out.add(<AudioCue>[cue]);
    }
  }
  return out;
}

/// 有自己位置的事件（画面上的招牌、歌词特效）不参与：拆开后两半会叠在同一个点上，它
/// 本来也不是对白的上下行。
bool _isPlaced(AudioCue cue) =>
    cue.isEffect || cue.markup?.posFraction != null || cue.markup?.move != null;

List<String> _lineTexts(AudioCue cue) =>
    subtitleCueTextWithLineBreaks(cue).split('\n');

/// 主字幕 [cues] 的双语版式；不是「每句两行、两种文字」→ null。
BilingualLineLayout? detectBilingualCueLayout(List<AudioCue> cues) =>
    detectBilingualLineLayout(<List<String>>[
      for (final List<AudioCue> sentence in _sentences(<AudioCue>[
        for (final AudioCue cue in cues)
          if (!cue.isRenderOnly && !_isPlaced(cue)) cue,
      ]))
        <String>[for (final AudioCue cue in sentence) ..._lineTexts(cue)],
    ]);

/// 把 [cues]（按起点升序）按 [layout] 拆成主副两条流。只有一行的句子归主字幕，副字幕
/// 那一句空着；没拆的 cue 原对象返回。时间轴、句序号一律不动。
({List<AudioCue> primary, List<AudioCue> secondary}) splitBilingualCues(
  List<AudioCue> cues, {
  required BilingualLineLayout layout,
  required VideoBilingualSplitMode mode,
}) {
  final List<AudioCue> top = <AudioCue>[];
  final List<AudioCue> bottom = <AudioCue>[];
  final bool topPrimary = mode != VideoBilingualSplitMode.bottomPrimary;
  final List<AudioCue> primary = topPrimary ? top : bottom;
  for (final List<AudioCue> sentence in _sentences(cues)) {
    final List<AudioCue> whole = <AudioCue>[];
    for (final AudioCue cue in sentence) {
      final (AudioCue, AudioCue)? halves = _isPlaced(cue)
          ? null
          : _halves(cue, layout);
      if (halves == null) {
        whole.add(cue);
      } else {
        top.add(halves.$1);
        bottom.add(halves.$2);
      }
    }
    // 一种文字一条事件：整条整条地分。
    final List<AudioCue> lines = <AudioCue>[
      for (final AudioCue cue in whole)
        if (!_isPlaced(cue)) cue,
    ];
    final int? at = bilingualLineBoundary(<SubtitleLineScript>[
      for (final AudioCue cue in lines) classifySubtitleLine(cue.text),
    ], layout);
    for (final AudioCue cue in whole) {
      final int line = lines.indexOf(cue);
      if (at == null || line < 0) {
        primary.add(cue);
      } else {
        (line < at ? top : bottom).add(cue);
      }
    }
  }
  return topPrimary
      ? (primary: top, secondary: bottom)
      : (primary: bottom, secondary: top);
}

(AudioCue, AudioCue)? _halves(AudioCue cue, BilingualLineLayout layout) {
  final List<({int start, int end})> ranges = _lineRanges(cue);
  if (ranges.length < 2) return null;
  final List<String> lines = _lineTexts(cue);
  final int? at = bilingualLineBoundary(<SubtitleLineScript>[
    for (final String line in lines) classifySubtitleLine(line),
  ], layout);
  if (at == null) return null;
  return (
    _slice(cue, ranges.first.start, ranges[at - 1].end),
    _slice(cue, ranges[at].start, ranges.last.end),
  );
}

/// [cue] 的 `[start, end)` 那几行另成一条 cue：时间、归属照抄，行内样式跟着字走。
AudioCue _slice(AudioCue cue, int start, int end) {
  final String text = cue.text.characters.getRange(start, end).string;
  final SubtitleMarkup? markup = cue.markup;
  return AudioCue()
    ..id = cue.id
    ..bookKey = cue.bookKey
    ..chapterHref = cue.chapterHref
    ..sentenceIndex = cue.sentenceIndex
    ..textFragmentId = cue.textFragmentId
    ..text = text
    ..startMs = cue.startMs
    ..endMs = cue.endMs
    ..audioFileIndex = cue.audioFileIndex
    ..markup = markup == null || markup.plainText != cue.text
        ? null
        : markup.sliced(start, end, text);
}
