// en.json 正字法约束 `stemExclude` 数据守卫（BUG-5904）。
//
// 词性通配的词典（整本无词性的 Yomitan 词典如 ECDICT、MDX / StarDict）没有 Yomitan 的
// 词性兜底，剥后缀造出的假原形只要恰好是词条就会冒出来：used → us、bigger → bigg /
// bigge。修法是规则上的 `stemExclude`：还原出的词形**整串**匹配这个 ECMAScript 正则时
// 规则不成立（引擎 `Deinflector::stem_admitted`）。引擎对写错的模式只记日志、按「不约束」
// 处理，对写在 suffix / prefix 以外规则上的字段直接忽略——所以数据形状与模式语义在这里钉死；
// 端到端行为由原生 `native/fushidicts/tests/en_inflection_lookup_test.cpp` 的 E / F 组覆盖。
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

const String _kTransformsDir = 'assets/transforms';

Map<String, dynamic> _readJson(String name) {
  final File file = File('$_kTransformsDir/$name');
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

/// [group] 组里 `fromSuffix == suffix`、`toSuffix == to` 那条规则的约束（整串匹配）。
RegExp _pattern(
  Map<String, dynamic> transforms,
  String group,
  String suffix,
  String to,
) {
  final List<dynamic> rules =
      (transforms[group] as Map<String, dynamic>)['rules'] as List<dynamic>;
  final Map<String, dynamic> rule = rules
      .cast<Map<String, dynamic>>()
      .firstWhere(
        (Map<String, dynamic> r) =>
            r['type'] == 'suffix' &&
            r['fromSuffix'] == suffix &&
            r['toSuffix'] == to,
      );
  final String source = rule['stemExclude'] as String;
  return RegExp('^(?:$source)\$');
}

void main() {
  final Map<String, dynamic> en = _readJson('en.json');
  final Map<String, dynamic> transforms =
      en['transforms'] as Map<String, dynamic>;

  test('stemExclude only sits on suffix / prefix rules and compiles', () {
    int count = 0;
    int prefixCount = 0;
    for (final MapEntry<String, dynamic> group in transforms.entries) {
      final List<dynamic> rules =
          (group.value as Map<String, dynamic>)['rules'] as List<dynamic>;
      for (final dynamic raw in rules) {
        final Map<String, dynamic> rule = raw as Map<String, dynamic>;
        if (!rule.containsKey('stemExclude')) continue;
        count++;
        expect(
          <String>['suffix', 'prefix'],
          contains(rule['type']),
          reason: '${group.key}: the engine ignores stemExclude elsewhere',
        );
        if (rule['type'] == 'prefix') prefixCount++;
        final String source = rule['stemExclude'] as String;
        expect(source, isNotEmpty, reason: group.key);
        expect(() => RegExp(source), returnsNormally, reason: source);
      }
    }
    // past / ing / -able / comparative / superlative / -y 各两条（剥离、还原 e）；
    // 前缀：going to / will / don't / do not 四条（BUG-6182）。
    expect(count, 16);
    expect(prefixCount, 4);
  });

  // 助动词前缀（will / don't / do not / going to）剥完若以代词 / 副词起头，说明后面不是
  // 动词短语（"don't you guys" → "you"、"will I?" → "I"、"will just" → "just"），规则不成立。
  test('auxiliary prefixes reject remainders that start with a pronoun', () {
    for (final String group in <String>[
      'going-to future',
      'will future',
      'imperative negative',
    ]) {
      final List<dynamic> rules =
          (transforms[group] as Map<String, dynamic>)['rules'] as List<dynamic>;
      for (final dynamic raw in rules) {
        final Map<String, dynamic> rule = raw as Map<String, dynamic>;
        expect(rule['type'], 'prefix', reason: group);
        final RegExp pattern = RegExp('^(?:${rule['stemExclude']})\$');
        for (final String rest in <String>[
          'I',
          'I?',
          'you guys get off my back?',
          'just stand there',
          'not give up',
          'it',
          'just',
        ]) {
          expect(pattern.hasMatch(rest), isTrue, reason: '$group: $rest');
        }
        for (final String rest in <String>[
          'give up',
          'go bust',
          'itch',
          'justify it',
          'youth',
        ]) {
          expect(pattern.hasMatch(rest), isFalse, reason: '$group: $rest');
        }
      }
    }
  });

  test('plain-strip rules reject stems whose spelling would have doubled', () {
    final RegExp past = _pattern(transforms, 'past', 'ed', '');
    // used → us：us + ed 应拼 ussed；hoped → hop：hop + ed 应拼 hopped。
    for (final String stem in <String>['us', 'hop', 'plan', 'stop', 'quiz']) {
      expect(past.hasMatch(stem), isTrue, reason: stem);
    }
    // 自带双写非 f/l/s/z 辅音的单音节（begged → begg）：双写已由 gged → g 解释。
    expect(past.hasMatch('begg'), isTrue);
    // 不受约束：双元音、多音节、f/l/s/z 双写、末尾 w/x/y、辅音丛。
    for (final String stem in <String>[
      'look',
      'cool',
      'visit',
      'open',
      'spill',
      'pass',
      'buzz',
      'fix',
      'play',
      'show',
      'walk',
      'jump',
    ]) {
      expect(past.hasMatch(stem), isFalse, reason: stem);
    }

    final RegExp comparative = _pattern(transforms, 'comparative', 'er', '');
    expect(comparative.hasMatch('bigg'), isTrue, reason: 'bigger -/-> bigg');
    expect(comparative.hasMatch('big'), isTrue, reason: 'big + er = bigger');
    for (final String stem in <String>['cool', 'small', 'fast', 'dark']) {
      expect(comparative.hasMatch(stem), isFalse, reason: stem);
    }
  });

  test('e-restoring rules reject doubled consonant + silent e', () {
    final RegExp comparative = _pattern(transforms, 'comparative', 'er', 'e');
    expect(comparative.hasMatch('bigge'), isTrue, reason: 'bigger -/-> bigge');
    for (final String stem in <String>['nice', 'large', 'wide']) {
      expect(comparative.hasMatch(stem), isFalse, reason: stem);
    }
    final RegExp past = _pattern(transforms, 'past', 'ed', 'e');
    expect(past.hasMatch('adde'), isTrue);
    for (final String stem in <String>['hope', 'use', 'programme', 'finesse']) {
      expect(past.hasMatch(stem), isFalse, reason: stem);
    }
  });

  test(
    'real words with a doubled final consonant are listed as exceptions',
    () {
      const Map<String, String> stripSuffix = <String, String>{
        'past': 'ed',
        'ing': 'ing',
        'comparative': 'er',
        'superlative': 'est',
      };
      final Map<String, String> wholeWord = <String, String>{};
      for (final MapEntry<String, String> group in stripSuffix.entries) {
        final RegExp blocked = _pattern(transforms, group.key, group.value, '');
        final List<dynamic> rules =
            (transforms[group.key] as Map<String, dynamic>)['rules']
                as List<dynamic>;
        for (final Map<String, dynamic> rule
            in rules.cast<Map<String, dynamic>>()) {
          if (rule['type'] != 'wholeWord') continue;
          final String to = rule['to'] as String;
          // 例外必须正是被约束挡掉的那类词，否则它不该在这里。
          expect(
            blocked.hasMatch(to),
            isTrue,
            reason: '${group.key}: ${rule['from']} -> $to is not blocked',
          );
          wholeWord[rule['from'] as String] = to;
        }
      }
      expect(wholeWord['added'], 'add');
      expect(wholeWord['adding'], 'add');
      expect(wholeWord['erred'], 'err');
      expect(wholeWord['egged'], 'egg');
      expect(wholeWord['odder'], 'odd');
      expect(wholeWord['oddest'], 'odd');
    },
  );
}
