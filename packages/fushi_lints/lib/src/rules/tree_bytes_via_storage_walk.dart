import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/tree_bytes_via_storage_walk.dart';
import '../ratchet.dart';

/// 求目录占用只有一份遍历实现（架构重构 D4）：fushi_engine 的
/// `storage_tree_walk.dart`（`walkStorageTreeSync` 及其投影 `measureTreeBytes` /
/// `treeBytesSync` / `pathsBytesSync` / `listChildrenSync` / `measureTreeDetailSync`）。
///
/// 被守住的那类问题：又一个模块自己列目录、把里面文件的大小加起来——同一棵 GB 级的树
/// 一次会话里被走好几遍，各自的口径（跟不跟子目录 / 符号链接、读不了的项怎么算）还不
/// 一样。
///
/// 判据按**数据流**认，不按写法：在一个声明（顶层函数 / 方法 / 构造函数 / 字段初始化，
/// 连同其中的闭包与局部函数）里，
///
/// 1. **目录枚举**：`dart:io` `Directory` 的 `list` / `listSync`，**不论 `recursive:`
///    取什么**（平铺列举 + 手写递归与 `recursive: true` 是同一个机制）；顺着
///    `where` / `whereType` / `toList` / `map` 等链、局部变量，以及同一个编译单元里
///    「只是把枚举结果返回出去」的函数（一层）往下传；
/// 2. **枚举出的实体**：遍历它的 `for` / `await for` 循环变量、交给它的方法的闭包里类型
///    是 `FileSystemEntity` 及其子类型的参数、用它们的路径新建的 `File(...)`，以及存
///    它们的局部变量；
/// 3. **实体的大小**：`File.length()` / `lengthSync()`、`FileStat.size`（实体的
///    `stat()` / `statSync()`、`FileStat.stat(e.path)`、存它的局部变量）、存大小的
///    局部变量，以及同一个编译单元里「返回参数文件大小」的函数（一层，例如
///    `int _sizeOf(FileSystemEntity e) => e is File ? e.lengthSync() : 0;`）；
/// 4. 大小被**累加成一个数**：`+=` 的右边、`+` 的一侧，或作为闭包的返回值交给
///    `map` / `fold` / `reduce` / `expand`。
///
/// 四条连成一条线就报。枚举本身（拷贝、找文件）、读单个文件的大小（与上限比较），以及
/// 不是从枚举结果来的文件大小求和，都不算。类型按解析出的元素 / 静态类型判
/// （`dart:io` 的 `Directory` / `File` / `FileStat` 及其子类型），不按变量名。
class TreeBytesViaStorageWalk extends RatchetedRule {
  TreeBytesViaStorageWalk()
    : super(TreeBytesWalks.ledger, description: '求目录占用只经 storage_tree_walk');

  static const String ruleName = TreeBytesWalks.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't write another {0}: {1}",
    correctionMessage:
        'Measure directory bytes with walkStorageTreeSync / measureTreeBytes / '
        'treeBytesSync / pathsBytesSync / listChildrenSync / '
        'measureTreeDetailSync '
        '(packages/fushi_engine/lib/storage/storage_tree_walk.dart).',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} declaration(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/tree_bytes_via_storage_walk.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final String path = repoRelativePath(context)!;
    if (TreeBytesWalks.ledger.isUncounted(path, TreeBytesWalks.sizedWalkKind)) {
      return const <RuleSite>[];
    }
    final _Declarations declarations = _Declarations(unit);
    unit.accept(declarations);
    return declarations.sites;
  }
}

/// 逐个声明跑一遍 [_SizedWalkFlow]：一个声明里连成线的才算一处。
class _Declarations extends RecursiveAstVisitor<void> {
  _Declarations(this.unit);

  final CompilationUnit unit;
  final List<RuleSite> sites = <RuleSite>[];

