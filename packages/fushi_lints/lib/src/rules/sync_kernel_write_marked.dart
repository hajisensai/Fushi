import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/sync_kernel_write_marked.dart';
import '../ratchet.dart';
import 'sync_kernel_ast.dart';

/// fushi_core 里写同步内核表的声明都带 `@writesSyncKernelTable`，不写的不带（架构重构 B7
/// 第 4 次复审）。
///
/// 「这个 DAO 写不写内核表」以前由备份合并规则按方法名正则猜，名字对不上形状的写 DAO
/// （`confirmMediaLink`、`replaceCollectionTombstonesFor`……）就漏网。现在由定义处派生：
/// 本规则逐个看 fushi_core 的声明，找到写内核表的证据就要求带标注，备份合并规则
/// （`fushi_backup_merge_kernel_tables`）只认标注。内核表集合与标注类名在
/// `BackupMergeKernelTables` 写一次。
///
/// 查的声明：顶层函数、方法 / getter / setter（体）、构造函数（体、初始化列表、重定向
/// 目标）、带初始化式的字段与顶层变量（初始化式，含其中的闭包；标注写在字段 / 变量声明
/// 上，引用它的隐式 getter / setter 就算引用带标注的声明）。局部函数算进外层声明。
///
/// 写的证据（任一处，含闭包；都按解析结果认）：
/// - 内核表的 Companion（写入载荷）；
/// - 内核表对象用在读以外的地方：读 = 取成员（列、`select()` 等非写成员）、作为
///   `select` / `selectOnly` / 各种 join / `alias` / `readTable(OrNull)` /
///   `TableUpdateQuery.onTable` / `onAllTables` 的实参（或装在它们实参的集合字面量里）、
///   `readsFrom:` 集合里的元素、赋给别名变量（别名的每次使用再单独判）、传给 fushi_core
///   里形参类型就是这张内核表的函数（被调函数的体同样归本规则查，它拿形参写表就得自己
///   带标注，调用方再经标注传递）；其余（`into(t)`、`update(t)`、`delete(t)`、
///   `batch.insert(t, …)`、传给形参类型更宽的函数、`m.createTable(t)`……）一律算写；
/// - 常量求值后拼得出内核表名、又带写动词（insert / update / delete / replace）或以求不出
///   的段开头（动词可能在里面）的 SQL 字符串；
/// - 给通用写入 helper 的表名形参（`@writtenTableName`）传了拼得出内核表名的串；
/// - 引用了带标注的声明（[marksKernelWrite]，含被覆盖的超类成员、构造函数、字段的隐式
///   访问器）——标注因此沿调用链传递，间接写的也标上。
///
/// **表名运行时才定的写入也要表态**（[SyncKernelWriteMarks.dynamicKind]）：写语句的目标
/// 表名求不出（`'INSERT OR IGNORE INTO "$table" …'`），或给 `@writtenTableName` 形参传了
/// 求不出的名字。表态三选一：表名经本声明自己的 `@writtenTableName` 形参交给调用方定（SQL
/// 的表名段直接引用该形参 / 原样转交给下一个 helper 的表名形参）；带
/// `@writesSyncKernelTable`；或在账本里登记成动态表名写入（写明只写哪些非内核表）。
///
/// 多标也报：带 `@writesSyncKernelTable` 却找不到写内核表 / 动态表名写入的证据、带
/// `@writtenTableName` 的形参却从没给出过写入的表名。
///
/// **边界**：整条 SQL 都是运行时拼出来的变量（看不到写动词）、表名先存进局部变量再拼进
/// SQL（只认 SQL 里直接引用的表名形参，存过一手的照样当求不出、要表态）——前者看不见，
/// 后者宁可多报。没有体的方法 / 函数（抽象 / external）不查。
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
        'sync-kernel table (directly or through a marked declaration), name a '
        'run-time table through a @writtenTableName parameter, or register a '
        'dynamic-table write that never touches a sync-kernel table in the '
        'ledger; drop marks that are not needed.',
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

/// 逐个顶层函数 / 变量、类成员（方法、getter、setter、构造函数、字段）看。局部函数算进
/// 外层声明。
class _Declarations extends CodeVisitor {
  _Declarations(this.strings);

