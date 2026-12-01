import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/sync_kernel_write_marked.dart';
import '../ratchet.dart';
import 'sync_kernel_ast.dart';

/// fushi_core 里写同步内核表的声明都带 `@writesSyncKernelTable`，不写的不带（架构重构 B7
/// 第 4 次复审）。
///
/// 「这个 DAO 写不写内核表」以前由备份合并规则按方法名正则猜，名字对不上形状的写 DAO
/// （`confirmMediaLink`、`replaceCollectionTombstonesFor`……）就漏网。现在由定义处派生：
/// 本规则逐个看 fushi_core 的方法 / 函数 / getter 的体，找到写内核表的证据就要求带标注，
/// 备份合并规则（`fushi_backup_merge_kernel_tables`）只认标注。内核表集合与标注类名在
/// `BackupMergeKernelTables` 写一次。
///
/// 写的证据（体内任一处，含闭包；都按解析结果认）：
/// - 内核表的 Companion（写入载荷）；
/// - 内核表对象用在读以外的地方：读 = 取成员（列、`select()` 等非写成员）、作为
///   `select` / `selectOnly` / 各种 join / `alias` / `readTable(OrNull)` /
///   `TableUpdateQuery.onTable` / `onAllTables` 的实参（或装在它们实参的集合字面量里）、
///   `readsFrom:` 集合里的元素、赋给别名变量（别名的每次使用再单独判）；其余（`into(t)`、
///   `update(t)`、`delete(t)`、`batch.insert(t, …)`、传给别的函数、`m.createTable(t)`……）
///   一律算写；
/// - 常量求值后拼得出内核表名、又带写动词（insert / update / delete / replace）或以求不出
///   的段开头（动词可能在里面）的 SQL 字符串；
/// - 引用了带标注的声明（[marksKernelWrite]，含被覆盖的超类成员）——标注因此沿调用链
///   传递，间接写的也标上。
///
/// 没有体的声明（抽象 / external）不查。
class SyncKernelWriteMarkedRule extends RatchetedRule {
  SyncKernelWriteMarkedRule()
    : super(
        SyncKernelWriteMarks.ledger,
        description: '写同步内核表的声明带 @writesSyncKernelTable',
      );

  static const String ruleName = SyncKernelWriteMarks.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    'Sync-kernel write marking ({0}): {1}',
    correctionMessage:
        'Mark the enclosing declaration @writesSyncKernelTable when it writes a '
        'sync-kernel table (directly or through a marked declaration); drop the '
        'mark when it does not.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} reference(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/sync_kernel_write_marked.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final _Declarations declarations = _Declarations(StringEvaluator(unit));
    unit.accept(declarations);
    return declarations.sites;
  }
}

/// 逐个顶层函数 / 成员（方法、getter、setter）看体。局部函数算进外层声明的体。
class _Declarations extends RecursiveAstVisitor<void> {
  _Declarations(this.strings);

  final StringEvaluator strings;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    _check(node.metadata, node.name.lexeme, node.functionExpression.body);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    _check(node.metadata, node.name.lexeme, node.body);
  }

  void _check(NodeList<Annotation> metadata, String name, FunctionBody body) {
    if (body is EmptyFunctionBody || body is NativeFunctionBody) return;
    final _Evidence evidence = _Evidence(strings);
    body.accept(evidence);
    final Annotation? mark = writeMarkOf(metadata);
    final ({AstNode node, String what})? first = evidence.first;
    if (first != null && mark == null) {
      sites.add(
        RuleSite(
          first.node,
          SyncKernelWriteMarks.unmarkedKind,
          '$name writes a sync-kernel table (${first.what}) but is not marked '
          '@writesSyncKernelTable',
        ),
      );
    } else if (first == null && mark != null) {
      sites.add(
        RuleSite(
          mark,
          SyncKernelWriteMarks.unneededKind,
          '$name is marked @writesSyncKernelTable but writes no sync-kernel '
          'table',
        ),
      );
    }
  }
}

