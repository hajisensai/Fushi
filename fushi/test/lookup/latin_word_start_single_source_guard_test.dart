// tests-for-changes: fushi/lib/**

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_corpus.dart';

/// 「点一个字 → 从哪起查」的拉丁词首规则**单一来源**守卫（BUG-6169 / BUG-6170 的同类收口）。
///
/// 机制：点字查词入口曾各写各的——有的直调日语分词器
/// `JapaneseLanguage.instance.wordFromIndex`（从被点字母起查英文：点 understand 的 s 查
/// stand，BUG-6170 的阅读器悬浮歌词回落、Galgame 台词浮窗），有的手抄「回退到词首」循环
/// （视频字幕、源文本条），新规则（缩合形后半截退到整词，BUG-6169）补进一份就漏掉另一份。
/// 现在规则只在 `lib/src/lookup/latin_word_lookup.dart`：UTF-16 下标走
/// `lookupWordAtIndex` / `latinWordRangeAt`，字位簇下标走 `latinGraphemeWordStart`。
///
/// 这条守卫让两种旁路写不出来：`lib/` 下除 `latin_word_lookup.dart` 外，代码里出现
/// `JapaneseLanguage.instance.wordFromIndex`，或「`while (… > 0 && isLatinWordGrapheme(`」
/// 这种手抄回退循环，都判红。
void main() {
  const String home = 'lib/src/lookup/latin_word_lookup.dart';
  final RegExp directTokenizer = RegExp(
    r'JapaneseLanguage\s*\.\s*instance\s*\.\s*wordFromIndex\b',
  );
  final RegExp handRolledBacktrack = RegExp(
    r'while\s*\(\s*\w+\s*>\s*0\s*&&\s*isLatinWordGrapheme\s*\(',
  );

  List<String> offenders(RegExp pattern) => <String>[
    for (final SourceFile file in dartSourcesUnder('lib'))
      if (file.path != home && pattern.hasMatch(file.masked)) file.path,
  ];

  test('点字取词不直调日语分词器（经 lookupWordAtIndex）', () {
    expect(
      offenders(directTokenizer),
      isEmpty,
      reason:
          '直调 JapaneseLanguage.instance.wordFromIndex 会从被点字母起查英文（BUG-6170）；'
          '改用 latin_word_lookup.dart 的 lookupWordAtIndex',
    );
  });

  test('拉丁词首回退不手抄（经 latinGraphemeWordStart）', () {
    expect(
      offenders(handRolledBacktrack),
      isEmpty,
      reason:
          '手抄的词首回退循环会漏掉缩合形规则（BUG-6169）；'
          '改用 latin_word_lookup.dart 的 latinGraphemeWordStart',
    );
  });

  test('守卫自检：规则的唯一实现确实在 latin_word_lookup.dart', () {
    final SourceFile file = dartSourcesUnder(
      'lib',
    ).singleWhere((SourceFile f) => f.path == home);
    expect(directTokenizer.hasMatch(file.masked), isTrue);
    expect(handRolledBacktrack.hasMatch(file.masked), isTrue);
  });
}