  final StringEvaluator strings;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final FunctionBody body = node.functionExpression.body;
    if (_noBody(body)) return;
    _check(node.metadata, node.name.lexeme, <AstNode>[
      body,
    ], node.functionExpression.parameters);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (_noBody(node.body)) return;
    _check(node.metadata, node.name.lexeme, <AstNode>[
      node.body,
    ], node.parameters);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    _check(
      node.metadata,
      'constructor ${node.name?.lexeme ?? '(unnamed)'}',
      <AstNode>[node.body, ...node.initializers, ?node.redirectedConstructor],
      node.parameters,
    );
  }

  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    _checkVariables(node.metadata, node.fields);
  }

  @override
  void visitTopLevelVariableDeclaration(TopLevelVariableDeclaration node) {
    _checkVariables(node.metadata, node.variables);
  }

  void _checkVariables(
    NodeList<Annotation> metadata,
    VariableDeclarationList list,
  ) {
    _check(
      metadata,
      list.variables.map((VariableDeclaration v) => v.name.lexeme).join(', '),
      <AstNode>[
        for (final VariableDeclaration v in list.variables) ?v.initializer,
      ],
      null,
    );
  }

  static bool _noBody(FunctionBody body) =>
      body is EmptyFunctionBody || body is NativeFunctionBody;

  void _check(
    NodeList<Annotation> metadata,
    String name,
    List<AstNode> parts,
    FormalParameterList? parameters,
  ) {
    final _Evidence evidence = _Evidence(strings);
    for (final AstNode part in parts) {
      part.accept(evidence);
    }
    final Annotation? mark = writeMarkOf(metadata);
    final ({AstNode node, String what})? kernel = evidence.kernel;
    final ({AstNode node, String what})? dynamicWrite = evidence.dynamicWrite;
    if (kernel != null && mark == null) {
      sites.add(
        RuleSite(
          kernel.node,
          SyncKernelWriteMarks.unmarkedKind,
          '$name writes a sync-kernel table (${kernel.what}) but is not marked '
          '@writesSyncKernelTable',
        ),
      );
    } else if (dynamicWrite != null && mark == null) {
      sites.add(
        RuleSite(
          dynamicWrite.node,
          SyncKernelWriteMarks.dynamicKind,
          '$name writes a table named only at run time (${dynamicWrite.what}); '
          'pass the name through a @writtenTableName parameter, mark it '
          '@writesSyncKernelTable, or register it as a dynamic-table write',
        ),
      );
    } else if (mark != null && kernel == null && dynamicWrite == null) {
      sites.add(
        RuleSite(
          mark,
          SyncKernelWriteMarks.unneededKind,
          '$name is marked @writesSyncKernelTable but writes no sync-kernel '
          'table',
        ),
      );
    }
    for (final FormalParameter p
        in parameters?.parameters ?? const <FormalParameter>[]) {
      final Annotation? nameMark = tableNameMarkOf(p.metadata);
      final Element? element = p.declaredFragment?.element.baseElement;
      if (nameMark == null || evidence.namingParameters.contains(element)) {
        continue;
      }
      sites.add(
        RuleSite(
          nameMark,
          SyncKernelWriteMarks.unneededKind,
          '${p.name?.lexeme} of $name is marked @writtenTableName but never '
          'names a table written here',
        ),
      );
    }
  }
}

/// 在一个声明里找写内核表 / 表名运行时才定的写入的证据。
class _Evidence extends CodeGeneralizingVisitor {
  _Evidence(this.strings);

  final StringEvaluator strings;

  /// 第一处写内核表的证据。
  ({AstNode node, String what})? kernel;

  /// 第一处表名运行时才定、又没经本声明的 `@writtenTableName` 形参交给调用方的写入。
  ({AstNode node, String what})? dynamicWrite;

  /// 本声明里实际给出过写入表名的 `@writtenTableName` 形参。
  final Set<Element> namingParameters = <Element>{};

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

  void _kernel(AstNode node, String what) {
    kernel ??= (node: node, what: what);
  }

