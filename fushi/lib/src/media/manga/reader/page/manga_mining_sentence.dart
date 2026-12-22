import 'package:fushi/src/lookup/sentence_extraction.dart'
    show kSentenceDelimiters, kTrailingSentenceChars, sentenceBoundsAt;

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
/// [tapOffset] 是被点字在 [groupText] 里的起点（UTF-16），句子边界只由它定：选词回传的
/// `text` 是从点按处往后扫的一整段查询文本，不是命中的词，拿它的长度当词尾会越过半角
/// `!` `?` 取到下一句（BUG-6305）。[tapOffset] 为 null（块没有字格 / 注音块 / 旧
/// payload）、[scope] 为 [MangaMiningSentenceScope.whole] 时保持整句。句读表与小说阅读器、
/// 查词页同一份（`sentenceBoundsAt`）。
MangaMiningSentence cutMangaMiningSentence(
  String groupText,
  int? tapOffset,
  MangaMiningSentenceScope scope,
) {
  if (scope == MangaMiningSentenceScope.whole ||
      tapOffset == null ||
      tapOffset < 0 ||
      tapOffset >= groupText.length) {
    return (sentence: groupText, offset: tapOffset ?? 0);
  }
  int start = sentenceBoundsAt(groupText, tapOffset, tapOffset).start;
  int end = _sentenceEndFrom(groupText, tapOffset);
  if (scope == MangaMiningSentenceScope.neighbors) {
    if (start > 0) {
      int anchor = start - 1;
      while (anchor > 0 && _isSentenceTail(groupText[anchor])) {
        anchor--;
      }
      start = sentenceBoundsAt(groupText, anchor, anchor).start;
    }
    if (end < groupText.length) {
      end = _sentenceEndFrom(groupText, end);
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

/// 从 [from] 往后的句尾：气泡里常见的连用句末标点（`!?`、`...`）整串归这一句，不只取
/// 第一个。
int _sentenceEndFrom(String text, int from) {
  int end = sentenceBoundsAt(text, from, from).end;
  while (end < text.length && _isSentenceTail(text[end])) {
    end++;
  }
  return end;
}

bool _isSentenceTail(String char) =>
    kSentenceDelimiters.contains(char) || kTrailingSentenceChars.contains(char);
