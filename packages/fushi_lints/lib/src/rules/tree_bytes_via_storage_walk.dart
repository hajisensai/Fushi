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
/// `storage_tree_walk.dart`（`measureTreeBytes` / `treeBytesSync` / `pathsBytesSync` /
/// `measureTreeDetailSync`）。
///
/// 被守住的那类问题：又一个模块自己起一轮目录遍历求占用——同一棵 GB 级的树一次会话里
/// 被走好几遍，各自的口径（跟不跟符号链接、读不了的项怎么算）还不一样。
///
/// 判据按机制、按一个声明（顶层函数 / 方法 / 构造函数 / 字段初始化，连同其中的闭包）
/// 认：里面既有**递归列目录**（`dart:io` `Directory` 的 `list` / `listSync`，
/// `recursive:` 不是字面量 `false`），又把**文件大小累加成一个数**——`File` 的
/// `length()` / `lengthSync()`、`FileStat` 的 `size`（`stat()` / `statSync()` /
/// `(await x.stat()).size` / 存在变量里的 `FileStat`）出现在 `+=` 的右边、`+` 的一侧，
/// 或作为闭包的返回值交给 `map` / `fold` / `reduce` / `expand`。写法（`+=`、`fold`、
/// `reduce`、`map(...).sum`）不同，机制相同，一样报；递归列举本身（拷贝、找文件）、读
/// 单个文件的大小（比较、上限判断）不算。
///
/// 类型按解析出的元素 / 静态类型判（`dart:io` 的 `Directory` / `File` / `FileStat`
/// 及其子类型），不按变量名。
class TreeBytesViaStorageWalk extends RatchetedRule {
  TreeBytesViaStorageWalk()
    : super(TreeBytesWalks.ledger, description: '求目录占用只经 storage_tree_walk');

  static const String ruleName = TreeBytesWalks.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't write another {0}: {1}",
    correctionMessage:
        'Measure directory bytes with measureTreeBytes / treeBytesSync / '
        'pathsBytesSync / measureTreeDetailSync '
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
    final _Declarations declarations = _Declarations();
    unit.accept(declarations);
    return declarations.sites;
  }
}

/// 逐个声明交给 [_WalkScanner]：一个声明里的递归列举与大小累加才算一处。
class _Declarations extends RecursiveAstVisitor<void> {
  final List<RuleSite> sites = <RuleSite>[];

  void _scan(AstNode declaration) {
    final _WalkScanner scanner = _WalkScanner();
    declaration.accept(scanner);
    if (scanner.recursiveLists.isNotEmpty && scanner.accumulatesSizes) {
      sites.add(
        RuleSite(
          scanner.recursiveLists.first,
          TreeBytesWalks.sizedWalkKind,
          'this declaration lists a directory recursively and adds up file '
          'sizes.',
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

class _WalkScanner extends RecursiveAstVisitor<void> {
  final List<AstNode> recursiveLists = <AstNode>[];
  bool accumulatesSizes = false;

  static const Set<String> _listMethods = <String>{'list', 'listSync'};
  static const Set<String> _lengthMethods = <String>{'length', 'lengthSync'};
  static const Set<String> _statMethods = <String>{'stat', 'statSync'};
  static const Set<String> _entityTypes = <String>{
    'FileSystemEntity',
    'File',
    'Directory',
    'Link',
  };

  @override
  void visitComment(Comment node) {}

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String name = node.methodName.name;
    if (_listMethods.contains(name) &&
        _isIoMember(node, const <String>{'Directory'}) &&
        _isRecursive(node.argumentList)) {
      recursiveLists.add(node.methodName);
    } else if (_lengthMethods.contains(name) &&
        _isIoMember(node, const <String>{'File'}) &&
        _isAccumulated(node)) {
      accumulatesSizes = true;
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (node.propertyName.name == 'size' &&
        _isFileStat(node.realTarget) &&
        _isAccumulated(node)) {
      accumulatesSizes = true;
    }
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (node.identifier.name == 'size' &&
        _isFileStat(node.prefix) &&
        _isAccumulated(node)) {
      accumulatesSizes = true;
    }
    super.visitPrefixedIdentifier(node);
  }

  /// [node] 调的是 `dart:io` 里 [types]（或其子类型）上的成员。先看解析出的成员；解析
  /// 不到时看接收者的静态类型。
  static bool _isIoMember(MethodInvocation node, Set<String> types) {
    final Element? element = node.methodName.element;
    final Element? owner = element?.enclosingElement;
    if (owner is InterfaceElement) {
      return _isIoType(owner.thisType, types);
    }
    return _isIoType(node.realTarget?.staticType, types);
  }

  static bool _isIoType(DartType? type, Set<String> names) {
    if (type is! InterfaceType) return false;
    bool matches(InterfaceType t) =>
        names.contains(t.element.name) &&
        t.element.library.uri.toString() == 'dart:io';
    return matches(type) || type.allSupertypes.any(matches);
  }

  /// [target] 是一个 `FileStat`：静态类型如此，或者它就是 `stat()` / `statSync()` 的
  /// 结果（括号、`await` 剥掉之后），接收者是 `dart:io` 的文件系统实体。
  static bool _isFileStat(Expression? target) {
    if (target == null) return false;
    if (_isIoType(target.staticType, const <String>{'FileStat'})) return true;
    Expression inner = target;
    while (true) {
      if (inner is ParenthesizedExpression) {
        inner = inner.expression;
      } else if (inner is AwaitExpression) {
        inner = inner.expression;
      } else {
        break;
      }
    }
    return inner is MethodInvocation &&
        _statMethods.contains(inner.methodName.name) &&
        _isIoMember(inner, _entityTypes);
  }

  static bool _isRecursive(ArgumentList arguments) {
    for (final Argument argument in arguments.arguments) {
      if (argument is NamedArgument && argument.name.lexeme == 'recursive') {
        final Expression value = argument.argumentExpression;
        return !(value is BooleanLiteral && !value.value);
      }
    }
    return false;
  }

  /// [size] 的值被累加成一个数（见规则类注释）。
  static bool _isAccumulated(Expression size) {
    AstNode node = size;
    AstNode? parent = node.parent;
    while (parent is ParenthesizedExpression ||
        parent is AwaitExpression ||
        parent is AsExpression ||
        (parent is PostfixExpression &&
            parent.operator.type == TokenType.BANG) ||
        (parent is ConditionalExpression &&
            !identical(parent.condition, node))) {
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
}
