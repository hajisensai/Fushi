// tests-for-changes: fushi/assets/transforms/**
// BUG-2038：查词弹窗上的词形变化语法说明只有英文，不跟界面语言走。
//
// 说明原文来自 assets/transforms/<lang>.json 的 description（上游 Yomitan 文案），
// 译文表是 assets/transforms/i18n/<localeTag>.json，键 = 英文原文**逐字**。
// 这里钉三件事：
//  1. 查表/回落语义（含幂等，显示路径上多处各调一次必须安全）；
//  2. 显示路径真的翻译了、持久化路径**没有**翻译（换界面语言不会留下旧语言残渣）；
//  3. 译文资产与 transforms 资产不漂移：键都还存在、且英文原文全被覆盖。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

const String _kTransformsDir = 'assets/transforms';

/// transforms 资产里出现过的全部英文说明原文。
Set<String> _allDescriptions({bool includeNames = false}) {
  final Set<String> out = <String>{};
  for (final FileSystemEntity e in Directory(_kTransformsDir).listSync()) {
    if (e is! File || !e.path.endsWith('.json')) continue;
    if (e.uri.pathSegments.last == 'manifest.json') continue;
    final Object? decoded = jsonDecode(e.readAsStringSync());
    if (decoded is! Map) continue;
    final Object? transforms = decoded['transforms'];
    if (transforms is! Map) continue;
    for (final Object? t in transforms.values) {
      if (t is! Map) continue;
      final Object? d = t['description'];
      if (d is String && d.isNotEmpty) out.add(d);
      final Object? name = t['name'];
      if (includeNames && name is String && name.isNotEmpty) out.add(name);
    }
  }
  return out;
}

/// 英文术语名；词缀记号（`-bar` / `mal-` / `ka-...-an` / `mag- + rep1`、他加禄语
/// 连接词 `ng`）与非拉丁字母的名称是语言本身的形式，不翻译。
bool _isEnglishName(String name) =>
    RegExp('[A-Za-z]').hasMatch(name) &&
    name != 'ng' &&
    !RegExp(r'^(\S+-|-\S+|\S+-\.\.\.-\S+)( \+ rep1)?$').hasMatch(name);

/// `i18n/` 下已有译文资产的界面语言标签。
List<String> _translatedTags() => <String>[
  for (final FileSystemEntity e in Directory(
    '$_kTransformsDir/i18n',
  ).listSync())
    if (e is File && e.path.endsWith('.json'))
      e.uri.pathSegments.last.replaceAll('.json', ''),
]..sort();

Map<String, String> _loadTable(String tag) {
  final File f = File('$_kTransformsDir/i18n/$tag.json');
  expect(f.existsSync(), isTrue, reason: '找不到译文资产 ${f.path}');
  final Object? decoded = jsonDecode(f.readAsStringSync());
  expect(decoded, isA<Map>());
  return <String, String>{
    for (final MapEntry<Object?, Object?> e in (decoded as Map).entries)
      e.key as String: e.value as String,
  };
}

