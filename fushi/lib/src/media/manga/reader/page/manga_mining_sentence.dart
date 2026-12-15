import 'package:fushi/src/lookup/sentence_extraction.dart'
    show previousSentenceStart, sentenceBoundsAt;

/// 漫画制卡例句截取范围。
///
/// 扫描件 / 整页 OCR 常把一整段识别成一个块，整句分组文本（`data-manga-sentence`）
/// 就是整段；制卡默认只取含被点字的那一句。偏好键 `manga_mining_sentence_scope` 存
/// [key]。
enum MangaMiningSentenceScope {
  /// 含被点字的那一句。
  sentence('sentence'),

  /// 含被点字的那一句 + 前后各一句。
  neighbors('neighbors'),

  /// 整个分组文本（旧行为）。
  whole('whole');

  const MangaMiningSentenceScope(this.key);

  final String key;

  /// 未知 / 旧键回默认 [sentence]。
  static MangaMiningSentenceScope fromKey(String? key) =>
      MangaMiningSentenceScope.values.firstWhere(
        (MangaMiningSentenceScope s) => s.key == key,
        orElse: () => MangaMiningSentenceScope.sentence,
      );
}

/// 一次制卡截出的例句，以及被点字在其中的 UTF-16 起点 [offset]。
typedef MangaMiningSentence = ({String sentence, int offset});

/// 把漫画整句分组文本 [groupText] 按 [scope] 截成制卡例句。
///
/// [tapOffset] / [tapLength] 是被点词在 [groupText] 里的区间（UTF-16）。[tapOffset] 为
/// null（块没有字格 / 注音块 / 旧 payload）、[scope] 为 [MangaMiningSentenceScope.whole]
/// 时保持整句。句读表与小说阅读器、查词页同一份（`sentenceBoundsAt`）。
MangaMiningSentence cutMangaMiningSentence(
  String groupText,
  int? tapOffset,
  int tapLength,
  MangaMiningSentenceScope scope,
) {
  if (scope == MangaMiningSentenceScope.whole ||
      tapOffset == null ||
      tapOffset < 0 ||
      tapOffset >= groupText.length) {
    return (sentence: groupText, offset: tapOffset ?? 0);
  }
  final int tapEnd = (tapOffset + tapLength).clamp(tapOffset, groupText.length);
  final ({int start, int end}) own = sentenceBoundsAt(
    groupText,
    tapOffset,
    tapEnd,
  );
  int start = own.start;
  int end = own.end;
  if (scope == MangaMiningSentenceScope.neighbors) {
    if (start > 0) {
      start = previousSentenceStart(groupText, start);
    }
    if (end < groupText.length) {
      end = sentenceBoundsAt(groupText, end, end).end;
    }
  }
  final String raw = groupText.substring(start, end);
  final String trimmed = raw.trim();
  final int lead = raw.length - raw.trimLeft().length;
  if (trimmed.isEmpty) {
    return (sentence: groupText, offset: tapOffset);
  }
  return (
    sentence: trimmed,
    offset: (tapOffset - start - lead).clamp(0, trimmed.length),
  );
}
