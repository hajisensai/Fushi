// 守卫：test/ 下基于 `package:analyzer` 语法树的守卫取接收者一律经
// `test/helpers/ast_receiver.dart`（或 `realTarget`），不直接读 `.target`。
//
// `MethodInvocation` / `PropertyAccess` / `IndexExpression` 的 `.target` 在级联段里是
// null（`backend..pauseTorrent(id)`），接收者在外层 `CascadeExpression.target` 上。拿
// `.target == null` 当「裸调用」、拿 `.target != null` 当「成员调用」的判据，碰到级联
// 就判反：PR #4783 复审实测 `backend..pauseTorrent(plan.id)` 让
// torrent_pause_wiring_guard 两层都绿着漏过。同一写法当时还在 motion_gate_scan
// （门控入口 / `fushiMotionEnabled` / `Duration(…)` 的裸调用判据、调用名）与
// raw_status_branch_scan 里，一并改走 [receiverOf] / [isBareCall]。
//
// 判据按语法树：被扫文件（import 了 analyzer 的 AST）里一切 `x.target` / `x?.target`
// 属性读，以及对 `MethodInvocation` / `PropertyAccess` / `IndexExpression` 的对象模式
// 解构出 `target` 字段，都算。级联表达式自己的目标也经 [receiverOf] 取，所以不用按
// 接收者类型（未解析树里拿不到）区分。
//
// tests-for-changes: fushi/test/**
// tests-for-changes: packages/*/test/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// 唯一允许读 `.target` 的文件：接收者 helper 本体。
const String _helperPath = 'test/helpers/ast_receiver.dart';

/// 被扫的树（相对 fushi/）：app 的测试与每个包的测试。
List<String> _scanRoots() => <String>[
  'test',
  for (final Directory pkg in Directory(
    '../packages',
  ).listSync().whereType<Directory>())
    if (Directory(p.join(pkg.path, 'test')).existsSync())
      p.join(pkg.path, 'test'),
];

/// 节点类型里 `.target` 在级联段为 null 的那几种。
const Set<String> _cascadableNodes = <String>{
  'MethodInvocation',
  'PropertyAccess',
  'IndexExpression',
};

/// [source] 里直接取 `.target` 的行号（空 = 通过）。
List<int> rawTargetReads(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _TargetReadScan scan = _TargetReadScan();
  unit.accept(scan);
  return <int>{
    for (final AstNode n in scan.hits)
      unit.lineInfo.getLocation(n.offset).lineNumber,
  }.toList()..sort();
}

final class _TargetReadScan extends RecursiveAstVisitor<void> {
  final List<AstNode> hits = <AstNode>[];

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (node.identifier.name == 'target') hits.add(node);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (node.propertyName.name == 'target') hits.add(node);
    super.visitPropertyAccess(node);
  }

  @override
  void visitObjectPattern(ObjectPattern node) {
    if (_cascadableNodes.contains(node.type.name.lexeme)) {
      for (final PatternField f in node.fields) {
        if (f.effectiveName == 'target') hits.add(f);
      }
    }
    super.visitObjectPattern(node);
  }
}

bool _importsAnalyzerAst(String source) =>
    source.contains("'package:analyzer/dart/ast/ast.dart'");

void main() {
  test('判定函数认得 .target 的几种读法（变异自测）', () {
    expect(
      rawTargetReads('bool f(MethodInvocation n) => n.target == null;'),
      <int>[1],
    );
    expect(rawTargetReads('Object? f(PropertyAccess? n) => n?.target;'), <int>[
      1,
    ]);
    expect(
      rawTargetReads('Object? f(Object n) => (n as IndexExpression).target;'),
      <int>[1],
    );
    expect(
      rawTargetReads('''
Object? f(Object n) => switch (n) {
  MethodInvocation(:final Expression? target) => target,
  PropertyAccess(target: final Expression? t) => t,
  _ => null,
};
'''),
      <int>[2, 3],
    );
    // 正当写法：realTarget、helper、级联表达式的模式解构不算。
    expect(
      rawTargetReads('''
bool a(MethodInvocation n) => n.realTarget == null;
bool b(MethodInvocation n) => isBareCall(n) && receiverOf(n) != null;
Object c(Object n) => switch (n) {
  CascadeExpression(:final Expression target) => target,
  _ => n,
};
'''),
      isEmpty,
    );
  });

  test('test/ 下的 AST 守卫不直接读 .target（经 receiverOf / isBareCall）', () {
    final Map<String, List<int>> offenders = <String, List<int>>{};
    int scanned = 0;
    for (final String root in _scanRoots()) {
      for (final File f
          in Directory(root)
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart'))) {
        final String rel = p.relative(f.path).replaceAll('\\', '/');
        if (rel == _helperPath) continue;
        final String source = f.readAsStringSync();
        if (!_importsAnalyzerAst(source)) continue;
        scanned++;
        final List<int> lines = rawTargetReads(source);
        if (lines.isNotEmpty) offenders[rel] = lines;
      }
    }
    // 对照：确实扫到了那几份 AST 守卫（判据没被改成什么都不扫）。
    expect(scanned, greaterThanOrEqualTo(4), reason: '没扫到 AST 守卫');
    expect(
      offenders,
      isEmpty,
      reason:
          '级联段的 .target 是 null：取接收者用 test/helpers/ast_receiver.dart 的 '
          'receiverOf / isBareCall（包内测试用 realTarget）',
    );
    // helper 本体确实还在用 .target（对照：判据认得它）。
    expect(rawTargetReads(File(_helperPath).readAsStringSync()), isNotEmpty);
  });
}
