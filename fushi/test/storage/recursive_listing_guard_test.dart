// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*
// BUG-6340：dart:io 的 Directory.list / listSync 在 Windows 上走进超过 260 字符的目录就抛
// PathNotFoundException，整次遍历失败。产品代码递归列目录只走 fushi_core 的
// listTree / listTreeSync。按语法树找 `list` / `listSync` 带 `recursive:` 且不是字面量
// `false` 的调用。
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

const String _home = '../packages/fushi_core/lib/storage/long_path_tree.dart';

/// 不走公共函数的文件 → 理由。
const Map<String, String> _exempt = <String, String>{
  '../packages/fushi_layout/lib/device_fonts.dart':
      '独立排版包，不依赖 fushi_core；只列系统字体目录，读不了的目录本来就跳过',
  '../packages/fushi_lints/lib/src/gate/base_ledger.dart': '开发期检查工具，只扫仓库自己的源码',
  '../packages/fushi_lints/lib/src/gate/repo_checks.dart': '开发期检查工具，只扫仓库自己的源码',
};

class _RecursiveListings extends RecursiveAstVisitor<void> {
  int count = 0;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String name = node.methodName.name;
    if ((name == 'list' || name == 'listSync') &&
        node.argumentList.arguments.any(_isRecursive)) {
      count++;
    }
    super.visitMethodInvocation(node);
  }

  static bool _isRecursive(AstNode argument) {
    if (argument is! NamedArgument) return false;
    final Expression value = argument.argumentExpression;
    return argument.name.lexeme == 'recursive' &&
        !(value is BooleanLiteral && !value.value);
  }
}

void main() {
  test('产品代码递归列目录只走 listTree / listTreeSync', () {
    final Set<String> found = <String>{};
    for (final SourceFile file in productDartSources()) {
      if (!file.text.contains('recursive:')) continue;
      final _RecursiveListings visitor = _RecursiveListings();
      file.unit.accept(visitor);
      if (visitor.count > 0) found.add(file.path);
    }
    expect(found, contains(_home), reason: '扫描面掉了');
    expect(
      found.difference(<String>{_home, ..._exempt.keys}),
      isEmpty,
      reason:
          '改用 package:fushi_engine/storage/long_path_tree.dart 的 listTree（异步）/ '
          'listTreeSync；原来跟链接的传 followLinks: true',
    );
    expect(_exempt.keys.toSet().difference(found), isEmpty, reason: '过时的豁免，删掉');
  });
}
