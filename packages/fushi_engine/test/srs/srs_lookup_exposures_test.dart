// 「看到了、没查」的推导（srs_lookup_exposures.dart）：只认读到过的、切得准的、本来就学过的词。
import 'package:fushi_dictionary/fushi_dictionary_core.dart' show LemmaToken;
import 'package:fushi_engine/srs/srs_lookup_events.dart';
import 'package:fushi_engine/srs/srs_lookup_exposures.dart';
import 'package:test/test.dart';

const String kText = '犬が鯨を食べた夜';
const List<LemmaToken> kTokens = <LemmaToken>[
  (start: 0, length: 1, lemmas: <String>['犬']),
  (start: 1, length: 1, lemmas: <String>['が']),
  (start: 2, length: 1, lemmas: <String>['鯨']),
  (start: 3, length: 1, lemmas: <String>['を', 'お']),
  (start: 4, length: 3, lemmas: <String>['食べる']),
  (start: 7, length: 1, lemmas: <String>['夜']),
];

int _n = 0;

SrsLookupEvent _look(
  int atMs,
  String word, {
  int? offset,
  String? sentence = kText,
  List<SrsLookupKey> candidates = const <SrsLookupKey>[],
}) => SrsLookupEvent(
  id: 'e${_n++}',
  atMs: atMs,
  headword: word,
  reading: '',
  keySource: SrsLookupKeySource.local,
  source: SrsLookupSource.reader,
  dwellMs: 1,
  candidates: candidates,
  context: sentence == null
      ? null
      : SrsLookupContext(sentence: sentence, offset: offset),
);

SrsLookupExposures _infer(
  List<SrsLookupEvent> events, {
  Set<String> cards = const <String>{'犬', 'を', '鯨', '夜', '食べる'},
}) => inferSrsLookupExposures(
  events,
  tokensOf: const <String, List<LemmaToken>>{kText: kTokens},
  cardWords: cards,
);

List<String> _words(SrsLookupExposures e) => <String>[
  for (final ({String word, int atMs}) u in e.unlooked) u.word,
];

void main() {
  test('只取查到的那个词之前、学过、切得唯一的词；后面的没读到不算', () {
    final SrsLookupExposures e = _infer(<SrsLookupEvent>[
      _look(1000, '食べる', offset: 4),
    ]);
    // が 没学过；を 有两个原形；夜 在查的词后面。
    expect(_words(e), <String>['犬', '鯨']);
    expect((e.sentences, e.checked, e.agreed), (1, 1, 1));
  });

  test('同一次阅读里查过的词都不算没查；隔久了重读是另一次', () {
    final SrsLookupExposures once = _infer(<SrsLookupEvent>[
      _look(1000, '鯨', offset: 2),
      _look(2000, '食べる', offset: 4),
    ]);
    expect(_words(once), <String>['犬']);
    expect(once.sentences, 1);

    final SrsLookupExposures twice = _infer(<SrsLookupEvent>[
      _look(1000, '鯨', offset: 2),
      _look(1000 + 2 * kSrsExposureGapMs, '食べる', offset: 4),
    ]);
    expect(_words(twice), <String>['犬', '犬', '鯨']);
    expect(twice.sentences, 2);
  });

  test('没有卡、但以前查过的词算学过；同一刻或之后才第一次查的不算', () {
    expect(
      _words(
        _infer(<SrsLookupEvent>[
          _look(1, '犬', sentence: null),
          _look(1000, '食べる', offset: 4),
          _look(9000, '鯨', sentence: null),
        ], cards: const <String>{}),
      ),
      <String>['犬'],
    );
  });

  test('不知道查的是句中哪一处：整句不用；切错时如实记成不一致', () {
    expect(_infer(<SrsLookupEvent>[_look(1000, '食べる')]).sentences, 0);
    final SrsLookupExposures wrong = _infer(<SrsLookupEvent>[
      _look(1000, '鯨を', offset: 2),
    ]);
    expect((wrong.checked, wrong.agreed), (1, 0));
  });
}