  void _scan(AstNode declaration) {
    final _SizedWalkFlow flow = _SizedWalkFlow(unit, declaration)..run();
    final AstNode? anchor = flow.anchor;
    if (anchor != null) {
      sites.add(
        RuleSite(
          anchor,
          TreeBytesWalks.sizedWalkKind,
          'this declaration lists a directory and adds up the sizes of the '
          'files it lists.',
        ),
      );
    }
  }

  @override
  void visitComment(Comment node) {}

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    // 局部函数算在外层声明里（外层已经整体扫过）。
    if (node.parent is CompilationUnit) _scan(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) => _scan(node);

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) => _scan(node);

  @override
  void visitFieldDeclaration(FieldDeclaration node) => _scan(node);

  @override
  void visitTopLevelVariableDeclaration(TopLevelVariableDeclaration node) =>
      _scan(node);
}

const Set<String> _listMethods = <String>{'list', 'listSync'};
const Set<String> _lengthMethods = <String>{'length', 'lengthSync'};
const Set<String> _statMethods = <String>{'stat', 'statSync'};
const Set<String> _entityTypes = <String>{
  'FileSystemEntity',
  'File',
  'Directory',
  'Link',
};

/// 枚举结果经过这些方法仍是（一部分）枚举结果。
const Set<String> _passThrough = <String>{
  'where',
  'whereType',
  'toList',
  'toSet',
  'cast',
  'skip',
  'skipWhile',
  'take',
  'takeWhile',
  'followedBy',
  'map',
  'asyncMap',
  'expand',
  'asyncExpand',
  'handleError',
  'distinct',
  'timeout',
  'asBroadcastStream',
};

/// 一个声明里的数据流：哪些局部量装着枚举结果 / 枚举出的实体 / 实体的 `FileStat` /
/// 实体的大小，以及有没有哪个大小被累加。
class _SizedWalkFlow {
  _SizedWalkFlow(
    this.unit,
    this.declaration, {
    Set<Element>? seededEntities,
    this.depth = 0,
  }) {
    if (seededEntities != null) entities.addAll(seededEntities);
  }

  final CompilationUnit unit;
  final AstNode declaration;

  /// 0 = 被检查的声明本身；1 = 顺着调用看一层的被调函数（不再往下看）。
  final int depth;

  final Set<Element> listings = <Element>{};
  final Set<Element> entities = <Element>{};
  final Set<Element> stats = <Element>{};
  final Set<Element> sizes = <Element>{};

  /// 枚举出现的位置（目录枚举调用、返回枚举结果的函数调用），报告挂在第一处上。
  final List<AstNode> sources = <AstNode>[];
  bool accumulates = false;

  /// 连成线时报告的位置；没连成线为 null。
  AstNode? get anchor =>
      accumulates && sources.isNotEmpty ? sources.first : null;

  int get _known =>
      listings.length + entities.length + stats.length + sizes.length;

  void run() {
    int before;
    do {
      before = _known;
      declaration.accept(_Collect(this));
    } while (_known != before);
    declaration.accept(_Accumulations(this));
  }

  // ── 分类 ──────────────────────────────────────────────────────────────────

  static Expression _strip(Expression e) {
    Expression inner = e;
    while (true) {
      if (inner is ParenthesizedExpression) {
        inner = inner.expression;
      } else if (inner is AwaitExpression) {
        inner = inner.expression;
      } else if (inner is AsExpression) {
        inner = inner.expression;
      } else if (inner is PostfixExpression &&
          inner.operator.type == TokenType.BANG) {
        inner = inner.operand;
      } else {
        return inner;
      }
    }
  }

  /// [e] 是目录枚举的结果（或它经过 [_passThrough] 链之后的一部分）。
  bool isListing(Expression e) {
    final Expression x = _strip(e);
    if (x is SimpleIdentifier) return listings.contains(x.element);
    if (x is MethodInvocation) {
      final String name = x.methodName.name;
      if (_listMethods.contains(name) &&
          _isIoMember(x, const <String>{'Directory'})) {
        return true;
      }
      final Expression? target = x.realTarget;
      if (target != null && _passThrough.contains(name) && isListing(target)) {
        return true;
      }
      return _calleeReturns(x, (flow, returned) => flow.isListing(returned));
    }
    return false;
  }

