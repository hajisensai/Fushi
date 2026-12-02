import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/backup_merge_database_handle.dart';
import '../ratchet.dart';

/// 备份合并引擎里没有数据库句柄（架构重构 B7 收口，backup-merge-reimplements-sync）。
///
/// 「备份合并不直接写同步内核的表、只经内核落地函数写」是结构保证的：引擎
/// （`fushi/lib/src/sync/backup_merge/`）只拿门面 `BackupMergeTarget`（本库）与
/// `BackupMergeSource`（备份库的只读视图），门面把数据库藏在私有字段里，写内核表的入口只有
/// 内核落地函数与三个点名的入口；原始 SQL 写入的目标表只能是门面库里 sealed 的
/// `BackupMergeWriteTarget`（非内核表 + 临时表），引擎在编译期写不出别的目标。
///
/// 这条规则只守结构的前提——引擎里拿不到数据库：
/// - [BackupMergeDatabaseHandle.handleKind]：静态类型是数据库句柄（本身或超类型是
///   [BackupMergeDatabaseHandle.handleTypes] 之一，`FushiDatabase`、DAO、drift 执行器、
///   sqlite3 连接都在内）的表达式，以及写出这种类型的类型注解（字段、形参、局部变量、
///   类型实参）。换回 `FushiDatabase` 参数、从全局单例 / 别的对象的 getter 拿库、经
///   `as` 转回来，都在这里红。
/// - [BackupMergeDatabaseHandle.dynamicKind]：动态调用——接收者 / 被调值的静态类型是
///   `dynamic` 或 `Function`。数据库被擦成 `Object` 再 `as dynamic` 调就看不出类型了。
///
/// 不再追「哪些 DAO 写内核表」：引擎没有库，任何 DAO 都调不到；门面上的写入口是一张
/// 固定的、在一个文件里审查的表。
class BackupMergeDatabaseHandleRule extends RatchetedRule {
  BackupMergeDatabaseHandleRule()
    : super(BackupMergeDatabaseHandle.ledger, description: '备份合并引擎不持有数据库');

  static const String ruleName = BackupMergeDatabaseHandle.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    'Backup merge must not hold a database ({0}): {1}',
    correctionMessage:
        'Go through BackupMergeTarget / BackupMergeSource '
        '(fushi/lib/src/sync/backup_merge_target.dart); add the entry there '
        'if it is missing.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} site(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/backup_merge_database_handle.dart.',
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

/// [type] 是数据库句柄：本身或某个超类型是 [BackupMergeDatabaseHandle.handleTypes] 里的类。
bool isDatabaseHandleType(DartType? type) {
  if (type is! InterfaceType) return false;
  bool named(InterfaceType t) {
    final String uri = t.element.library.uri.toString();
    for (final MapEntry<String, Set<String>> e
        in BackupMergeDatabaseHandle.handleTypes.entries) {
      if (uri.startsWith(e.key) && e.value.contains(t.element.name)) {
        return true;
      }
    }
    return false;
  }

  return named(type) || type.allSupertypes.any(named);
}

bool _isDynamicCallee(DartType? type) =>
    type is DynamicType || (type is InterfaceType && type.isDartCoreFunction);

class _Collector extends CodeGeneralizingVisitor {
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitDirective(Directive node) {}

  @override
  void visitExpression(Expression node) {
    if (isDatabaseHandleType(node.staticType) && !_parentIsHandle(node)) {
      sites.add(
        RuleSite(
          node,
          BackupMergeDatabaseHandle.handleKind,
          'this expression is a ${node.staticType}',
        ),
      );
    }
    final String? dynamicCall = _dynamicCall(node);
    if (dynamicCall != null) {
      sites.add(
        RuleSite(node, BackupMergeDatabaseHandle.dynamicKind, dynamicCall),
      );
    }
    super.visitExpression(node);
  }

  @override
  void visitNamedType(NamedType node) {
    if (isDatabaseHandleType(node.type)) {
      sites.add(
        RuleSite(
          node,
          BackupMergeDatabaseHandle.handleKind,
          'the type ${node.type} is a database handle',
        ),
      );
    }
    super.visitNamedType(node);
  }

  /// 同一个句柄值的外层表达式已经报过（`(db)`、`db!`、`a.db` 里的 `a.db`），内层不重复报。
  static bool _parentIsHandle(Expression node) {
    final AstNode? parent = node.parent;
    return parent is Expression &&
        (parent is ParenthesizedExpression ||
            parent is PostfixExpression ||
            parent is PropertyAccess && parent.propertyName == node ||
            parent is PrefixedIdentifier && parent.identifier == node) &&
        isDatabaseHandleType(parent.staticType);
  }

  static String? _dynamicCall(Expression node) {
    switch (node) {
      case MethodInvocation(:final Expression? realTarget):
        if (realTarget != null && realTarget.staticType is DynamicType) {
          return 'dynamic call to ${node.methodName.name}';
        }
        if (realTarget == null &&
            node.methodName.element == null &&
            _isDynamicCallee(node.methodName.staticType)) {
          return 'dynamic call to ${node.methodName.name}';
        }
      case PropertyAccess(:final Expression realTarget):
        if (realTarget.staticType is DynamicType) {
          return 'dynamic access to ${node.propertyName.name}';
        }
      case PrefixedIdentifier(:final SimpleIdentifier prefix):
        if (prefix.staticType is DynamicType) {
          return 'dynamic access to ${node.identifier.name}';
        }
      case FunctionExpressionInvocation(:final Expression function):
        if (_isDynamicCallee(function.staticType)) {
          return 'dynamic call of a ${function.staticType} value';
        }
      default:
        break;
    }
    return null;
  }
}
