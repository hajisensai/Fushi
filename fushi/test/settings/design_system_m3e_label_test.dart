// tests-for-changes: fushi/lib/i18n/**

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// 用户 2026-10-05 先把外观页设计系统选项改名「M3E」，2026-10-17 再拍板
/// 「M3E 改名 Material」：选项与 tooltip 都显示「Material」，用户可见文案里
/// 不再出现 M3E；持久化值仍是 `material`（冻结），只改显示文案。
///
/// 也守住用户可见文案里不再出现把这套设计系统叫「MD3 / Material Design 3」的
/// 说法（`Material You` 指 Android 壁纸取色，是另一个概念，不在此列）。
void main() {
  test('外观页设计系统选项显示 Material，持久化值仍是 material', () {
    // 选项表的唯一来源是 designSystemChoices()（设置页分段行与设置索引共用）。
    final String choicesSrc = File(
      'lib/src/utils/adaptive/design_system_preference.dart',
    ).readAsStringSync();
    final int choicesStart = choicesSrc.indexOf(
      'List<DesignSystemChoice> designSystemChoices()',
    );
    expect(choicesStart, isNonNegative);
    final int choicesEnd = choicesSrc.indexOf('];', choicesStart);
    expect(choicesEnd, greaterThan(choicesStart));
    final String choices = choicesSrc.substring(choicesStart, choicesEnd);
    expect(choices, contains("(value: 'material', label: 'Material')"));
    expect(choices, isNot(contains("'M3E'")));
    expect(choices, isNot(contains("'MD3'")));
    expect(choices, isNot(contains('Material Design 3')));

    // 设置页分段行的显示文案与 tooltip 都取选项的 label，不另写一份。
    final String src = File(
      'lib/src/settings/settings_actions.dart',
    ).readAsStringSync();
    final int start = src.indexOf('Widget buildDesignSystemSelector(');
    expect(start, isNonNegative);
    final int end = src.indexOf('\nWidget ', start + 1);
    final String body = src.substring(start, end < 0 ? src.length : end);

    expect(body, contains('designSystemChoices()'));
    expect(body, contains('label: Text(choice.label)'));
    expect(body, contains('tooltip: choice.label'));
    expect(body, isNot(contains("'M3E'")));
    expect(body, isNot(contains("'MD3'")));
    expect(body, isNot(contains('Material Design 3')));
  });

  test('i18n 文案不再把设计系统称作 M3E / MD3 / Material Design 3', () {
    final Directory dir = Directory('lib/i18n');
    final RegExp banned = RegExp(r'\bM3E\b|\bMD3\b|Material Design 3');
    final List<String> hits = <String>[];
    for (final FileSystemEntity f in dir.listSync()) {
      if (f is! File || !f.path.endsWith('.i18n.json')) continue;
      final Map<String, dynamic> json =
          jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      json.forEach((String key, dynamic value) {
        if (value is String && banned.hasMatch(value)) {
          hits.add('${f.uri.pathSegments.last}: $key');
        }
      });
    }
    expect(hits, isEmpty);
  });
}