  /// [e] 是一个枚举出的实体（或用它的路径新建的文件系统实体）。
  bool isEntity(Expression e) {
    final Expression x = _strip(e);
    if (x is SimpleIdentifier) return entities.contains(x.element);
    if (x is InstanceCreationExpression) {
      return _isIoType(x.staticType, _entityTypes) &&
          _refersTo(x.argumentList, entities);
    }
    return false;
  }

  /// [e] 是一个枚举出的实体的 `FileStat`。
  bool isStat(Expression e) {
    final Expression x = _strip(e);
    if (x is SimpleIdentifier) return stats.contains(x.element);
    if (x is MethodInvocation && _statMethods.contains(x.methodName.name)) {
      if (_isIoMember(x, const <String>{'FileStat'})) {
        // `FileStat.stat(path)` / `FileStat.statSync(path)`。
        return _refersTo(x.argumentList, entities);
      }
      final Expression? target = x.realTarget;
      return target != null && _isIoMember(x, _entityTypes) && isEntity(target);
    }
    return false;
  }

  /// [e] 是一个枚举出的实体的大小。
  bool isSize(Expression e) {
    final Expression x = _strip(e);
    if (x is SimpleIdentifier) return sizes.contains(x.element);
    if (x is MethodInvocation) {
      final Expression? target = x.realTarget;
      if (_lengthMethods.contains(x.methodName.name) &&
          target != null &&
          _isIoMember(x, const <String>{'File'}) &&
          isEntity(target)) {
        return true;
      }
      return _refersTo(x.argumentList, entities) &&
          _calleeReturns(
            x,
            (flow, returned) => flow.isSize(returned),
            seedParameters: true,
          );
    }
    if (x is PropertyAccess) {
      return x.propertyName.name == 'size' && isStat(x.realTarget);
    }
    if (x is PrefixedIdentifier) {
      return x.identifier.name == 'size' && isStat(x.prefix);
    }
    return false;
  }

  /// [node] 的子树里有没有引用 [elements] 里的局部量。
  static bool _refersTo(AstNode node, Set<Element> elements) {
    if (elements.isEmpty) return false;
    final _Refers refers = _Refers(elements);
    node.accept(refers);
    return refers.found;
  }

  /// [call] 调的是同一个编译单元里声明的函数 / 方法，且它有一个返回值满足 [test]
  /// （在被调函数自己的数据流里判；[seedParameters] 时它的形参都算枚举出的实体）。
  /// 只看一层。
  bool _calleeReturns(
    MethodInvocation call,
    bool Function(_SizedWalkFlow flow, Expression returned) test, {
    bool seedParameters = false,
  }) {
    if (depth > 0) return false;
    final Element? callee = call.methodName.element;
    if (callee is! ExecutableElement) return false;
    final AstNode? body = _declarationOf(callee);
    if (body == null || identical(body, declaration)) return false;
    final FormalParameterList? parameters = switch (body) {
      FunctionDeclaration(:final FunctionExpression functionExpression) =>
        functionExpression.parameters,
      MethodDeclaration(:final FormalParameterList? parameters) => parameters,
      _ => null,
    };
    final _SizedWalkFlow inner = _SizedWalkFlow(
      unit,
      body,
      depth: depth + 1,
      seededEntities: seedParameters
          ? <Element>{
              for (final FormalParameter parameter
                  in parameters?.parameters ?? const <FormalParameter>[])
                ?parameter.declaredFragment?.element,
            }
          : null,
    );
    int before;
    do {
      before = inner._known;
      body.accept(_Collect(inner));
    } while (inner._known != before);
    final _Returns returns = _Returns(body);
    body.accept(returns);
    bool satisfied(Expression returned) {
      final Expression x = _strip(returned);
      if (x is ConditionalExpression) {
        return satisfied(x.thenExpression) || satisfied(x.elseExpression);
      }
      return test(inner, x);
    }

    return returns.values.any(satisfied);
  }

