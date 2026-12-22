// 每个牌组设置键要么随 apkg 导出（srsFushiExtDeckKeys），要么写明不导出的理由
// （srsFushiExtOmittedDeckKeys）。新加一个牌组键两处都没登记就红：newOrder / autoOptimize
// 曾这样漏掉，导出再导入设置就丢了（反馈 CqwolcBrHi 的审查）。
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/srs/apkg/srs_apkg_common.dart';

import '../helpers/dart_decl_ast.dart';

const String _keysFile = '../packages/fushi_srs/lib/src/field_edit.dart';

/// `SrsFieldKeys` 里 `deck*` 常量：名字 → 键（字符串字面量）。
Map<String, String> _declaredDeckKeys() {
  final CompilationUnitMember type = DartSource.file(
    _keysFile,
  ).typeDeclaration('SrsFieldKeys');
  return <String, String>{
    for (final FieldDeclaration f in nodesOf<FieldDeclaration>(type))
      for (final VariableDeclaration v in f.fields.variables)
        if (v.name.lexeme.startsWith('deck'))
          v.name.lexeme: (v.initializer! as StringLiteral).stringValue!,
  };
}

void main() {
  final Map<String, String> declared = _declaredDeckKeys();

  test('扫到了牌组键（空转哨兵）', () {
    expect(declared.length, greaterThanOrEqualTo(20));
    expect(declared['deckNewOrder'], 'newOrder');
  });

  test('每个牌组键要么随 apkg 导出，要么写明不导出的理由', () {
    final Set<String> known = <String>{
      ...srsFushiExtDeckKeys,
      ...srsFushiExtOmittedDeckKeys.keys,
    };
    expect(
      <String>[
        for (final MapEntry<String, String> k in declared.entries)
          if (!known.contains(k.value)) '${k.key}（${k.value}）',
      ],
      isEmpty,
      reason:
          '新的牌组设置登记进 srsFushiExtDeckKeys；确实不该带的登记进 '
          'srsFushiExtOmittedDeckKeys 并写明理由（srs_apkg_common.dart）',
    );
    expect(known.difference(declared.values.toSet()), isEmpty);
  });

  test('两张表不重叠、不重复，理由不留空', () {
    expect(srsFushiExtDeckKeys.toSet().length, srsFushiExtDeckKeys.length);
    expect(
      srsFushiExtDeckKeys.toSet().intersection(
        srsFushiExtOmittedDeckKeys.keys.toSet(),
      ),
      isEmpty,
    );
    for (final MapEntry<String, String> e
        in srsFushiExtOmittedDeckKeys.entries) {
      expect(e.value.trim(), isNotEmpty, reason: e.key);
    }
  });
}
