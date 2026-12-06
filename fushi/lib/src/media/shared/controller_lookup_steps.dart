import 'package:characters/characters.dart';
import 'package:fushi/src/media/video/subtitle_word_sweep.dart';

/// Pure cursor steps of the controller lookup mode (S6 of the dual-screen
/// companion) for pages whose cursor is a logical position in a line of text
/// (manga OCR blocks, music lyric lines). Word steps reuse the subtitle word
/// sweep tokenizer ([buildSubtitleSweepTokens]) so every page splits words the
/// same way; offsets are UTF-16 code units, steps never land inside a
/// grapheme.

/// UTF-16 start offset of every grapheme in [text].
List<int> controllerLookupGraphemeStarts(String text) {
  final List<int> starts = <int>[];
  int at = 0;
  for (final String g in text.characters) {
    starts.add(at);
    at += g.length;
  }
  return starts;
}

/// The cursor [at] (UTF-16) moved one grapheme in [dir] (+1 / -1), clamped to
/// the first / last grapheme. Returns [at] unchanged on empty text.
int controllerLookupCharStep(String text, int at, int dir) {
  final List<int> starts = controllerLookupGraphemeStarts(text);
  if (starts.isEmpty) return at;
  int index = starts.lastIndexWhere((int s) => s <= at);
  if (index < 0) index = 0;
  return starts[(index + dir).clamp(0, starts.length - 1)];
}

/// The cursor [at] (UTF-16) moved to the start of the next (+1) / previous
/// (-1) word. Back from inside a word goes to that word's start first. Null at
/// the first / last word (the caller keeps the cursor; line steps change
/// lines). [words] is [text]'s split (`await TokenizationService.words(text)`
/// before the step; see [buildSubtitleSweepTokens]).
int? controllerLookupWordStep(
  String text,
  int at,
  int dir, {
  required List<String> words,
}) {
  if (text.isEmpty) return null;
  final List<int> graphemes = controllerLookupGraphemeStarts(text);
  final List<int> starts = <int>[
    for (final SubtitleSweepToken t in buildSubtitleSweepTokens(
      text,
      words: words,
    ))
      if (t.graphemeStart < graphemes.length) graphemes[t.graphemeStart],
  ];
  if (dir > 0) {
    for (final int s in starts) {
      if (s > at) return s;
    }
    return null;
  }
  for (final int s in starts.reversed) {
    if (s < at) return s;
  }
  return null;
}

/// A letter or digit: a sweep token holding none (whitespace, punctuation,
/// symbols only) is not a word a step entering a block lands on.
final RegExp _wordChar = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// Where a word step that left its block lands in the block it entered: the
/// cursor [at] (UTF-16) is on the entered block's first character (moving
/// forward, [dir] > 0) or its last character (moving back, [dir] < 0), and the
/// step goes on to that block's first word start at or after [at] (forward) /
/// last word start at or before [at] (back). Words are the sweep tokens
/// ([buildSubtitleSweepTokens], the same split as [controllerLookupWordStep])
/// that hold a letter or digit: a block opening with whitespace / punctuation
/// (「, ……) lands on its first real word. Null when the block has no such word
/// on that side. [words] is [text]'s split (as for [controllerLookupWordStep]).
int? controllerLookupBlockEntryWord(
  String text,
  int at,
  int dir, {
  required List<String> words,
}) {
  if (text.isEmpty) return null;
  final List<int> graphemes = controllerLookupGraphemeStarts(text);
  final List<int> starts = <int>[
    for (final SubtitleSweepToken t in buildSubtitleSweepTokens(
      text,
      words: words,
    ))
      if (t.graphemeStart < graphemes.length && _wordChar.hasMatch(t.word))
        graphemes[t.graphemeStart],
  ];
  if (dir > 0) {
    for (final int s in starts) {
      if (s >= at) return s;
    }
    return null;
  }
  for (final int s in starts.reversed) {
    if (s <= at) return s;
  }
  return null;
}

/// One character of a subtitle caret registry, as the word step needs it:
/// the sentence it belongs to, its grapheme index there, and its cue (two
/// cues can carry the same sentence text).
typedef ControllerLookupSubtitleChar = ({
  String sentence,
  int graphemeIndex,
  Object cue,
});

/// Video subtitle caret word step: the registry entry of the first character
/// of the next (+1) / previous (-1) word in the sentence of entry [current].
/// Null when the step cannot be made by word (no hit, the sentence has no
/// words, the target is not in the registry): the caller falls back to a
/// character step. -1 when the cursor is already at the first / last word
/// (stays put; line steps change cues). [sentence] / [words] are the sentence
/// the caller tokenized for entry [current] and its split: a cursor that moved
/// to another sentence meanwhile makes no word step (null).
int? controllerLookupSubtitleWordEntry({
  required int current,
  required int dir,
  required int entryCount,
  required ControllerLookupSubtitleChar? Function(int entry) charAt,
  required String sentence,
  required List<String> words,
}) {
  final ControllerLookupSubtitleChar? hit = charAt(current);
  if (hit == null || hit.sentence.isEmpty || hit.sentence != sentence) {
    return null;
  }
  final List<int> graphemes = controllerLookupGraphemeStarts(hit.sentence);
  if (hit.graphemeIndex < 0 || hit.graphemeIndex >= graphemes.length) {
    return null;
  }
  final int? target = controllerLookupWordStep(
    hit.sentence,
    graphemes[hit.graphemeIndex],
    dir,
    words: words,
  );
  if (target == null) return -1;
  final int targetGrapheme = graphemes.indexOf(target);
  for (int i = 0; i < entryCount; i++) {
    final ControllerLookupSubtitleChar? c = charAt(i);
    if (c != null &&
        identical(c.cue, hit.cue) &&
        c.sentence == hit.sentence &&
        c.graphemeIndex == targetGrapheme) {
      return i;
    }
  }
  return null;
}