  /// [element] 在本编译单元里的声明（顶层函数，或类 / mixin / 扩展 / 枚举里的方法）。
  AstNode? _declarationOf(ExecutableElement element) {
    final _FindDeclaration finder = _FindDeclaration(element);
    unit.accept(finder);
    return finder.found;
  }

  /// 把 [element] 按初值 / 赋值 [value] 归类。
  void classify(Element? element, Expression? value) {
    if (element == null || value == null) return;
    if (isListing(value)) listings.add(element);
    if (isEntity(value)) entities.add(element);
    if (isStat(value)) stats.add(element);
    if (isSize(value)) sizes.add(element);
  }
}

/// [node] 调的是 `dart:io` 里 [types]（或其子类型）上的成员。先看解析出的成员；解析
/// 不到时看接收者的静态类型。
bool _isIoMember(MethodInvocation node, Set<String> types) {
  final Element? element = node.methodName.element;
  final Element? owner = element?.enclosingElement;
  if (owner is InterfaceElement) {
    return _isIoType(owner.thisType, types);
  }
  return _isIoType(node.realTarget?.staticType, types);
}

bool _isIoType(DartType? type, Set<String> names) {
  if (type is! InterfaceType) return false;
  bool matches(InterfaceType t) =>
      names.contains(t.element.name) &&
      t.element.library.uri.toString() == 'dart:io';
  return matches(type) || type.allSupertypes.any(matches);
}

/// 一轮收集：局部量的归类、循环变量与闭包参数。
class _Collect extends RecursiveAstVisitor<void> {
  _Collect(this.flow);

  final _SizedWalkFlow flow;

  @override
  void visitComment(Comment node) {}

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    flow.classify(node.declaredFragment?.element, node.initializer);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    if (node.operator.type == TokenType.EQ ||
        node.operator.type == TokenType.QUESTION_QUESTION_EQ) {
      flow.classify(node.writeElement, node.rightHandSide);
    }
    super.visitAssignmentExpression(node);
  }

  @override
  void visitForEachPartsWithDeclaration(ForEachPartsWithDeclaration node) {
    if (flow.isListing(node.iterable)) {
      final Element? element = node.loopVariable.declaredFragment?.element;
      if (element != null) flow.entities.add(element);
    }
    super.visitForEachPartsWithDeclaration(node);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    if (flow.isListing(node.iterable)) {
      final Element? element = node.identifier.element;
      if (element != null) flow.entities.add(element);
    }
    super.visitForEachPartsWithIdentifier(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    final AstNode? arguments = node.parent;
    final AstNode? call = arguments?.parent;
    if (arguments is ArgumentList &&
        call is MethodInvocation &&
        call.realTarget != null &&
        flow.isListing(call.realTarget!)) {
      for (final FormalParameter parameter
          in node.parameters?.parameters ?? const <FormalParameter>[]) {
        final FormalParameterElement? element =
            parameter.declaredFragment?.element;
        if (element != null && _isIoType(element.type, _entityTypes)) {
          flow.entities.add(element);
        }
      }
    }
    super.visitFunctionExpression(node);
  }
}

/// 最后一轮：有没有哪个实体大小落在累加的位置上；顺带记下枚举出现的位置。
class _Accumulations extends RecursiveAstVisitor<void> {
  _Accumulations(this.flow);

  final _SizedWalkFlow flow;

  void _check(Expression node) {
    if (!flow.accumulates && flow.isSize(node) && _isAccumulated(node)) {
      flow.accumulates = true;
    }
  }

