import 'dart:io';

import 'package:test/test.dart';

import 'support/v182_state_key_families.dart';

/// F5b 种子判据（support/v182_state_key_families.dart）与 P0 的 F5b 表对齐：
/// `lib/src/database/batch3_tables.dart` F5b 段每张表的文档注释用「取代 …。」列出它取代的
/// 偏好键族，这里把那些前缀全部收出来，与判据的族集合逐一比对。P0 新增 / 改名一族而种子
/// 判据没跟上（或反过来），这里先红——否则 fixture 里那一族「零输入」，下游回填用例零断言地绿。
void main() {
  test('F5b 判据的键族 = P0 F5b 表注释里列出的前缀全集', () {
    final String source = File(
      'lib/src/database/batch3_tables.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final int start = source.indexOf('// ── F5b');
    expect(start, isNonNegative, reason: 'batch3_tables.dart 里找不到 F5b 段');
    final String f5b = source.substring(start);

    final Set<String> declared = <String>{};
    for (final RegExpMatch sentence in RegExp(
      r'取代([^。]*)。',
    ).allMatches(f5b.replaceAll(RegExp(r'\n\s*///\s?'), ' '))) {
      for (final RegExpMatch token in RegExp(
        r'`([^`]+)`',
      ).allMatches(sentence.group(1)!)) {
        final String raw = token.group(1)!;
        if (raw.startsWith('_')) continue; // `_at_` 孪生键的说明，下面单独核
        final int angle = raw.indexOf('<');
        declared.add(angle < 0 ? raw : raw.substring(0, angle));
      }
    }
    expect(declared, isNotEmpty);

    final Set<String> families = <String>{
      for (final V182StateKeyFamily f in kV182StateKeyFamilies)
        if (!f.prefix.endsWith('_at_')) f.prefix,
    };
    expect(families, declared);

    // `_at_` 戳孪生键族：每一族的值键族都在声明里。
    for (final V182StateKeyFamily f in kV182StateKeyFamilies) {
      if (!f.prefix.endsWith('_at_')) continue;
      final String valueFamily = f.prefix.substring(0, f.prefix.length - 3);
      expect(declared, contains(valueFamily), reason: f.prefix);
    }
  });
}