  /// 表名运行时才定的写入：表名段引用了本声明的 `@writtenTableName` 形参就记成「经形参
  /// 交给调用方」，否则要表态。
  void _dynamic(AstNode node, String what, Set<Element> viaParameters) {
    if (viaParameters.isNotEmpty) {
      namingParameters.addAll(viaParameters);
    } else {
      dynamicWrite ??= (node: node, what: what);
    }
  }

  @override
  void visitExpression(Expression node) {
    if (isStringExpression(node) && !insideStringExpression(node)) {
      final String text = strings.evaluate(node);
      final String? table = spelledKernelTable(text);
      if (table != null &&
          (_writeVerb.hasMatch(text) || text.trimLeft().startsWith(wildcard))) {
        _kernel(node, 'SQL on "$table"');
      } else if (writesTableNamedAtRunTime(text)) {
        _dynamic(
          node,
          'SQL whose target table is not a constant',
          writtenTableNameParametersIn(node),
        );
      }
    }
    final KernelTableType? kernelType = kernelTableOfType(node.staticType);
    if (kernelType != null && !parentHasSameKernelType(node)) {
      if (kernelType.companion) {
        _kernel(node, 'companion of "${kernelType.table}"');
      } else if (!_readUse(node)) {
        _kernel(node, 'table object "${kernelType.table}"');
      }
    }
    super.visitExpression(node);
  }

  @override
  void visitArgumentList(ArgumentList node) {
    for (final (
          :Argument argument,
          :FormalParameterElement parameter,
          :Expression value,
        )
        in writtenTableNameArguments(node)) {
      final Expression v = value.unParenthesized;
      final Element? forwarded = v is SimpleIdentifier ? v.element : null;
      if (isWrittenTableNameParameter(forwarded)) {
        namingParameters.add(forwarded!.baseElement);
        continue;
      }
      final String text = strings.evaluate(v);
      final String? table = spelledKernelTable(text);
      if (table != null) {
        _kernel(argument, 'passes "$table" to ${parameter.name}');
      } else if (text.contains(wildcard)) {
        _dynamic(
          argument,
          'passes a run-time table name to ${parameter.name}',
          const <Element>{},
        );
      }
    }
    super.visitArgumentList(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!node.inDeclarationContext() && marksKernelWrite(node.element)) {
      _kernel(node, 'calls ${node.name}');
    }
    super.visitSimpleIdentifier(node);
  }

  /// `Foo()` / `Foo.new` / 重定向工厂的目标：构造函数不经 [SimpleIdentifier] 引用。
  @override
  void visitConstructorName(ConstructorName node) {
    if (marksKernelWrite(node.element))
      _kernel(node, 'constructs ${node.type}');
    super.visitConstructorName(node);
  }

  @override
  void visitSuperConstructorInvocation(SuperConstructorInvocation node) {
    if (marksKernelWrite(node.element)) _kernel(node, 'calls super');
    super.visitSuperConstructorInvocation(node);
  }

  @override
  void visitRedirectingConstructorInvocation(
    RedirectingConstructorInvocation node,
  ) {
    if (marksKernelWrite(node.element)) _kernel(node, 'redirects to this');
    super.visitRedirectingConstructorInvocation(node);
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
      ArgumentList() =>
        _readCalls.contains(_callName(parent.parent)) ||
            _toCheckedParameter(child as Argument),
      NamedArgument() => _toCheckedParameter(parent),
      final TypedLiteral literal => _literalIsRead(literal),
      _ => false,
    };
  }

  /// 实参交给本规则作用域里（fushi_core，或与调用处同一个库）类型就是内核表的形参：
  /// 被调函数的体归本规则查（拿形参写表就得自己带标注），这里不重复算。
  static bool _toCheckedParameter(Argument argument) {
    final FormalParameterElement? parameter = argument.correspondingParameter;
    if (parameter == null || kernelTableOfType(parameter.type) == null) {
      return false;
    }
    final AstNode root = argument.root;
    return isCoreElement(parameter) ||
        (root is CompilationUnit &&
            parameter.library == root.declaredFragment?.element);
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