  @override
  void visitComment(Comment node) {}

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_listMethods.contains(node.methodName.name) &&
        _isIoMember(node, const <String>{'Directory'})) {
      flow.sources.add(node.methodName);
    } else if (flow.isListing(node) &&
        !_passThrough.contains(node.methodName.name)) {
      // 返回枚举结果的同单元函数。
      flow.sources.add(node.methodName);
    }
    _check(node);
    super.visitMethodInvocation(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    _check(node);
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    _check(node);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (flow.sizes.contains(node.element) && !node.inDeclarationContext()) {
      _check(node);
    }
    super.visitSimpleIdentifier(node);
  }
}

/// 找 [element] 的顶层函数 / 方法声明。
class _FindDeclaration extends RecursiveAstVisitor<void> {
  _FindDeclaration(this.element);

  final ExecutableElement element;
  AstNode? found;

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (node.parent is CompilationUnit &&
        node.declaredFragment?.element == element) {
      found ??= node;
    }
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (node.declaredFragment?.element == element) found ??= node;
    super.visitMethodDeclaration(node);
  }
}

/// 子树里有没有引用给定的局部量。
class _Refers extends RecursiveAstVisitor<void> {
  _Refers(this.elements);

  final Set<Element> elements;
  bool found = false;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (elements.contains(node.element)) found = true;
  }
}

/// 一个函数体的返回值（`=>` 的表达式与 `return` 的表达式；不进嵌套的闭包）。
class _Returns extends RecursiveAstVisitor<void> {
  _Returns(this.root);

  /// 被看的那个声明。
  final AstNode root;
  final List<Expression> values = <Expression>[];
  int _closures = 0;

  @override
  void visitFunctionExpression(FunctionExpression node) {
    // 声明自己的函数体（顶层函数的 functionExpression）算；嵌套的闭包与局部函数不算。
    if (identical(node.parent, root)) {
      super.visitFunctionExpression(node);
      return;
    }
    _closures++;
    super.visitFunctionExpression(node);
    _closures--;
  }

  @override
  void visitExpressionFunctionBody(ExpressionFunctionBody node) {
    if (_closures == 0) values.add(node.expression);
    super.visitExpressionFunctionBody(node);
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    final Expression? value = node.expression;
    if (_closures == 0 && value != null) values.add(value);
    super.visitReturnStatement(node);
  }
}

/// [size] 的值被累加成一个数（见规则类注释）。
bool _isAccumulated(Expression size) {
  AstNode node = size;
  AstNode? parent = node.parent;
  while (parent is ParenthesizedExpression ||
      parent is AwaitExpression ||
      parent is AsExpression ||
      (parent is PostfixExpression && parent.operator.type == TokenType.BANG) ||
      (parent is BinaryExpression &&
          parent.operator.type == TokenType.QUESTION_QUESTION) ||
      (parent is ConditionalExpression && !identical(parent.condition, node))) {
    node = parent!;
    parent = node.parent;
  }
  if (parent is AssignmentExpression &&
      parent.operator.type == TokenType.PLUS_EQ &&
      identical(parent.rightHandSide, node)) {
    return true;
  }
  if (parent is BinaryExpression && parent.operator.type == TokenType.PLUS) {
    return true;
  }
  // 闭包的返回值交给 map / fold / reduce / expand（`map((f) => f.lengthSync()).sum`）。
  final FunctionExpression? closure = switch (parent) {
    ExpressionFunctionBody(:final AstNode? parent) =>
      parent is FunctionExpression ? parent : null,
    ReturnStatement() => parent.thisOrAncestorOfType<FunctionExpression>(),
    _ => null,
  };
  final AstNode? call = closure?.parent?.parent;
  return closure?.parent is ArgumentList &&
      call is MethodInvocation &&
      const <String>{
        'map',
        'fold',
        'reduce',
        'expand',
      }.contains(call.methodName.name);
}
