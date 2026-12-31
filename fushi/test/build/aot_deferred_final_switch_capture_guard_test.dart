// tests-for-changes: fushi/integration_test/**
// tests-for-changes: fushi/lib/**
// tests-for-changes: third_party/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/lib/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';

/// 守卫：**推迟赋值的 `final` 局部变量在 `switch` 语句里赋值、之后又被闭包捕获**
/// ——这个形状在 Dart 3.14.0 的 AOT 编译器里会崩（dart-lang/sdk#64917）。
///
/// ## 起因（BUG-5204）
///
/// Flutter 3.50.0（Dart 3.14.0）下，`home_page.dart` 的
/// `_openRemoteAiVideoAcquisition` 让全平台 release 构建在 `gen_snapshot` 里挂掉：
///
///     linearscan.cc: 3013: error: unreachable code
///
/// CFE 把穷尽的 pattern `switch` 降成一串 `if`，最后一个 case 的 `if` 不带
/// else，于是「唯一一次初始化写入」在 IL 里并不支配后面的读；被闭包捕获的
/// 变量住在 Context 里，`LoadFieldInstr::Canonicalize` 却把那次写入的值直接转发
/// 给读，生成了「使用不被定义支配」的非法 IL，寄存器分配时崩。上游修复是
/// dart-lang/sdk@7848cfe821d（"[vm/compiler] Fix forwarding of initializing
/// stores"，2026-11-13 进 main），截至 2026-11-15 还没有含它的 Dart 3.14.x /
/// Flutter 3.50.x 补丁版。
///
/// **debug 运行、`flutter analyze`、`flutter test` 全绿，只有 release AOT 会崩**
/// （JIT 不走这条优化），所以必须靠源码守卫在 PR 阶段拦住。
///
/// ## 规则
///
/// 扫描范围是所有会进 AOT 的 Dart 源：`fushi/lib`、`packages/*/lib`、
/// `third_party/*/lib`（vendored 插件同样编进 release 快照），以及
/// `fushi/integration_test`（profile 模式的性能测试走 AOT）。这些目录里，没有
/// 初始值的 `final` 局部变量若在随后的 `switch` 语句里被赋值，就不能再被闭包
/// （`() {}` / `() =>` / 局部函数）引用。
/// 改写成不推迟赋值的形状：把每个 case 的后续工作挪进 case 里（或抽成方法），
/// 或者用 `switch` 表达式在声明处直接取值。
///
/// 清理条件：Flutter 升到所带 Dart 含 7848cfe821d 的补丁版后，本守卫可删；
/// 已改写的代码不必还原。
void main() {
  group('scanner self-check', () {
    test('flags the upstream repro shape', () {
      const String source = '''
class Picker {
  void onSelected(Opt opt) {
    final Object value;
    switch (opt) {
      case Query(:final text):
        print(text);
        return;
      case Item(value: final picked):
        value = picked;
    }
    run(() {
      committed = value;
    });
    print(value);
  }
}
''';
      expect(findDeferredFinalSwitchCaptures(source), <String>['value']);
    });

    test('flags arrow-closure capture inside a call argument', () {
      const String source = '''
  Future<void> open(Outcome outcome) async {
    final Target target;
    switch (outcome) {
      case Available(:final Target t):
        target = t;
      case Unavailable():
        return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => Page(label: target.label),
      ),
    );
  }
''';
      expect(findDeferredFinalSwitchCaptures(source), <String>['target']);
    });

    test('ignores deferred finals that no closure reads', () {
      const String source = '''
  Future<void> open(Outcome outcome) async {
    final Target target;
    switch (outcome) {
      case Available(:final Target t):
        target = t;
      case Unavailable():
        return;
    }
    if (!target.supports('x')) {
      return;
    }
    use(target);
  }
''';
      expect(findDeferredFinalSwitchCaptures(source), isEmpty);
    });

    test('ignores switch expressions and named arguments', () {
      const String source = '''
  Widget build(Kind kind) {
    final String label = switch (kind) {
      Kind.a => 'a',
      Kind.b => 'b',
    };
    return Builder(builder: (_) => Text(label));
  }
  void other(Kind kind) {
    final int target;
    switch (kind) {
      case Kind.a:
        target = 1;
      case Kind.b:
        target = 2;
    }
    run(() => call(target: 3));
    print(target);
  }
''';
      expect(findDeferredFinalSwitchCaptures(source), isEmpty);
    });
  });

  test('进 AOT 的代码里没有「推迟赋值 final + switch 赋值 + 闭包捕获」（#64917）', () {
    final List<String> roots = <String>['lib', 'integration_test'];
    for (final String parent in <String>['../packages', '../third_party']) {
      final Directory dir = Directory(parent);
      expect(dir.existsSync(), isTrue, reason: dir.absolute.path);
      for (final FileSystemEntity entity in dir.listSync()) {
        if (entity is Directory) {
          final String lib = '${entity.path}/lib';
          if (Directory(lib).existsSync()) roots.add(lib);
        }
      }
    }
    expect(
      Directory(roots.first).existsSync() && Directory(roots[1]).existsSync(),
      isTrue,
    );
    expect(
      roots.where(
        (String d) => d.replaceAll(r'\', '/').startsWith('../third_party/'),
      ),
      isNotEmpty,
      reason: 'vendored 插件同样编进 release AOT，必须在扫描范围内',
    );
    int scanned = 0;
    final List<String> offenders = <String>[];
    for (final SourceFile src in <SourceFile>[
      for (final String corpusRoot in roots) ...dartSourcesUnder(corpusRoot),
    ]) {
      scanned++;
      for (final String name in findDeferredFinalSwitchCaptures(src.text)) {
        offenders.add('${src.path}: $name');
      }
    }
    expect(scanned, greaterThan(3000), reason: '扫描根目录找错了');
    expect(
      offenders,
      isEmpty,
      reason:
          '以下推迟赋值的 final 在 switch 语句里赋值、又被闭包捕获，'
          'Dart 3.14.0 release AOT 会崩在 linearscan.cc:3013'
          '（dart-lang/sdk#64917，debug / analyze / test 都看不出来）。'
          '把后续工作挪进 case 或改用 switch 表达式：\n${offenders.join('\n')}',
    );
  });
}

/// 返回 [source] 里命中 #64917 形状的变量名（按语法树解析）。
List<String> findDeferredFinalSwitchCaptures(String source) {
  if (!source.contains('final') || !source.contains('switch')) {
    return const <String>[];
  }
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final List<String> hits = <String>[];
  // 语句表有两种宿主：块与 switch 的 case 体（case 体不包 Block）。
  final List<NodeList<Statement>> statementLists = <NodeList<Statement>>[
    for (final Block block in nodesOf<Block>(unit)) block.statements,
    for (final SwitchMember member in nodesOf<SwitchMember>(unit))
      member.statements,
  ];
  for (final NodeList<Statement> stmts in statementLists) {
    for (int i = 0; i < stmts.length; i++) {
      final Statement stmt = stmts[i];
      if (stmt is! VariableDeclarationStatement) continue;
      final VariableDeclarationList decls = stmt.variables;
      if (!decls.isFinal || decls.isLate) continue;
      for (final VariableDeclaration v in decls.variables) {
        if (v.initializer != null) continue;
        final String name = v.name.lexeme;
        int switchIndex = -1;
        for (int j = i + 1; j < stmts.length; j++) {
          final Statement next = stmts[j];
          if (next is SwitchStatement) {
            if (_assignsVariable(next, name)) {
              switchIndex = j;
              break;
            }
          } else if (_assignsVariable(next, name)) {
            break; // 赋值不在 switch 里：不是这个形状。
          }
        }
        if (switchIndex < 0) continue;
        final bool captured = stmts
            .skip(switchIndex + 1)
            .any((Statement s) => _capturedInClosure(s, name));
        if (captured) hits.add(name);
      }
    }
  }
  return hits;
}

bool _assignsVariable(AstNode scope, String name) {
  for (final AssignmentExpression assign in nodesOf<AssignmentExpression>(
    scope,
  )) {
    if (assign.operator.lexeme != '=') continue;
    final Expression lhs = assign.leftHandSide;
    if (lhs is! SimpleIdentifier || lhs.name != name) continue;
    if (_isShadowedBetween(lhs, scope, name)) continue;
    return true;
  }
  return false;
}

bool _capturedInClosure(Statement stmt, String name) {
  for (final FunctionExpression fn in nodesOf<FunctionExpression>(stmt)) {
    for (final SimpleIdentifier id in nodesOf<SimpleIdentifier>(fn.body)) {
      if (id.thisOrAncestorOfType<Comment>() != null) continue;
      if (id.name != name) continue;
      if (!_isVariableReference(id)) continue;
      if (_isShadowedBetween(id, stmt, name)) continue;
      return true;
    }
  }
  return false;
}

bool _isVariableReference(SimpleIdentifier id) {
  final AstNode? parent = id.parent;
  if (parent is PropertyAccess && identical(parent.propertyName, id)) {
    return false;
  }
  if (parent is PrefixedIdentifier && identical(parent.identifier, id)) {
    return false;
  }
  if (parent is MethodInvocation &&
      identical(parent.methodName, id) &&
      !isBareCall(parent)) {
    return false;
  }
  if (parent is Label) return false;
  return true;
}

bool _isShadowedBetween(AstNode node, AstNode stopAt, String name) {
  for (AstNode? p = node.parent; p != null && p != stopAt; p = p.parent) {
    switch (p) {
      case FunctionExpression(:final FormalParameterList? parameters):
        if (parameters != null &&
            parameters.parameters.any(
              (FormalParameter f) => f.name?.lexeme == name,
            )) {
          return true;
        }
      case Block(:final NodeList<Statement> statements):
        for (final Statement s in statements) {
          if (s.offset >= node.offset) break;
          if (s is VariableDeclarationStatement &&
              s.variables.variables.any(
                (VariableDeclaration v) => v.name.lexeme == name,
              )) {
            return true;
          }
          if (s is FunctionDeclarationStatement &&
              s.functionDeclaration.name.lexeme == name) {
            return true;
          }
        }
      case CatchClause():
        if (p.exceptionParameter?.name.lexeme == name ||
            p.stackTraceParameter?.name.lexeme == name) {
          return true;
        }
      case ForStatement(:final ForLoopParts forLoopParts):
        if (_forLoopDeclares(forLoopParts, name)) return true;
      case ForElement(:final ForLoopParts forLoopParts):
        if (_forLoopDeclares(forLoopParts, name)) return true;
      case SwitchPatternCase(:final GuardedPattern guardedPattern):
        if (_patternDeclares(guardedPattern.pattern, name)) return true;
      case SwitchExpressionCase(:final GuardedPattern guardedPattern):
        if (_patternDeclares(guardedPattern.pattern, name)) return true;
      case IfStatement(:final CaseClause? caseClause):
        if (caseClause != null &&
            _patternDeclares(caseClause.guardedPattern.pattern, name)) {
          return true;
        }
      case IfElement(:final CaseClause? caseClause):
        if (caseClause != null &&
            _patternDeclares(caseClause.guardedPattern.pattern, name)) {
          return true;
        }
      default:
        break;
    }
  }
  return false;
}

bool _forLoopDeclares(ForLoopParts parts, String name) => switch (parts) {
  ForPartsWithDeclarations(:final VariableDeclarationList variables) =>
    variables.variables.any((VariableDeclaration v) => v.name.lexeme == name),
  ForEachPartsWithDeclaration(:final DeclaredIdentifier loopVariable) =>
    loopVariable.name.lexeme == name,
  ForEachPartsWithPattern(:final DartPattern pattern) => _patternDeclares(
    pattern,
    name,
  ),
  _ => false,
};

bool _patternDeclares(DartPattern pattern, String name) =>
    nodesOf<DeclaredVariablePattern>(
      pattern,
    ).any((DeclaredVariablePattern d) => d.name.lexeme == name);
