import 'package:fushi_dictionary/fushi_dictionary_core.dart' show LemmaToken;
import 'package:fushi_engine/srs/srs_lookup_events.dart';

/// 「看到了、没查」：从查过词的句子里推出用户读过却没查的词（spec
/// `docs/specs/2026-12-11-srs-rwkv-content-lookup.md`「看到没查」）。
///
/// 查了的词是用户自己点的；没查的词要靠自动切词，切错一次就是一条假的「认识」。所以宁缺毋滥，一个词要同时满足：
/// - 它在这一句里查过的**最靠后**那个词之前——查到那里说明读到了那里，后面读没读不知道；
/// - 不碰任何一个查过的词；
/// - 切词只给出一个原形（歧义词形不猜）；
/// - 用户已有这个词的卡，或在这之前查过它（不相干的词没查什么也说明不了）；
/// - 这一句里没有哪次查词查的就是它。
///
/// 切词靠不靠得住不凭感觉：用户实际点的位置就是现成的标准答案，[SrsLookupExposures.checked] /
/// [SrsLookupExposures.agreed] 是「自动切词在那个位置给出的正是用户查到的词」的比例。
///
/// 只读推导、不落库：规则改了，历史重新算一遍就行。
final class SrsLookupExposures {
  const SrsLookupExposures({
    required this.unlooked,
    required this.sentences,
    required this.checked,
    required this.agreed,
  });

  /// 看到没查的词，按时刻。
  final List<({String word, int atMs})> unlooked;

  /// 用得上的句子数（同一句短时间内查几个词算一句）。
  final int sentences;

  /// 拿来核对切词的查词数。
  final int checked;

  /// 其中自动切词与用户查到的词一致的条数。
  final int agreed;
}

/// 同一句相隔多久以内的查词算同一次阅读。
const int kSrsExposureGapMs = 30 * 60 * 1000;

/// 见 [SrsLookupExposures]。[events] 按时刻升序、带原句；[tokensOf] 是原句 → 词元（没有的句子跳过）；
/// [cardWords] 是有卡的词头。
SrsLookupExposures inferSrsLookupExposures(
  List<SrsLookupEvent> events, {
  required Map<String, List<LemmaToken>> tokensOf,
  required Set<String> cardWords,
}) {
  final Map<String, List<SrsLookupEvent>> open =
      <String, List<SrsLookupEvent>>{};
  final List<List<SrsLookupEvent>> readings = <List<SrsLookupEvent>>[];
  final Map<String, int> firstLooked = <String, int>{};
  for (final SrsLookupEvent e in events) {
    firstLooked.putIfAbsent(e.headword, () => e.atMs);
    final String? sentence = e.context?.sentence;
    if (sentence == null || !tokensOf.containsKey(sentence)) continue;
    final List<SrsLookupEvent>? last = open[sentence];
    if (last != null && e.atMs - last.last.atMs <= kSrsExposureGapMs) {
      last.add(e);
    } else {
      readings.add(open[sentence] = <SrsLookupEvent>[e]);
    }
  }

  final List<({String word, int atMs})> unlooked =
      <({String word, int atMs})>[];
  int sentences = 0;
  int checked = 0;
  int agreed = 0;
  for (final List<SrsLookupEvent> reading in readings) {
    final List<LemmaToken> tokens = tokensOf[reading.first.context!.sentence]!;
    final List<({int start, int end})> looked = <({int start, int end})>[];
    final Set<String> lookedWords = <String>{};
    bool located = true;
    for (final SrsLookupEvent e in reading) {
      lookedWords
        ..add(e.headword)
        ..addAll(e.candidates.map((SrsLookupKey k) => k.headword));
      final int? at = e.context!.offset;
      if (at == null) {
        // 句里不止一处，不知道查的是哪一处：读到哪里、该避开哪里都说不准。
        located = false;
        continue;
      }
      looked.add((start: at, end: at + e.headword.length));
      checked++;
      final Iterable<LemmaToken> here = tokens.where(
        (LemmaToken t) => t.start == at,
      );
      if (here.any(
        (LemmaToken t) =>
            t.lemmas.contains(e.headword) || t.lemmas.contains(e.reading),
      )) {
        agreed++;
      }
    }
    if (!located) continue;
    sentences++;
    final int readTo = looked
        .map((({int start, int end}) s) => s.start)
        .reduce((int a, int b) => a > b ? a : b);
    final int atMs = reading.first.atMs;
    final Set<String> seen = <String>{};
    for (final LemmaToken t in tokens) {
      final int end = t.start + t.length;
      if (end > readTo || t.lemmas.length != 1) continue;
      final String word = t.lemmas.single;
      if (lookedWords.contains(word) ||
          looked.any(
            (({int start, int end}) s) => t.start < s.end && s.start < end,
          )) {
        continue;
      }
      final int? first = firstLooked[word];
      final bool known =
          cardWords.contains(word) || (first != null && first < atMs);
      if (known && seen.add(word)) unlooked.add((word: word, atMs: atMs));
    }
  }
  unlooked.sort(
    (({String word, int atMs}) a, ({String word, int atMs}) b) =>
        a.atMs.compareTo(b.atMs),
  );
  return SrsLookupExposures(
    unlooked: unlooked,
    sentences: sentences,
    checked: checked,
    agreed: agreed,
  );
}
