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

/// [name] 连同它的全部子条件（递归展开），与引擎 Deinflector::load_transforms_json 的
/// subConditions 不动点展开同一口径：规则写 `v` 时匹配的是这整个集合。
Set<String> _expand(Map<String, dynamic> conditions, String name) {
  final Set<String> out = <String>{};
  final List<String> pending = <String>[name];
  while (pending.isNotEmpty) {
    final String c = pending.removeLast();
    if (!out.add(c)) continue;
    final Map<String, dynamic>? def = conditions[c] as Map<String, dynamic>?;
    for (final dynamic sub
        in (def?['subConditions'] as List<dynamic>?) ?? <dynamic>[]) {
      pending.add(sub as String);
    }
  }
  return out;
}

Set<String> _expandAll(Map<String, dynamic> conditions, List<dynamic> names) =>
    <String>{
      for (final dynamic n in names) ..._expand(conditions, n as String),
    };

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
    // 输出条件必须落在 v 与 v_phr 的展开集里，否则 rules "v" / "v_phr" 的词条会被
    // filter_by_pos 挡掉。
    expect(_expand(enConditions, 'v'), contains(condition));
    expect(_expand(enConditions, 'v_phr'), contains(condition));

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
    // 输出没定型动词（v）的组：首词还原后仍可能带屈折（wasn't → was），引擎让首词输出
    // 上级条件 v_phr（含 v_phr_infl），下一步屈折组才接得上（was around → be around，
    // BUG-6214）。这一形状不挡「同一个词剥两次」，所以逐组点名，新增要当场决定。
    const Set<String> openHeadGroups = <String>{'negative contraction'};
    final Set<String> openFlagged = <String>{};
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
          if (openHeadGroups.contains(group.key)) {
            openFlagged.add(group.key);
            // 缩约只去掉 n't，留下的仍是动词（可能带屈折），与主循环 v → v 同一口径。
            expect(rule['conditionsIn'], <String>['v'], reason: group.key);
            expect(rule['conditionsOut'], <String>['v'], reason: group.key);
            continue;
          }
          // BUG-6173：输入是「带屈折的动词」（单词或宾语插入后的短语），输出是剥完屈折
          // 的原形 v_base——不再满足本组的输入条件，同一个词不会被剥两次（singing → s）。
          expect(rule['conditionsIn'], <String>[
            'v_infl',
            'v_phr_infl',
          ], reason: group.key);
          expect(rule['conditionsOut'], <String>['v_base'], reason: group.key);
        }
      }
    }
    expect(openFlagged, openHeadGroups, reason: '点名的开放首词组都要打 phrasalVerb');
    // 引擎按「哪个条件把 phrasalVerbs.condition 列为子条件」找开放首词的输出条件：
    // en 上必须恰好是 v_phr，且它展开后含屈折组的输入 v_phr_infl。
    final Map<String, dynamic> phrasalBlock =
        en['phrasalVerbs'] as Map<String, dynamic>;
    final List<String> parents = <String>[
      for (final MapEntry<String, dynamic> c in enConditions.entries)
        if (((c.value as Map<String, dynamic>)['subConditions']
                    as List<dynamic>? ??
                <dynamic>[])
            .contains(phrasalBlock['condition']))
          c.key,
    ];
    expect(parents, <String>['v_phr']);
    expect(_expand(enConditions, 'v_phr'), contains('v_phr_infl'));
    // 原形照旧被 rules "v" 与 "v_phr" 的词条收下（修前输出 v，展开集含 v_phr）。
    expect(_expand(enConditions, 'v'), contains('v_base'));
    expect(_expand(enConditions, 'v_phr'), contains('v_base'));
    expect(
      _expand(enConditions, 'v'),
      containsAll(<String>['v_infl', 'v_phr_infl']),
    );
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
    'interposed object output feeds the verb-head rules, the head output does not',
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
      // "picked it up" →(宾语插入) "picked up" →(首词 past) "pick up"：插入的输出要被首词
      // 规则接住；首词规则的输出（phrasalVerbs.condition）不能再被接住，否则首词被剥两次
      // （"singing it up" → "s up"）。
      final Set<String> headIn = _expand(enConditions, 'v_infl')
        ..addAll(_expand(enConditions, 'v_phr_infl'));
      final Set<String> out = _expandAll(
        enConditions,
        rule['conditionsOut'] as List<dynamic>,
      );
      expect(out.intersection(headIn), isNotEmpty);
      final String headOut =
          (en['phrasalVerbs'] as Map<String, dynamic>)['condition'] as String;
      expect(_expand(enConditions, headOut).intersection(headIn), isEmpty);
      expect(_expand(enConditions, 'v_phr'), containsAll(out));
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

  // BUG-6173：屈折组的输出条件不得再满足屈折组的输入条件（Yomitan 照抄的 v → v、adj → adj
  // 会让 singing → s[ing, ing]、seeded → see[past, past]、ceilings → ceil[3sg, ing]、
  // bitterer → bit[comparative, comparative]）。名词复数本来就是 np → ns。
  test('inflection groups cannot stack on their own output', () {
    const Map<String, Set<String>> families = <String, Set<String>>{
      'verb': <String>{
        'past',
        'ing',
        '3rd pers. sing. pres',
        'irregular past',
        'irregular past participle',
        'irregular past/participle',
        'irregular present',
      },
      'degree': <String>{
        'comparative',
        'superlative',
        'irregular comparative',
        'irregular superlative',
      },
      'plural': <String>{'plural', 'irregular plural'},
    };
    for (final MapEntry<String, Set<String>> family in families.entries) {
      final Set<String> ins = <String>{};
      final Set<String> outs = <String>{};
      final Set<String> seen = <String>{};
      for (final Map<String, dynamic> file in <Map<String, dynamic>>[
        en,
        irregular,
      ]) {
        final Map<String, dynamic> conditions =
            file['conditions'] as Map<String, dynamic>;
        final Map<String, dynamic> transforms =
            file['transforms'] as Map<String, dynamic>;
        for (final MapEntry<String, dynamic> group in transforms.entries) {
          if (!family.value.contains(group.key)) continue;
          seen.add(group.key);
          final Map<String, dynamic> t = group.value as Map<String, dynamic>;
          for (final dynamic raw in t['rules'] as List<dynamic>) {
            final Map<String, dynamic> rule = raw as Map<String, dynamic>;
            // 副词的不规则比较级（better → well）不在形容词的链上，单独是 adv → adv 的
            // 整词规则，不可能叠用（well 不是任何整词规则的 from）。
            if ((rule['conditionsIn'] as List<dynamic>).contains('adv')) {
              continue;
            }
            ins.addAll(
              _expandAll(conditions, rule['conditionsIn'] as List<dynamic>),
            );
            outs.addAll(
              _expandAll(conditions, rule['conditionsOut'] as List<dynamic>),
            );
          }
        }
      }
      expect(seen, family.value, reason: family.key);
      expect(ins, isNotEmpty, reason: family.key);
      expect(outs.intersection(ins), isEmpty, reason: family.key);
    }
  });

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
