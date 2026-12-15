import 'dart:io';

import 'package:test/test.dart';
import '../../tool/i18n_source.dart';

/// 用户 2026-10-05 先把外观页设计系统选项改名「M3E」，2026-10-17 再拍板
/// 「M3E 改名 Material」，2026-12-15 又改名「Fushi」：选项与 tooltip 都显示
/// 「Fushi」，用户可见文案里不再出现 M3E；持久化值仍是 `material`（冻结），只改
/// 显示文案。
///
/// 也守住用户可见文案里不再出现把这套设计系统叫「MD3 / Material Design 3」的
/// 说法（`Material You` 指 Android 壁纸取色，是另一个概念，不在此列）。
void main() {
  test('外观页设计系统选项显示 Fushi，持久化值仍是 material', () {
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
    expect(choices, contains("(value: 'material', label: 'Fushi')"));
    expect(choices, isNot(contains("label: 'Material'")));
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
    final RegExp banned = RegExp(r'\bM3E\b|\bMD3\b|Material Design 3');
    final List<String> hits = <String>[];
    final List<String> locales = appI18nLocales();
    expect(locales.length, 17);
    for (final String locale in locales) {
      appI18nTable(locale).forEach((String key, String value) {
        if (banned.hasMatch(value)) hits.add('$locale: $key');
      });
    }
    expect(hits, isEmpty);
  });
}
