import 'dart:io';

import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:test/test.dart';

/// 复习的「单词字段」按字段名认（BUG-5816）：名单的唯一登记源是字段角色表的
/// [FieldRoleConsumer.reviewWordField]，真正做判断的是 Rust 内核里的副本
/// （`native/fushi_fsrs/src/registers.rs` 的 `WORD_FIELD_NAMES`，笔记缓存 `term_key` 按它算）。
/// 这里钉住完整投影，并逐字对 Rust 副本：改了一边没改另一边就红。
void main() {
  /// [FieldRoleConsumer.reviewWordField] 认成单词（[FushiFieldRole.term]）的全部名字（已归一）。
  Set<String> dartNames() => <String>{
    for (final String n in fieldRoleRecognizedNames(
      FieldRoleConsumer.reviewWordField,
    ))
      if (fieldRoleFor(n, FieldRoleConsumer.reviewWordField) ==
          FushiFieldRole.term)
        n,
  };

  /// Rust `WORD_FIELD_NAMES` 数组里的字符串字面量。
  Set<String> rustNames() {
    final String src = File(
      '../../native/fushi_fsrs/src/registers.rs',
    ).readAsStringSync();
    final RegExpMatch? block = RegExp(
      r'const WORD_FIELD_NAMES: &\[&str\] = &\[(.*?)\];',
      dotAll: true,
    ).firstMatch(src);
    expect(block, isNotNull, reason: 'registers.rs 里找不到 WORD_FIELD_NAMES');
    return <String>{
      for (final RegExpMatch m in RegExp(r'"([^"]*)"').allMatches(block![1]!))
        m[1]!,
    };
  }

  test('the review word field consumer recognizes exactly these names', () {
    expect(dartNames(), <String>{
      'expression',
      'term',
      'word',
      'vocab',
      'vocabulary',
      'headword',
      'front',
      'target',
      'targetword',
      '单词',
      '單詞',
      '生词',
      '词语',
      '詞語',
      '単語',
      '見出し語',
      '词汇',
      '語彙',
      '正面',
      '表面',
      '단어',
    });
    // 汉字卡组的字段是单个汉字，不是挖过的词。
    expect(fieldRoleFor('Kanji', FieldRoleConsumer.reviewWordField), isNull);
    expect(
      fieldRoleFor(' Target_Word ', FieldRoleConsumer.reviewWordField),
      FushiFieldRole.term,
    );
  });

  test('the Rust copy matches the registry', () {
    expect(rustNames(), dartNames());
  });
}
