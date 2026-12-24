import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/batch_db_writes.dart';
import '../ratchet.dart';

/// 循环里不许逐条调有批量版的数据库单条写口。
///
/// 被守住的那类问题：给合集加一百个成员写成 `for (...) await db.addToCollection(...)`，
/// 每条各开一个事务、各落一次盘、各惊动一次监听者（书架跟着重查重建一百次）。单条写口
/// 用起来最顺手，每个新入口都会再写一遍，所以由规则拦，不靠记得。
///
/// 判据：调用 / tear-off fushi_core 里声明的、[BatchDbWrites.batchOf] 登记的实例方法，
/// 且这处代码在循环里会重复执行——`for` / `for-in` / `while` / `do` 语句的循环体、条件与
/// 更新部分、集合字面量里的 `for` 元素，或传给 `forEach` / `map` / `asyncMap` /
/// `expand` / `asyncExpand` / `Future.forEach` 的闭包。向外找到方法 / 函数声明为止；
/// 只执行一次的位置（`for-in` 的被迭代表达式、`for` 的初始化部分）不算。
///
/// 边界：循环里调的帮手函数自己再调单条写口，判不出来（那要跨函数分析）；这种帮手应当
/// 自己收一批。
class BatchDbWritesRule extends RatchetedRule {
  BatchDbWritesRule()
    : super(BatchDbWrites.ledger, description: '循环里不逐条写库，用批量写口');

  static const String ruleName = BatchDbWrites.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    '{0} is called once per loop iteration: every call opens its own '
    'transaction and wakes every listener. {1}',
    correctionMessage:
        'Collect the entries in the loop, then write them once with the batch '
        'method (see BatchDbWrites.batchOf in '
        'packages/fushi_lints/lib/src/ledger/batch_db_writes.dart).',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} per-entry write(s) in a loop ({0}) in this file '
        'but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/batch_db_writes.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final _Collector collector = _Collector();
    unit.accept(collector);
    return collector.sites;
  }
}

class _Collector extends CodeVisitor {
  final List<RuleSite> sites = <RuleSite>[];

  /// 对每个元素各跑一次闭包的方法。
  static const Set<String> _perElementMethods = <String>{
    'forEach',
    'map',
    'asyncMap',
    'expand',
    'asyncExpand',
  };

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    final String? batch = BatchDbWrites.batchOf[node.name];
    if (batch != null &&
        element is MethodElement &&
        _inFushiCore(element.library) &&
        _runsPerIteration(node)) {
      sites.add(RuleSite(node, node.name, 'Use $batch.'));
    }
    super.visitSimpleIdentifier(node);
  }

  static bool _inFushiCore(LibraryElement library) {
    final Uri uri = library.uri;
    return uri.isScheme('package') &&
        uri.pathSegments.isNotEmpty &&
        uri.pathSegments.first == 'fushi_core';
  }

  static bool _runsPerIteration(AstNode node) {
    AstNode child = node;
    for (
      AstNode? parent = node.parent;
      parent != null;
      child = parent, parent = parent.parent
    ) {
      switch (parent) {
        case MethodDeclaration():
        case ConstructorDeclaration():
        case FunctionDeclaration(parent: CompilationUnit()):
          return false;
        case ForStatement(:final AstNode body) when identical(child, body):
        case ForElement(:final AstNode body) when identical(child, body):
        case WhileStatement():
        case DoStatement():
          return true;
        case ForParts(:final NodeList<Expression> updaters, :final condition)
            when identical(child, condition) || updaters.contains(child):
          return true;
        case MethodInvocation(:final SimpleIdentifier methodName)
            when child is ArgumentList &&
                _perElementMethods.contains(methodName.name):
          return true;
        default:
      }
    }
    return false;
  }
}