void main() {
  tearDown(TransformDescriptionCatalog.clear);

  group('TransformDescriptionCatalog', () {
    test('未装载译文时原样返回英文', () {
      TransformDescriptionCatalog.clear();
      expect(
        TransformDescriptionCatalog.localize('Plural form of a noun'),
        'Plural form of a noun',
      );
      expect(TransformDescriptionCatalog.localeTag, isNull);
    });

    test('查得到就换成译文，查不到原样回落', () {
      TransformDescriptionCatalog.apply(
        localeTag: 'zh-CN',
        translations: const <String, String>{
          'Plural form of a noun': '名词的复数形式',
        },
      );
      expect(TransformDescriptionCatalog.localeTag, 'zh-CN');
      expect(
        TransformDescriptionCatalog.localize('Plural form of a noun'),
        '名词的复数形式',
      );
      // 上游改了英文原文 → 查不到 → 回落英文，而不是给出过期的错译。
      expect(
        TransformDescriptionCatalog.localize('Plural form of a NOUN'),
        'Plural form of a NOUN',
      );
      expect(TransformDescriptionCatalog.localize(''), '');
    });

    test('幂等：对译文再翻一次不会二次替换', () {
      TransformDescriptionCatalog.apply(
        localeTag: 'zh-CN',
        translations: const <String, String>{
          'Plural form of a noun': '名词的复数形式',
        },
      );
      final String once = TransformDescriptionCatalog.localize(
        'Plural form of a noun',
      );
      expect(TransformDescriptionCatalog.localize(once), once);
    });

    test('换语言整表替换，不保留上一种语言的残渣', () {
      TransformDescriptionCatalog.apply(
        localeTag: 'zh-CN',
        translations: const <String, String>{'a': '甲', 'b': '乙'},
      );
      TransformDescriptionCatalog.apply(
        localeTag: 'de',
        translations: const <String, String>{'a': 'Eins'},
      );
      expect(TransformDescriptionCatalog.localize('a'), 'Eins');
      expect(
        TransformDescriptionCatalog.localize('b'),
        'b',
        reason: '换语言后不该还留着中文译文',
      );
    });
  });

  group('显示路径翻译 / 持久化路径不翻（BUG-2038）', () {
    const String english =
        'Describes the intention to make someone do '
        'something.';

    setUp(() {
      TransformDescriptionCatalog.apply(
        localeTag: 'zh-CN',
        translations: const <String, String>{
          english: '表示让某人做某事的意图。',
          'causative': '使役形',
        },
      );
    });

    test('localizeDeinflectionTags 同时翻译名称和说明', () {
      final List<DeinflectionTag> out = localizeDeinflectionTags(
        <DeinflectionTag>[(name: 'causative', description: english)],
      );
      expect(out.single.name, '使役形');
      expect(out.single.description, '表示让某人做某事的意图。');
    });

    test('buildDeinflectionTags 本身保持英文（它同时喂着持久化路径）', () {
      final List<DeinflectionTag> tags = buildDeinflectionTags(
        matched: 'colour',
        deinflected: 'color',
        trace: const <FushiTransformGroup>[],
      );
      // 回落分支没有说明；关键是这个函数不做本地化——真正的钉子在下一条。
      expect(tags.single.description, isEmpty);
    });

    test('deinflectionTagsFromExtra 读出来是译文（extra 里存英文）', () {
      final Map<String, dynamic> extra = <String, dynamic>{
        'deinflectionTrace': <Map<String, String>>[
          <String, String>{'name': 'causative', 'description': english},
        ],
      };
      final List<DeinflectionTag> tags = deinflectionTagsFromExtra(extra);
      expect(tags.single.name, '使役形');
      expect((extra['deinflectionTrace'] as List).first['name'], 'causative');
      TransformDescriptionCatalog.clear();
      expect(deinflectionTagsFromExtra(extra).single.name, 'causative');
      expect(tags.single.description, '表示让某人做某事的意图。', reason: '词条 extra 的读出路径');
      expect(
        (extra['deinflectionTrace'] as List).first['description'],
        english,
        reason:
            'extra 是持久化载体，必须原样保留英文；否则换界面语言后旧缓存里'
            '腌着上一种语言的译文',
      );
    });
  });

  group('译文资产与 transforms 资产不漂移', () {
    test('日语每项变形都有可显示说明，英文标签都有中文译名', () {
      final Map<String, dynamic> asset =
          jsonDecode(File('$_kTransformsDir/ja.json').readAsStringSync())
              as Map<String, dynamic>;
      final Map<String, dynamic> transforms =
          asset['transforms'] as Map<String, dynamic>;
      TransformDescriptionCatalog.apply(
        localeTag: 'zh-CN',
        translations: _loadTable('zh-CN'),
      );
      for (final dynamic value in transforms.values) {
        final Map<String, dynamic> transform = value as Map<String, dynamic>;
        final String name = transform['name'] as String;
        final String description = transform['description'] as String;
        final DeinflectionTag tag = localizeDeinflectionTags([
          (name: name, description: description),
        ]).single;
        expect(tag.description.trim(), isNotEmpty, reason: name);
        expect(tag.description, isNot(description), reason: name);
        if (RegExp(r'[A-Za-z]').hasMatch(name)) {
          expect(tag.name, isNot(name), reason: name);
        } else {
          expect(tag.name, name, reason: '保留日语接续形式');
        }
      }
      expect(
        TransformDescriptionCatalog.localize('potential or passive'),
        '可能形或被动形',
      );
    });

    // BUG-5903：英语变形标签（came → come 上的 "irregular past"）在中文界面仍显示英文——
    // 上一条守卫只遍历 ja.json 的名称，en.json / en_irregular.json 的名称从没进过译文表。
    test('英语每项变形名都有中文译名', () {
      TransformDescriptionCatalog.apply(
        localeTag: 'zh-CN',
        translations: _loadTable('zh-CN'),
      );
      final List<String> missing = <String>[];
      for (final String file in <String>['en.json', 'en_irregular.json']) {
        final Map<String, dynamic> asset =
            jsonDecode(File('$_kTransformsDir/$file').readAsStringSync())
                as Map<String, dynamic>;
        for (final dynamic value
            in (asset['transforms'] as Map<String, dynamic>).values) {
          final Map<String, dynamic> transform = value as Map<String, dynamic>;
          final String name = transform['name'] as String;
          final DeinflectionTag tag = localizeDeinflectionTags([
            (name: name, description: transform['description'] as String),
          ]).single;
          if (tag.name == name) missing.add('$file: $name');
        }
      }
      expect(missing, isEmpty, reason: '这些英语变形名在中文界面会显示英文');
      expect(TransformDescriptionCatalog.localize('irregular past'), '不规则过去式');
      expect(TransformDescriptionCatalog.localize('comparative'), '比较级');
    });

    test('印地语每项变形名和说明都有中文和日语译文', () {
      final Map<String, dynamic> asset =
          jsonDecode(File('$_kTransformsDir/hi.json').readAsStringSync())
              as Map<String, dynamic>;
      final Map<String, dynamic> transforms =
          asset['transforms'] as Map<String, dynamic>;
      for (final String locale in <String>['zh-CN', 'ja']) {
        TransformDescriptionCatalog.apply(
          localeTag: locale,
          translations: _loadTable(locale),
        );
        for (final dynamic value in transforms.values) {
          final Map<String, dynamic> transform = value as Map<String, dynamic>;
          final String name = transform['name'] as String;
          final String description = transform['description'] as String;
          final DeinflectionTag tag = localizeDeinflectionTags([
            (name: name, description: description),
          ]).single;
          expect(tag.name, isNot(name), reason: '$locale missing name: $name');
          expect(
            tag.description,
            isNot(description),
            reason: '$locale missing description: $description',
          );
        }
      }
    });

    // 判据对 i18n/ 下**每一份**译文资产都成立，新增语言自动进守卫。
    final List<String> tags = _translatedTags();

    test('译文资产清单包含简体中文与日语', () {
      expect(tags, containsAll(<String>['ja', 'zh-CN']));
    });

    for (final String tag in tags) {
      test('$tag.json 的每个键都还是现存的英文原文', () {
        final Set<String> descriptions = _allDescriptions(includeNames: true);
        expect(descriptions, isNotEmpty, reason: '没读到任何 transforms 说明，判据失效');
        final Map<String, String> table = _loadTable(tag);
        final List<String> stale = table.keys
            .where((String k) => !descriptions.contains(k))
            .toList();
        expect(
          stale,
          isEmpty,
          reason:
              '这些键在 assets/transforms/*.json 里已经不存在了（上游改了原文？）。'
              '译文查不到就会静默回落英文，请重新对齐：\n'
              '${stale.map((String s) => s.split('\n').first).join('\n')}',
        );
      });

      test('$tag：每条英文说明都有译文', () {
        final Set<String> descriptions = _allDescriptions();
        final Map<String, String> table = _loadTable(tag);
        final List<String> missing = descriptions
            .where((String d) => !table.containsKey(d))
            .toList();
        expect(
          missing,
          isEmpty,
          reason:
              '这些说明还没有 $tag 译文（弹窗上会显示英文）：\n'
              '${missing.map((String s) => s.split('\n').first).join('\n')}',
        );
      });

      test('$tag：译文非空，且不是照抄英文', () {
        final Map<String, String> table = _loadTable(tag);
        final List<String> bad = <String>[
          for (final MapEntry<String, String> e in table.entries)
            if (e.value.trim().isEmpty || e.value == e.key) e.key,
        ];
        expect(
          bad,
          isEmpty,
          reason:
              '空译文或与英文逐字相同 = 没翻：\n'
              '${bad.map((String s) => s.split('\n').first).join('\n')}',
        );
      });

      test('$tag：译文自身不是别的键（重复本地化不会二次替换）', () {
        final Map<String, String> table = _loadTable(tag);
        expect(table.values.where(table.containsKey), isEmpty);
      });
    }

    // 反馈 7IckviGExW：日语界面的标签与说明都要是日语。遍历全部语言的变形表
    // （含西语），新增变形规则没补日语译名就红。
    test('日语界面：各语言的英文变形名都有日语译名', () {
      final Map<String, String> table = _loadTable('ja');
      final List<String> missing = _allDescriptions(includeNames: true)
          .where(_isEnglishName)
          .where((String n) => !table.containsKey(n))
          .toList();
      expect(missing, isEmpty, reason: '这些变形名在日语界面会显示英文');
      expect(table['preterite'], '点過去');
      expect(table['kansai-ben'], '関西弁');
    });

    test('日语说明：活用形术语与英文原文标注的一致', () {
      final RegExp form = RegExp('未然形|連用形|終止形|連体形|仮定形|命令形');
      // 原文标错的一条：「さす」接一段动词的未然形（食べ＋さす），不是終止形；
      // 日语译文按正确的语法写。
      const Set<String> corrected = <String>{'short causative'};
      final Map<String, String> table = _loadTable('ja');
      final Map<String, dynamic> transforms =
          (jsonDecode(File('$_kTransformsDir/ja.json').readAsStringSync())
                  as Map<String, dynamic>)['transforms']
              as Map<String, dynamic>;
      int checked = 0;
      for (final dynamic value in transforms.values) {
        final Map<String, dynamic> transform = value as Map<String, dynamic>;
        final String english = transform['description'] as String;
        final Set<String> source = <String>{
          for (final RegExpMatch m in form.allMatches(english)) m.group(0)!,
        };
        if (source.isEmpty) continue;
        final Set<String> translated = <String>{
          for (final RegExpMatch m in form.allMatches(table[english]!))
            m.group(0)!,
        };
        if (corrected.contains(transform['name'])) {
          expect(translated, <String>{'未然形'});
          continue;
        }
        expect(
          translated.containsAll(source),
          isTrue,
          reason: '${transform['name']}: $source / $translated',
        );
        checked++;
      }
      expect(checked, greaterThan(25));
    });

    // 同一条反馈称英文说明缺空格（indirectway / ofverbs / asi-adjective）。资产与
    // 显示链路里空格都在：那几处是窄屏软换行点，行尾空格不可见。钉住原文与逐字透传。
    test('英文界面：-たい 的说明逐字透传，词间空格与换行都在', () {
      TransformDescriptionCatalog.clear();
      final Map<String, dynamic> transforms =
          (jsonDecode(File('$_kTransformsDir/ja.json').readAsStringSync())
                  as Map<String, dynamic>)['transforms']
              as Map<String, dynamic>;
      final Map<String, dynamic> tai =
          transforms.values.firstWhere(
                (dynamic t) => (t as Map<String, dynamic>)['name'] == '-たい',
              )
              as Map<String, dynamic>;
      final Map<String, String> wire = deinflectionTagsToJson(<DeinflectionTag>[
        (name: '-たい', description: tai['description'] as String),
      ]).single;
      expect(
        wire['description'],
        '1. Expresses the feeling of desire or hope.\n'
        '2. Used in ...たいと思います, an indirect way of saying what the speaker '
        'intends to do.\n'
        'Usage: Attach たい to the continuative form (連用形) of verbs. '
        'たい itself conjugates as i-adjective.',
      );
    });
  });
}