/// 在一个声明体里找第一处写内核表的证据。
class _Evidence extends GeneralizingAstVisitor<void> {
  _Evidence(this.strings);

  final StringEvaluator strings;
  ({AstNode node, String what})? first;

  /// 表对象上的写成员（drift 的 `TableStatements` 扩展）。
  static const Set<String> _writeMembers = <String>{
    'insert',
    'insertOne',
    'insertAll',
    'insertOnConflictUpdate',
    'insertReturning',
    'insertReturningOrNull',
    'update',
    'delete',
    'deleteWhere',
    'deleteAll',
    'replace',
  };

  /// 只读地拿表对象当实参的调用 / 构造。
  static const Set<String> _readCalls = <String>{
    'select',
    'selectOnly',
    'innerJoin',
    'leftOuterJoin',
    'crossJoin',
    'alias',
    'onTable',
    'onAllTables',
    'readTable',
    'readTableOrNull',
  };

  static final RegExp _writeVerb = RegExp(
    r'\b(insert|update|delete|replace)\b',
  );

  void _found(AstNode node, String what) {
    first ??= (node: node, what: what);
  }

  @override
  void visitComment(Comment node) {}

  @override
  void visitExpression(Expression node) {
    if (first != null) return;
    if (isStringExpression(node) && !insideStringExpression(node)) {
      final String text = strings.evaluate(node);
      final String? table = spelledKernelTable(text);
      if (table != null &&
          (_writeVerb.hasMatch(text) || text.trimLeft().startsWith(wildcard))) {
        _found(node, 'SQL on "$table"');
      }
    }
    final KernelTableType? kernel = kernelTableOfType(node.staticType);
    if (kernel != null && !parentHasSameKernelType(node)) {
      if (kernel.companion) {
        _found(node, 'companion of "${kernel.table}"');
      } else if (!_readUse(node)) {
        _found(node, 'table object "${kernel.table}"');
      }
    }
    super.visitExpression(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (first == null &&
        !node.inDeclarationContext() &&
        marksKernelWrite(node.element)) {
      _found(node, 'calls ${node.name}');
    }
    super.visitSimpleIdentifier(node);
  }

  static bool _readUse(Expression node) {
    AstNode child = node;
    AstNode? parent = node.parent;
    while (parent is ParenthesizedExpression) {
      child = parent;
      parent = parent.parent;
    }
    return switch (parent) {
      PropertyAccess(:final Expression? target) => identical(target, child),
      PrefixedIdentifier(:final SimpleIdentifier prefix) => identical(
        prefix,
        child,
      ),
      MethodInvocation(
        :final Expression? target,
        :final SimpleIdentifier methodName,
      )
          when identical(target, child) =>
        !_writeMembers.contains(methodName.name),
      VariableDeclaration(:final Expression? initializer) => identical(
        initializer,
        child,
      ),
      AssignmentExpression(:final Expression rightHandSide) => identical(
        rightHandSide,
        child,
      ),
      ArgumentList() => _readCalls.contains(_callName(parent.parent)),
      final TypedLiteral literal => _literalIsRead(literal),
      _ => false,
    };
  }

  /// 装着表对象的集合字面量是只读的：`readsFrom:` 的实参，或只读调用
  /// （`TableUpdateQuery.onAllTables([...])` 等）的实参。
  static bool _literalIsRead(TypedLiteral literal) => switch (literal.parent) {
    NamedArgument(:final Token name) => name.lexeme == 'readsFrom',
    ArgumentList(:final AstNode? parent) => _readCalls.contains(
      _callName(parent),
    ),
    _ => false,
  };

  static String? _callName(AstNode? call) => switch (call) {
    MethodInvocation(:final SimpleIdentifier methodName) => methodName.name,
    InstanceCreationExpression(:final ConstructorName constructorName) =>
      constructorName.name?.name,
    _ => null,
  };
}
