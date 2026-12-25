import 'package:characters/characters.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';

/// 查询串清洗 / 振假名对齐 / 单汉字判定：app 与服务端共用的唯一一份
/// （`lookup_text.dart`），以及管线入口 [prepareLookupText]。
void main() {
  group('normalizeLookupTerm', () {
    test('换行折空格 → emoji 换空格 → 首尾标点剥离 → 孤立代理项换空格', () {
      expect(normalizeLookupTerm('「食べた」'), '食べた');
      expect(normalizeLookupTerm('食べ\nた'), '食べ た');
      expect(normalizeLookupTerm('食😀べた'), '食 べた');
      expect(normalizeLookupTerm('食べた。、'), '食べた');
      expect(normalizeLookupTerm('食\uD83Dべ'), '食 べ');
      expect(normalizeLookupTerm('（「」）'), '');
    });

    test('句中的标点不动', () {
      expect(normalizeLookupTerm('食べ、た'), '食べ、た');
    });

    // 词典把缩写连句点一起收成词头（Ph.D. / U.S. / Calif.），句尾那个点剥掉后引擎的
    // 候选前缀里再也没有它。同 Yomitan：紧贴字母的那一个句尾点留给引擎。
    test('abbreviation period: 紧贴拉丁 / 希腊 / 西里尔字母的那一个句尾 . 留给引擎', () {
      expect(normalizeLookupTerm('Ph.D.'), 'Ph.D.');
      expect(normalizeLookupTerm('U.S.'), 'U.S.');
      expect(normalizeLookupTerm('e.g.'), 'e.g.');
      expect(normalizeLookupTerm('т.д.'), 'т.д.');
      expect(normalizeLookupTerm('Calif.'), 'Calif.');
      expect(normalizeLookupTerm('Mr.'), 'Mr.');
      expect(normalizeLookupTerm('dog.'), 'dog.');
      // 点之后还有别的句尾标点 / 外面包着括号引号：只留紧贴字母的那一个点。
      expect(normalizeLookupTerm('(Ph.D.)'), 'Ph.D.');
      expect(normalizeLookupTerm('“e.g.,”'), 'e.g.');
      expect(normalizeLookupTerm('etc...'), 'etc.');
      // 不是紧贴字母的点照旧剥：数字、日文、本来就是别的标点。
      expect(normalizeLookupTerm('3.14.'), '3.14');
      expect(normalizeLookupTerm('食べた.'), '食べた');
      expect(normalizeLookupTerm('dog!'), 'dog');
      expect(normalizeLookupTerm('dog,.'), 'dog');
      expect(normalizeLookupTerm('...'), '');
    });

    test('lookupDisplayTerm: 句尾点只在最长匹配用上它时留在显示 / 历史里', () {
      const List<String> none = <String>[];
      // 没有整串匹配（Yomitan 的 dog. 只匹配到前缀 dog）：去点。
      expect(lookupDisplayTerm('dog.', fullMatchHeadwords: none), 'dog');
      expect(lookupDisplayTerm('Mr.', fullMatchHeadwords: none), 'Mr');
      // StripKey 整串命中的词头恰是去点后的 body（不分大小写）：句点没参与匹配，去点。
      expect(
        lookupDisplayTerm('dog.', fullMatchHeadwords: <String>['dog']),
        'dog',
      );
      expect(
        lookupDisplayTerm('Dog.', fullMatchHeadwords: <String>['dog']),
        'Dog',
      );
      // 词头本身带点：原样。
      expect(
        lookupDisplayTerm('Calif.', fullMatchHeadwords: <String>['Calif.']),
        'Calif.',
      );
      expect(
        lookupDisplayTerm(
          'Ph.D.',
          fullMatchHeadwords: <String>['PhD', ', Ph.D.'],
        ),
        'Ph.D.',
      );
      // StripKey 词典只收了无点的 US：U.S. 整串命中它，句点是这次匹配的一部分——
      // 不剥成两头不靠的 U.S。
      expect(
        lookupDisplayTerm('U.S.', fullMatchHeadwords: <String>['US']),
        'U.S.',
      );
      // 同时有词头恰是 body 的结果与用上句点的结果：保留。
      expect(
        lookupDisplayTerm('dog.', fullMatchHeadwords: <String>['dog', 'dog.']),
        'dog.',
      );
      // 不是缩写点的情形原样。
      expect(lookupDisplayTerm('dog', fullMatchHeadwords: none), 'dog');
      expect(lookupDisplayTerm('3.', fullMatchHeadwords: none), '3.');
      expect(lookupDisplayTerm('.', fullMatchHeadwords: none), '.');
    });

    test('句尾缩写点的字母集与取词脚本同一个（亚美尼亚 / 希伯来 / 阿拉伯 / 天城文 / 格鲁吉亚也算）', () {
      expect(normalizeLookupTerm('Հ.Հ.'), 'Հ.Հ.');
      expect(normalizeLookupTerm('שלום.'), 'שלום.');
      expect(normalizeLookupTerm('ქ.'), 'ქ.');
      expect(normalizeLookupTerm('किताबें।'), 'किताबें');
      expect(normalizeLookupTerm('शांति॥'), 'शांति');
      expect(normalizeLookupTerm('«हिन्दी»'), 'हिन्दी');
      expect(normalizeLookupTerm('डॉ.'), 'डॉ.');
      expect(
        lookupDisplayTerm('ქ.', fullMatchHeadwords: const <String>[]),
        'ქ',
      );
      expect(
        lookupDisplayTerm('डॉ.', fullMatchHeadwords: const <String>[]),
        'डॉ',
      );
    });

    test('超长输入按字素簇截断，不切碎代理对 / 组合序列', () {
      // 👨‍👩‍👧 是一个字素簇、8 个码元；清洗前截断按簇数，上限处不会落在簇中间。
      const String family = '\u{1F468}‍\u{1F469}‍\u{1F467}';
      final String long = '字' * (kMaxLookupInputChars - 1) + family + '尾' * 50;
      final String cut = long.characters.take(kMaxLookupInputChars).toString();
      expect(cut.endsWith(family), isTrue);
      // 截断后才清洗：尾巴的 50 个字一个都不剩。
      expect(normalizeLookupTerm(long).contains('尾'), isFalse);
      expect(
        normalizeLookupTerm('字' * (kMaxLookupInputChars + 50)).length,
        kMaxLookupInputChars,
      );
      // 扩展区汉字（代理对）：按码元数会在 1000 个字处截断，按簇数整串保留。
      final String astral = '\u{20000}' * (kMaxLookupInputChars - 10);
      expect(normalizeLookupTerm(astral), astral);
    });
  });

  group('alignLookupRubySpans', () {
    const List<FushiRubySpan> spans = <FushiRubySpan>[
      FushiRubySpan(start: 1, end: 2, reading: 'せわ'),
    ];

    test('句首被剥掉的标点长度从区间里减掉', () {
      expect(
        alignLookupRubySpans(
          raw: '「忙しい」',
          normalized: normalizeLookupTerm('「忙しい」'),
          spans: spans,
        ),
        <FushiRubySpan>[const FushiRubySpan(start: 0, end: 1, reading: 'せわ')],
      );
    });

    test('清洗后基字对不上的段丢弃（宁可不用也不错配）', () {
      expect(
        alignLookupRubySpans(
          raw: '😀忙',
          normalized: normalizeLookupTerm('😀忙'),
          spans: const <FushiRubySpan>[
            FushiRubySpan(start: 2, end: 3, reading: 'せわ'),
          ],
        ),
        isEmpty,
      );
    });

    test('空区间原样返回', () {
      const List<FushiRubySpan> none = <FushiRubySpan>[];
      expect(
        identical(
          alignLookupRubySpans(raw: 'a', normalized: 'a', spans: none),
          none,
        ),
        isTrue,
      );
    });
  });

  group('isSingleKanji', () {
    test('恰好一个汉字（扩展区代理对算一个字）', () {
      expect(isSingleKanji('猫'), isTrue);
      expect(isSingleKanji('\u{20000}'), isTrue);
      expect(isSingleKanji('猫猫'), isFalse);
      expect(isSingleKanji('ね'), isFalse);
      expect(isSingleKanji('a'), isFalse);
      expect(isSingleKanji(''), isFalse);
    });
  });

  group('prepareLookupText（管线入口）', () {
    test('清洗与对齐一次做完；清洗后为空报告 isBlank', () {
      final PreparedLookupText text = prepareLookupText(
        '「忙しい」',
        rubySpans: const <FushiRubySpan>[
          FushiRubySpan(start: 1, end: 2, reading: 'せわ'),
        ],
      );
      expect(text.term, '忙しい');
      expect(text.rubySpans, <FushiRubySpan>[
        const FushiRubySpan(start: 0, end: 1, reading: 'せわ'),
      ]);
      expect(text.isBlank, isFalse);
      expect(prepareLookupText('「」').isBlank, isTrue);
      expect(prepareLookupText(' \n ').isBlank, isTrue);
    });
  });

  group('DictionarySelection.forRequester', () {
    const DictionarySelection host = DictionarySelection(
      hiddenDictionaryNames: <String>{'C', 'Freq'},
      termDictionaryOrder: <String>['A', 'B', 'C'],
      hasChineseTermDictionary: true,
      kanjiDictionaryNames: <String>{'KANJIDIC'},
    );

    test('排除只认请求方；请求方顺序在前、其余按 host 顺序；汉字剔除 = 排除 ∩ 纯汉字词典', () {
      final DictionarySelection s = host.forRequester(
        excluded: const <String>{'B', 'KANJIDIC', 'Elsewhere'},
        order: const <String>['C', 'Unknown', 'A', 'C'],
      );
      expect(s.termDictionaryOrder, <String>['C', 'A', 'B']);
      expect(s.hiddenDictionaryNames, <String>{'B', 'KANJIDIC', 'Elsewhere'});
      expect(s.hiddenKanjiDictionaryNames, <String>{'KANJIDIC'});
      expect(s.kanjiDictionaryNames, host.kanjiDictionaryNames);
      expect(s.hasChineseTermDictionary, isTrue);
      expect(s.fingerprint, isNot(host.fingerprint));
    });

    test('指纹只看内容：同内容同指纹，汉字剔除名单不同则不同', () {
      const DictionarySelection a = DictionarySelection(
        hiddenDictionaryNames: <String>{'X', 'Y'},
        termDictionaryOrder: <String>['A'],
      );
      const DictionarySelection b = DictionarySelection(
        hiddenDictionaryNames: <String>{'Y', 'X'},
        termDictionaryOrder: <String>['A'],
      );
      const DictionarySelection c = DictionarySelection(
        hiddenDictionaryNames: <String>{'Y', 'X'},
        termDictionaryOrder: <String>['A'],
        hiddenKanjiDictionaryNames: <String>{'X'},
      );
      expect(a.fingerprint, b.fingerprint);
      expect(a.fingerprint, isNot(c.fingerprint));
    });
  });

  group('频率 / 音调按排除名单摘（LookupDocument.withoutDictionaries）', () {
    FushiLookupResult row() => FushiLookupResult(
      matched: '猫',
      deinflected: '猫',
      trace: const <FushiTransformGroup>[],
      preprocessorSteps: 0,
      term: FushiTermResult(
        expression: '猫',
        reading: 'ねこ',
        rules: '',
        glossaries: const <FushiGlossaryEntry>[
          FushiGlossaryEntry(
            dictName: 'D',
            glossary: 'cat',
            definitionTags: '',
            termTags: '',
          ),
        ],
        frequencies: const <FushiFrequencyEntry>[
          FushiFrequencyEntry(
            dictName: 'FreqA',
            frequencies: <FushiFrequency>[],
          ),
          FushiFrequencyEntry(
            dictName: 'FreqB',
            frequencies: <FushiFrequency>[],
          ),
        ],
        pitches: const <FushiPitchEntry>[
          FushiPitchEntry(
            dictName: 'PitchA',
            pitchPositions: <int>[0],
            transcriptions: <String>[],
          ),
        ],
      ),
    );

    LookupDocument doc() => buildLookupDocument(
      results: <FushiLookupResult>[row()],
      maximumTerms: 10,
      dictionaryOrder: const <String>[],
    );

    test('排除词典的频率 / 音调条目剔掉（词头并集与结果行上都剔），其余保留', () {
      final LookupDocument out = doc().withoutDictionaries(
        hidden: const <String>{'FreqA', 'PitchA'},
      );
      expect(out.headwords, hasLength(1));
      expect(out.headwords.single.glossaries.single.dictionary, 'D');
      for (final LookupHeadword h in out.headwords) {
        expect(
          h.frequencies.map((FushiFrequencyEntry f) => f.dictName),
          <String>['FreqB'],
        );
        expect(h.pitches, isEmpty);
        expect(
          h.head.frequencies.map((FushiFrequencyEntry f) => f.dictName),
          <String>['FreqB'],
        );
        expect(h.head.pitches, isEmpty);
      }
    });

    test('没有要剔的就原样返回同一份文档', () {
      final LookupDocument input = doc();
      expect(
        identical(input.withoutDictionaries(hidden: <String>{}), input),
        isTrue,
      );
      expect(
        identical(input.withoutDictionaries(hidden: <String>{'X'}), input),
        isTrue,
      );
    });
  });
}
