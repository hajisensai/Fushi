/// 全屏字幕浏览器的纯逻辑（拍板 3g6YdW5W91-rest 第 4 项）：把字幕流切成「句」、
/// 长按制卡的取句范围、每行带的那一行副字幕。与设计系统、播放器无关。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi/src/media/video/video_simultaneous_cues.dart';
import 'package:fushi/src/media/video/video_subtitle_jump_panel.dart'
    show subtitleTranscriptRows;

/// 浏览器里的一「句」：列表里同时显示的几行合一（与查词制卡同一口径
/// [groupSimultaneousCues]）。
@immutable
class SubtitleBrowserSentence {
  const SubtitleBrowserSentence(this.cues);

  /// 这一句的行（非空，列表行的代表 cue：特效叠层已折叠、逐字卡拉 OK 已合成整句）。
  final List<AudioCue> cues;

  int get startMs => cues.first.startMs;

  int get endMs => cues.fold<int>(
    cues.first.endMs,
    (int end, AudioCue cue) => math.max(end, cue.endMs),
  );

  String get text => joinSimultaneousCueText(cues);
}

/// 把 [cues]（一条字幕流，按起点升序）切成句，行与字幕列表显示的一致。
List<SubtitleBrowserSentence> subtitleBrowserSentences(List<AudioCue> cues) {
  final rows = subtitleTranscriptRows(cues);
  return <SubtitleBrowserSentence>[
    for (final List<AudioCue> group in groupSimultaneousCues(<AudioCue>[
      for (final int raw in rows.indexes) rows.mergedByRep[raw] ?? cues[raw],
    ]))
      if (group.any((AudioCue cue) => cue.text.trim().isNotEmpty))
        SubtitleBrowserSentence(group),
  ];
}

/// [cue]（列表行、或控制器命中的当前句）所在的句：同一行优先，其次是包着它起点的句。
/// 找不到返回 -1。
int subtitleBrowserSentenceIndex(
  List<SubtitleBrowserSentence> sentences,
  AudioCue cue,
) {
  int covering = -1;
  for (int i = 0; i < sentences.length; i++) {
    for (final AudioCue row in sentences[i].cues) {
      if (identical(row, cue) ||
          (row.startMs == cue.startMs && row.text == cue.text)) {
        return i;
      }
    }
    if (sentences[i].startMs <= cue.startMs &&
        cue.startMs < sentences[i].endMs) {
      covering = i;
    }
  }
  return covering;
}

/// 例句里正在制卡的那个词从哪个字开始：第 [sentence] 句的第 [line] 行、第 [grapheme] 个字。
typedef SubtitleBrowserWord = ({int sentence, int line, int grapheme});

/// 一张卡要写进去的句子范围 + 词（都能在卡片里再改）。
@immutable
class SubtitleBrowserMineRange {
  const SubtitleBrowserMineRange._({
    required this.sentences,
    required this.first,
    required this.last,
    required this.word,
  });

  /// 长按 [pressed] 那一行：从正在播放的 [current] 连到所按的一句，往回按就从那句连到
  /// 当前句；没有当前句时只取所按的一句。词默认是按下位置（[grapheme]）的词。
  /// 按下的行不在 [sentences] 里返回 null。
  static SubtitleBrowserMineRange? fromPress({
    required List<SubtitleBrowserSentence> sentences,
    required AudioCue pressed,
    required AudioCue? current,
    required int grapheme,
  }) {
    final int target = subtitleBrowserSentenceIndex(sentences, pressed);
    if (target < 0) return null;
    final int from = current == null
        ? -1
        : subtitleBrowserSentenceIndex(sentences, current);
    final int line = sentences[target].cues.indexWhere(
      (AudioCue cue) => identical(cue, pressed) || cue.text == pressed.text,
    );
    return SubtitleBrowserMineRange._(
      sentences: sentences,
      first: from < 0 ? target : math.min(from, target),
      last: from < 0 ? target : math.max(from, target),
      word: (sentence: target, line: math.max(line, 0), grapheme: grapheme),
    );
  }

