// en.json 短语动词数据守卫（BUG-2549）。
//
// Yomitan english-transforms.js 的短语动词规则是正则型 `other` 规则，JSON 表达不了，
// 所以拆成两半：词表（phrasalVerbParticles / phrasalVerbPrepositions）作为 en.json
// 顶层 `phrasalVerbs` 块进数据，匹配逻辑进引擎 `Deinflector::deinflect_phrasal`；
// 哪些变形组作用于动词头由组上的 `phrasalVerb: true` 标记决定（Yomitan 只给
// past / ing / 3sg 三组生成，本仓 en_irregular.json 的动词组也打标记，"gave up" 才
// 还原得到 "give up"）。引擎对缺失/写错的字段是静默不生效的（glaze 忽略未知键、
// 未声明的 condition 解析成 0 位），所以数据形状必须在这里钉死。
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

const String _kTransformsDir = 'assets/transforms';

Map<String, dynamic> _readJson(String name) {
  final File file = File('$_kTransformsDir/$name');
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

void main() {
  final Map<String, dynamic> en = _readJson('en.json');
  final Map<String, dynamic> irregular = _readJson('en_irregular.json');
  final Map<String, dynamic> enConditions =
      en['conditions'] as Map<String, dynamic>;
  final Map<String, dynamic> enTransforms =
      en['transforms'] as Map<String, dynamic>;

  test('en.json declares the phrasal verb word lists and output condition', () {
    final Map<String, dynamic> phrasal =
        en['phrasalVerbs'] as Map<String, dynamic>;
    final String condition = phrasal['condition'] as String;
    expect(enConditions, contains(condition));
    // 输出条件必须是 v 的子条件，否则 rules "v" 的词条会被 filter_by_pos 挡掉。
    final Map<String, dynamic> verb = enConditions['v'] as Map<String, dynamic>;
    expect(verb['subConditions'], contains(condition));

    // 否定缩约（wasn't / didn't）后面只跟动词短语、不跟宾语，也进两张表。
    final RegExp lowerAscii = RegExp(r"^[a-z]+(?:n't)?$");
    for (final String key in <String>['particles', 'prepositions']) {
      final List<String> words = (phrasal[key] as List<dynamic>).cast<String>();
      expect(words, isNotEmpty, reason: key);
      expect(words.toSet().length, words.length, reason: '$key has duplicates');
      for (final String word in words) {
        expect(word, matches(lowerAscii), reason: '$key: $word');
      }
    }
    // Yomitan 两张表的锚点：up 是小品词（宾语插入规则只认小品词），to 只是介词。
    expect(phrasal['particles'], contains('up'));
    expect(phrasal['prepositions'], contains('to'));
    expect(phrasal['particles'], isNot(contains('to')));
  });

  test('phrasal-flagged transform groups only carry verb-to-verb rules', () {
    final Set<String> flagged = <String>{};
    for (final Map<String, dynamic> file in <Map<String, dynamic>>[
      en,
      irregular,
    ]) {
      final Map<String, dynamic> transforms =
          file['transforms'] as Map<String, dynamic>;
      for (final MapEntry<String, dynamic> group in transforms.entries) {
        final Map<String, dynamic> t = group.value as Map<String, dynamic>;
        if (t['phrasalVerb'] != true) continue;
        flagged.add(group.key);
        for (final dynamic raw in t['rules'] as List<dynamic>) {
          final Map<String, dynamic> rule = raw as Map<String, dynamic>;
          expect(
            <String>['suffix', 'wholeWord'],
            contains(rule['type']),
            reason:
                '${group.key}: only suffix/wholeWord rules apply to a verb head',
          );
          expect(rule['conditionsIn'], <String>['v'], reason: group.key);
          expect(rule['conditionsOut'], <String>['v'], reason: group.key);
        }
      }
    }
    // Yomitan 的三组 + 本仓不规则表的动词组。
    expect(
      flagged,
      containsAll(<String>[
        'past',
        'ing',
        '3rd pers. sing. pres',
        'irregular past',
        'irregular past participle',
        'irregular past/participle',
        'irregular present',
        // "wasn't around" → "was around" → "be around"。
        'negative contraction',
      ]),
    );
  });

  test(
    'interposed object rule exists once and outputs the phrasal condition',
    () {
      final Map<String, dynamic> group =
          enTransforms['interposed object'] as Map<String, dynamic>;
      expect(group['name'], 'interposed object');
      expect((group['description'] as String).trim(), isNotEmpty);
      final List<dynamic> rules = group['rules'] as List<dynamic>;
      expect(rules, hasLength(1));
      final Map<String, dynamic> rule = rules.single as Map<String, dynamic>;
      expect(rule['type'], 'phrasalVerbInterposedObject');
      expect(rule['conditionsIn'], isEmpty);
      expect(rule['conditionsOut'], <String>[
        (en['phrasalVerbs'] as Map<String, dynamic>)['condition'],
      ]);
    },
  );

  // BUG-6171：宾语插入的边界。引擎对缺字段静默退回 Yomitan 的不设限（"was hauled up" →
  // "be up"），所以三项约束的形状钉在这里。
  test('interposed object is bounded by word count and exclusion lists', () {
    final Map<String, dynamic> phrasal =
        en['phrasalVerbs'] as Map<String, dynamic>;
    final int maxWords = phrasal['interposedMaxWords'] as int;
    expect(maxWords, inInclusiveRange(1, 6));

    final List<String> particles = (phrasal['particles'] as List<dynamic>)
        .cast<String>();
    // 否定缩约（wasn't / didn't）后面只跟动词短语、不跟宾语，也进两张表。
    final RegExp lowerAscii = RegExp(r"^[a-z]+(?:n't)?$");
    for (final String key in <String>[
      'interposedHeadExclude',
      'interposedObjectExclude',
    ]) {
      final List<String> words = (phrasal[key] as List<dynamic>).cast<String>();
      expect(words, isNotEmpty, reason: key);
      expect(words.toSet().length, words.length, reason: '$key has duplicates');
      for (final String word in words) {
        expect(word, matches(lowerAscii), reason: '$key: $word');
        // 小品词由引擎单独认，放进排除表会让 "turn it off" 的 off 永远等不到。
        expect(particles, isNot(contains(word)), reason: '$key: $word');
      }
    }
    final List<String> head =
        (phrasal['interposedHeadExclude'] as List<dynamic>).cast<String>();
    final List<String> object =
        (phrasal['interposedObjectExclude'] as List<dynamic>).cast<String>();
    // 助动词 / 系动词不当动词头，也不会出现在宾语里。
    expect(
      head,
      containsAll(<String>[
        'was',
        'is',
        'had',
        'will',
        'the',
        "wasn't",
        "didn't",
      ]),
    );
    expect(object, containsAll(<String>['was', 'and', 'which', 'they']));
    // 宾语常见的限定词 / 宾格代词不能被挡掉（"turn the lights off"、"pick him up"）。
    expect(object, isNot(contains('the')));
    expect(object, isNot(contains('him')));
    expect(object, isNot(contains('it')));
  });

  // 首词变形跳过的首词：只放否定的 do 助动词（"didn't want" 不还原成 "do want"）。
  // 肯定的 did / does 必须留着做首词（"did up her coat" → "do up"）。
  test('phraseHeadExclude only lists negative do-support heads', () {
    final Map<String, dynamic> phrasal =
        en['phrasalVerbs'] as Map<String, dynamic>;
    final List<String> words = (phrasal['phraseHeadExclude'] as List<dynamic>)
        .cast<String>();
    expect(words, unorderedEquals(<String>["don't", "doesn't", "didn't"]));
  });

  // 多词词条的代词占位（Deinflector::deinflect_placeholders）。引擎对缺字段静默不生效，
  // 词表形状在这里钉死：组非空、全是小写词、占位词不与原文代词重名的自换不算数。
  test(
    'phrasePlaceholders lists pronouns and the placeholders they map to',
    () {
      final List<Map<String, dynamic>> groups =
          (en['phrasePlaceholders'] as List<dynamic>)
              .cast<Map<String, dynamic>>();
      expect(groups, isNotEmpty);
      final RegExp word = RegExp(r"^[a-z]+(?:'s)?$");
      final Map<String, Set<String>> byForm = <String, Set<String>>{};
      for (final Map<String, dynamic> group in groups) {
        final List<String> forms = (group['forms'] as List<dynamic>)
            .cast<String>();
        final List<String> placeholders =
            (group['placeholders'] as List<dynamic>).cast<String>();
        expect(forms, isNotEmpty);
        expect(placeholders, isNotEmpty);
        for (final String w in <String>[...forms, ...placeholders]) {
          expect(w, matches(word), reason: w);
        }
        final bool? following = group['requiresFollowingWord'] as bool?;
        // 所有格限定词组必须要求后接词（否则 "for her" → "for one's" → "for one"）。
        if (placeholders.contains("somebody's")) expect(following, isTrue);
        for (final String f in forms) {
          byForm.putIfAbsent(f, () => <String>{}).addAll(placeholders);
        }
      }
      expect(byForm['his'], containsAll(<String>['your', "somebody's"]));
      expect(byForm['me'], contains('somebody'));
      // it 不代人。
      expect(byForm['it'], isNot(contains('somebody')));

      final Map<String, dynamic> group =
          enTransforms['pronoun placeholder'] as Map<String, dynamic>;
      final List<dynamic> rules = group['rules'] as List<dynamic>;
      expect(rules, hasLength(1));
      final Map<String, dynamic> rule = rules.single as Map<String, dynamic>;
      expect(rule['type'], 'phrasePlaceholder');
      // 换代词不改词性：条件原样传下去（conditionsOut 为空 = 透传）。
      expect(rule['conditionsOut'], isEmpty);
    },
  );

  test('phraseHead groups are noun plural rules only', () {
    final Set<String> flagged = <String>{};
    for (final Map<String, dynamic> file in <Map<String, dynamic>>[
      en,
      irregular,
    ]) {
      final Map<String, dynamic> transforms =
          file['transforms'] as Map<String, dynamic>;
      for (final MapEntry<String, dynamic> group in transforms.entries) {
        final Map<String, dynamic> t = group.value as Map<String, dynamic>;
        if (t['phraseHead'] != true) continue;
        flagged.add(group.key);
        expect(t['phrasalVerb'], isNot(true), reason: group.key);
        for (final dynamic raw in t['rules'] as List<dynamic>) {
          final Map<String, dynamic> rule = raw as Map<String, dynamic>;
          expect(<String>['suffix', 'wholeWord'], contains(rule['type']));
          expect(rule['conditionsIn'], <String>['np'], reason: group.key);
          expect(rule['conditionsOut'], <String>['ns'], reason: group.key);
        }
      }
    }
    expect(flagged, <String>{'plural', 'irregular plural'});
  });
}
