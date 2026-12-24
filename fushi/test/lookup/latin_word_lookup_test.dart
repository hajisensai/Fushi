import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/latin_word_lookup.dart';

/// BUG-2847：悬浮球查词（截屏识字 / 剪贴板 / 悬浮字幕）取词未适配英语。
void main() {
  /// 假分词器：记下起点，按「从起点起的最长前缀 ∈ [dict]」回报，否则单个字。
  ({
    List<int> starts,
    Future<String> Function({required String text, required int index}) scan,
  })
  fakeScanner(Set<String> dict) {
    final List<int> starts = <int>[];
    Future<String> scan({required String text, required int index}) async {
      starts.add(index);
      final String rest = text.substring(index);
      for (int len = rest.length; len > 0; len--) {
        if (dict.contains(rest.substring(0, len))) {
          return rest.substring(0, len);
        }
      }
      return text[index];
    }

    return (starts: starts, scan: scan);
  }

  test('点英文单词中间的字母：从词首起查', () async {
    final fake = fakeScanner(<String>{'world'});
    expect(
      await lookupWordAtIndex('hello world', 8, wordFromIndex: fake.scan),
      'world',
    );
    expect(fake.starts, <int>[6]);
  });

  test('词典没有这个词：用整个单词，不退化成单个字母', () async {
    final fake = fakeScanner(<String>{});
    expect(
      await lookupWordAtIndex('hello world', 8, wordFromIndex: fake.scan),
      'world',
    );
  });

  test('匹配到短语时用短语', () async {
    final fake = fakeScanner(<String>{'look forward to', 'look'});
    expect(
      await lookupWordAtIndex(
        'I look forward to it',
        3,
        wordFromIndex: fake.scan,
      ),
      'look forward to',
    );
  });

  test('重音字母（含 NFD 组合符）算同一个词', () async {
    final fake = fakeScanner(<String>{});
    expect(
      await lookupWordAtIndex('un café noir', 6, wordFromIndex: fake.scan),
      'café',
    );
    const String nfd = 'un café noir';
    expect(await lookupWordAtIndex(nfd, 4, wordFromIndex: fake.scan), 'café');
  });

  test('日文：起点就是被点的字，原样交给分词器', () async {
    final fake = fakeScanner(<String>{'晴れ'});
    expect(await lookupWordAtIndex('今日は晴れ', 3, wordFromIndex: fake.scan), '晴れ');
    expect(fake.starts, <int>[3]);
  });

  test('英日混排：日文后紧跟的英文词首不越过日文', () async {
    final fake = fakeScanner(<String>{});
    expect(
      await lookupWordAtIndex('これはapple', 5, wordFromIndex: fake.scan),
      'apple',
    );
  });

  // BUG-6169：点英语缩合形撇号后半截，从整个缩合形起查；法语省音的实词后半截不退。
  test('点 don’t 的 t / it’s 的 s：从整个缩合形起查', () async {
    final fake = fakeScanner(<String>{'don’t', "it's"});
    expect(
      await lookupWordAtIndex('I don’t know', 6, wordFromIndex: fake.scan),
      'don’t',
    );
    expect(fake.starts, <int>[2]);
    expect(
      await lookupWordAtIndex("it's fine", 3, wordFromIndex: fake.scan),
      "it's",
    );
    expect(latinWordRangeAt('they’re here', 6), (start: 0, end: 7));
    expect(latinWordRangeAt('you shouldn’t’ve gone', 15)?.start, 4);
  });

  test('法语省音（l’homme）点后半截仍从被点的词起查', () async {
    expect(latinWordRangeAt('l’homme est', 3), (start: 2, end: 7));
    expect(latinWordRangeAt('dell’arte', 6), (start: 5, end: 9));
    // 撇号前不是字母（引号起头）不退。
    expect(latinWordRangeAt('say ’s ok', 5), (start: 5, end: 6));
  });

  test('天城文（印地语）：点词中辅音 / matra / halant 均回退到词首，遇 danda 停止', () async {
    const String line = 'वह किताबें पढ़ता है।';
    final int wordStart = line.indexOf('किताबें');
    final int matraIdx = line.indexOf('े');
    final fake = fakeScanner(<String>{'किताबें'});
    expect(
      await lookupWordAtIndex(line, matraIdx, wordFromIndex: fake.scan),
      'किताबें',
    );
    expect(fake.starts, <int>[wordStart]);

    // 点 halant（्）：回退到 हिन्दी 词首
    const String conjunct = 'मैं हिन्दी पढ़ता हूँ।';
    final int hiStart = conjunct.indexOf('हिन्दी');
    final int halantIdx = conjunct.indexOf('्');
    expect(latinWordRangeAt(conjunct, halantIdx), (
      start: hiStart,
      end: hiStart + 'हिन्दी'.length,
    ));

    // 多词复合动词命中时取整条短语
    final fakeConj = fakeScanner(<String>{'शुरू किया', 'शुरू'});
    expect(
      await lookupWordAtIndex(
        'उसने शुरू किया।',
        'उसने शु'.length,
        wordFromIndex: fakeConj.scan,
      ),
      'शुरू किया',
    );

    // 词内 ZWJ / ZWNJ 不断词；danda । 不算词内字符
    const String withZwj = 'यह क\u094D\u200Dष है।';
    expect(latinWordRangeAt(withZwj, withZwj.indexOf('ष')), (
      start: withZwj.indexOf('क'),
      end: withZwj.indexOf('ष') + 1,
    ));
    expect(latinWordRangeAt(line, line.indexOf('।')), isNull);
    expect(isLatinWordGrapheme('।'), isFalse);
    expect(isLatinWordGrapheme('कि'), isTrue);
  });

  test('越界返回空串', () async {
    final fake = fakeScanner(<String>{});
    expect(await lookupWordAtIndex('abc', -1, wordFromIndex: fake.scan), '');
    expect(await lookupWordAtIndex('abc', 3, wordFromIndex: fake.scan), '');
  });
}