  /// 整条字幕流的句。
  final List<SubtitleBrowserSentence> sentences;

  /// 起止句（都含，`first <= last`）。
  final int first;
  final int last;
  final SubtitleBrowserWord word;

  int get length => last - first + 1;
  int get startMs => sentences[first].startMs;
  int get endMs => sentences[last].endMs;

  AudioCue get wordCue => sentences[word.sentence].cues[word.line];

  /// 词所在的句（制卡的「当前句」）。
  SubtitleBrowserSentence get anchor => sentences[word.sentence];

  /// 范围里排在词那一句之前 / 之后的句（制卡草稿的上文 / 下文）。
  List<SubtitleBrowserSentence> get before =>
      sentences.sublist(first, word.sentence);
  List<SubtitleBrowserSentence> get after =>
      sentences.sublist(word.sentence + 1, last + 1);

  bool canMoveFirst(int delta) => first + delta >= 0 && first + delta <= last;
  bool canMoveLast(int delta) =>
      last + delta >= first && last + delta < sentences.length;

  /// 起点句前后挪；词被挪出范围时换成边上那一句的句首词。
  SubtitleBrowserMineRange moveFirst(int delta) =>
      canMoveFirst(delta) ? _withBounds(first + delta, last) : this;

  SubtitleBrowserMineRange moveLast(int delta) =>
      canMoveLast(delta) ? _withBounds(first, last + delta) : this;

  /// 改成例句里另一个词。
  SubtitleBrowserMineRange withWord(SubtitleBrowserWord next) =>
      SubtitleBrowserMineRange._(
        sentences: sentences,
        first: first,
        last: last,
        word: next,
      );

  SubtitleBrowserMineRange _withBounds(int nextFirst, int nextLast) {
    final int home = word.sentence.clamp(nextFirst, nextLast);
    return SubtitleBrowserMineRange._(
      sentences: sentences,
      first: nextFirst,
      last: nextLast,
      word: home == word.sentence
          ? word
          : (sentence: home, line: 0, grapheme: 0),
    );
  }
}

/// 副字幕一行最长能持续多久还会被认作与某句同时显示（二分起点往回看的窗口）。
const int _kSecondaryLookBackMs = 20000;

/// 主字幕 [cue] 那一刻显示的副字幕，拼成一行；没有返回空串。
///
/// 判据是时间重叠至少占较短一方的一半：两条轨的起止常差几百毫秒，只看「有没有重叠」
/// 会把上一句 / 下一句的尾巴也带进来。[secondary] 按起点升序，[secondaryShiftMs] 是把
/// 副字幕时间挪到主字幕时间轴要加的量（两条轨各自调过轴时不为 0）。
String subtitleBrowserSecondaryText(
  AudioCue cue,
  List<AudioCue> secondary, {
  int secondaryShiftMs = 0,
}) {
  if (secondary.isEmpty) return '';
  final int from = cue.startMs - _kSecondaryLookBackMs;
  int low = 0;
  int high = secondary.length;
  while (low < high) {
    final int mid = (low + high) >> 1;
    if (secondary[mid].startMs + secondaryShiftMs < from) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  final List<String> lines = <String>[];
  for (int i = low; i < secondary.length; i++) {
    final AudioCue other = secondary[i];
    final int start = other.startMs + secondaryShiftMs;
    if (start >= cue.endMs) break;
    if (other.isRenderOnly) continue;
    final int end = other.endMs + secondaryShiftMs;
    final int overlap = math.min(end, cue.endMs) - math.max(start, cue.startMs);
    final int shorter = math.min(end - start, cue.endMs - cue.startMs);
    if (overlap <= 0 || overlap * 2 < shorter) continue;
    final String text = other.text.trim();
    if (text.isNotEmpty && !lines.contains(text)) lines.add(text);
  }
  return lines.join(' ');
}
