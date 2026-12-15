// 英语「剥整词」前缀规则守卫：把前导助动词整个剥掉的前缀规则（`will ` / `going to ` /
// `don't ` / `do not ` → 空串）必须带 `"requiresPartOfSpeech": true`。
//
// 这类规则剩下的是任意一个词。词性通配词典（MDX / StarDict / DSL，rules = "*"）上
// 剩下的词全都算「动词」，于是 "would you" → "will you" → "you"、"going to the" →
// "the"，匹配段又比助动词本身长，排到最前（视频字幕点 would 弹出 you）。
// requiresPartOfSpeech 让还原形只对自带词性的词条成立（fushidicts
// util/pos_required.hpp）。端到端行为由 native/fushidicts/tests/
// en_inflection_lookup_test.cpp 的 C7/C8 与 H 组钉住；这里钉的是数据：以后新增同类
// 规则（含从 Yomitan 重新移植 en.json）漏了标记就红。
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

const String _kTransformsDir = 'assets/transforms';

/// 遍历一份 transforms JSON 里所有 `prefix` 规则，返回 `(组名, 规则)`。
List<(String, Map<String, dynamic>)> _prefixRules(String fileName) {
  final Map<String, dynamic> json =
      jsonDecode(File('$_kTransformsDir/$fileName').readAsStringSync())
          as Map<String, dynamic>;
  final Map<String, dynamic> transforms =
      json['transforms'] as Map<String, dynamic>;
  final List<(String, Map<String, dynamic>)> out =
      <(String, Map<String, dynamic>)>[];
  for (final MapEntry<String, dynamic> group in transforms.entries) {
    final Map<String, dynamic> t = group.value as Map<String, dynamic>;
    for (final dynamic raw in t['rules'] as List<dynamic>) {
      final Map<String, dynamic> rule = raw as Map<String, dynamic>;
      if (rule['type'] == 'prefix') out.add((group.key, rule));
    }
  }
  return out;
}

void main() {
  for (final String fileName in <String>['en.json', 'en_irregular.json']) {
    test('$fileName: word-stripping prefix rules require part of speech', () {
      int stripping = 0;
      for (final (String group, Map<String, dynamic> rule) in _prefixRules(
        fileName,
      )) {
        final String from = rule['fromPrefix'] as String;
        final String to = rule['toPrefix'] as String;
        // 剥掉的前缀以空格结尾 = 去掉了一个完整的前导词。
        if (!from.endsWith(' ') || to.isNotEmpty) continue;
        stripping++;
        expect(
          rule['requiresPartOfSpeech'],
          isTrue,
          reason:
              '$fileName "$group" strips the whole word "${from.trim()}"; on '
              'POS-less dictionaries any following word would pass as a verb',
        );
      }
      if (fileName == 'en.json') {
        expect(stripping, greaterThanOrEqualTo(4));
      }
    });
  }
}
