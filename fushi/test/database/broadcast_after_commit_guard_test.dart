// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**

/// 守卫（BUG-6429）：库事务体里不直接发进程内「已变更」广播，一律经
/// `FushiDatabase.afterCommit`。
///
/// 事务体里直接 `xxxRevision.value++` / `notifyListeners()`，监听者会在提交之前读库，
/// 而且继承这个事务的 Zone：它异步发起的查询落进一个很快就结束的事务。BUG-6429 里词典
/// 仓库唯一的元数据写队列因此停死，导入 / 排序 / 开关词典全部卡住。
///
/// 「事务体」按语法认：传给 [_transactionEntries] 的实参，以及收 `HostKeyedScope` 参数的
/// 函数（它只在 `updateHostKeyedState` 的事务里被调用——BUG-6429 就是这种：函数自己的
/// 事务已经结束，外面还套着一层）。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/syntactic_entity.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

const Set<String> _transactionEntries = <String>{
  'transaction',
  'writeLockedTransaction',
  'capturePreferenceVersions',
  'restorePreferenceVersions',
  'updateHostKeyedState',
  'runInHostKeyedScope',
};

final class _Finder extends RecursiveAstVisitor<void> {
  final List<String> violations = <String>[];
  int _depth = 0;

  void _inside(void Function() visit) {
    _depth++;
    visit();
    _depth--;
  }

  static bool _takesScope(FormalParameterList? parameters) =>
      parameters?.parameters.any(
        (FormalParameter p) => RegExp(r'\bHostKeyedScope\b').hasMatch('$p'),
      ) ??
      false;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String name = node.methodName.name;
    if (name == 'afterCommit') return;
    if (_depth > 0 && name == 'notifyListeners') violations.add('$node');
    if (!_transactionEntries.contains(name)) {
      super.visitMethodInvocation(node);
      return;
    }
    for (final SyntacticEntity child in node.childEntities) {
      if (child is ArgumentList) {
        _inside(() => child.accept(this));
      } else if (child is AstNode) {
        child.accept(this);
      }
    }
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) =>
      _takesScope(node.parameters)
      ? _inside(() => super.visitMethodDeclaration(node))
      : super.visitMethodDeclaration(node);

  @override
  void visitFunctionExpression(FunctionExpression node) =>
      _takesScope(node.parameters)
      ? _inside(() => super.visitFunctionExpression(node))
      : super.visitFunctionExpression(node);

  static bool _isRevision(Expression target) =>
      RegExp(r'Revision\.value$', caseSensitive: false).hasMatch('$target');

  @override
  void visitPostfixExpression(PostfixExpression node) {
    if (_depth > 0 && _isRevision(node.operand)) violations.add('$node');
    super.visitPostfixExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    if (_depth > 0 && _isRevision(node.operand)) violations.add('$node');
    super.visitPrefixExpression(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    if (_depth > 0 && _isRevision(node.leftHandSide)) violations.add('$node');
    super.visitAssignmentExpression(node);
  }
}

List<String> _violationsIn(CompilationUnit unit) {
  final _Finder finder = _Finder();
  unit.accept(finder);
  return finder.violations;
}

void main() {
  test('事务体里没有直接发出的广播', () {
    final RegExp mayMatch = RegExp(
      '${_transactionEntries.map((String e) => '\\b$e\\b').join('|')}'
      r'|\bHostKeyedScope\b',
    );
    int scanned = 0;
    final List<String> violations = <String>[];
    for (final SourceFile file in productDartSources()) {
      if (!mayMatch.hasMatch(file.text)) continue;
      scanned++;
      for (final String v in _violationsIn(file.unit)) {
        violations.add('${file.path}: $v');
      }
    }
    expect(scanned, greaterThan(50), reason: '扫描面空了，守卫没在干活');
    expect(violations, isEmpty, reason: '改成 db.afterCommit(() => ...)');
  });

  test('判据认得出坏写法、放过经 afterCommit 的写法', () {
    List<String> check(String source) =>
        _violationsIn(parseString(content: source).unit);
    expect(
      check('''
Future<void> reconcile(HostKeyedScope scope) async {
  await scope.db.transaction(() async {});
  catalogRevision.value++;
}
Future<void> direct(dynamic db) => db.transaction(() async {
  A.revision.value += 1;
  notifyListeners();
});
'''),
      hasLength(3),
    );
    expect(
      check('''
Future<void> reconcile(HostKeyedScope scope) async {
  scope.db.afterCommit(() => catalogRevision.value++);
}
Future<void> after(dynamic db) async {
  await db.transaction(() async {});
  catalogRevision.value++;
}
'''),
      isEmpty,
    );
  });
}
