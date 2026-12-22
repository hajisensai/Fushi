import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../flow/local_value_flow.dart';
import '../ledger/tree_bytes_via_storage_walk.dart';
import '../ratchet.dart';

/// 求目录占用只有一份遍历实现（架构重构 D4）：fushi_engine 的
/// `storage_tree_walk.dart`（`walkStorageTreeSync` 及其投影 `measureTreeBytes` /
/// `treeBytesSync` / `pathsBytesSync` / `listChildrenSync` / `measureTreeDetailSync` /
/// `measureTreeFiles` / `treeFilesSync`）。
///
/// 被守住的那类问题：又一个模块自己列目录、把里面文件的大小加起来——同一棵 GB 级的树
/// 一次会话里被走好几遍，各自的口径（跟不跟子目录 / 符号链接、读不了的项怎么算）还不
/// 一样。
///
/// **不变式**：一个文件里，从 `dart:io` 目录枚举（`Directory.list` / `listSync`，不论
/// `recursive:`；以及 fushi_core 的 `listTree` / `listTreeSync`）出来的实体的文件大小，**经任何一条局部数据流**流进一次数值归约，就报。
///
/// 判据只有这一个，按已解析元素、静态类型和数据流认，不按写法枚举。值在表达式与量之间
/// 怎么传（变量 / 字段、模式绑定、switch 表达式、record、集合、闭包捕获、构造函数与
/// factory、同单元函数看一层）全部交给共用的局部值流（`lib/src/flow/local_value_flow.dart`），
/// 本规则只写自己的领域——四种值和它们之间的「产生」关系，各写一次：
/// - 目录枚举调用本身是「实体的集合」；
/// - 用实体或实体路径新建的 `File(...)` 等是实体；从实体推出来的字符串（`e.path`、
///   拼进路径的字符串）是实体路径；
/// - 实体的 `stat()` / `statSync()`、`FileStat.stat(实体路径)` 是 FileStat；
/// - `File.length()` / `lengthSync()`、`FileStat.size` 是大小。
///
/// **数值归约**是：大小作 `+` / `+=` 的操作数（中间隔着的透明表达式——括号、`await`、
/// `??`、条件、switch 表达式分支——由局部值流的同一份名单认）；大小集合的 `sum`；大小
/// 集合的 `fold` / `reduce` 交给一个累加形参的同单元函数（闭包的形参本身就是大小，落到
/// `+` 上）；把带大小的值交给一个累加形参的同单元函数（看一层，被调函数的形参按实参装
/// 着的值预置）；以及大小集合**离开本库**——库外可见的声明（名字与所在类型都不是私有
/// 的）把它 `return` 出去、`yield` 大小 / `yield*` 大小集合：调用方在别的库里，看不见它
/// 怎么用，按归约算。私有声明的返回值只在本库里用，按调用方的数据流判。
///
/// 报告挂在归约所在的声明上：声明里有目录枚举就挂在第一处枚举上，没有（大小经字段从
/// 别的声明流进来）挂在归约处。枚举本身（拷贝、找文件）、读单个文件的大小（与上限比较）、
/// 取大小集合的最大值 / 个数，以及不是从枚举结果来的文件大小求和，都不算。
///
/// **边界**（局部值流看不见的，见它的头注释）：经函数类型变量调用的注入闭包、
/// `StreamController` / 隔离区消息流转再求和的，规则看不见；同单元函数只看一层。跨库
/// 只认一个方向：大小集合离开本库在**产出方**按归约报（上面的「离开本库」）；反过来，
/// 一个库把枚举出的实体交出去、另一个库读大小求和，求和的库里没有枚举，规则看不见——
/// lint 规则拿不到别的库的解析结果，这超出它的能力。规则作用域外的包由
/// `fushi/test/storage/storage_usage_snapshot_guard_test.dart` 按源码共现兜底。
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
        'measureTreeDetailSync / measureTreeFiles / treeFilesSync '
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
    final _StorageFlow flow = _StorageFlow(unit, unit)..run();
    final _Declarations declarations = _Declarations(flow);
    unit.accept(declarations);
    return declarations.sites;
  }
}

/// 逐个声明找归约：一个声明里有归约的算一处。
class _Declarations extends CodeVisitor {
  _Declarations(this.flow);

  final _StorageFlow flow;
  final List<RuleSite> sites = <RuleSite>[];

  void _scan(AstNode declaration) {
    final _Reductions reductions = _Reductions(flow, declaration);
    declaration.accept(reductions);
    final AstNode? reduced = reductions.reduction;
    if (reduced == null) return;
    sites.add(
      RuleSite(
        reductions.sources.isNotEmpty ? reductions.sources.first : reduced,
        TreeBytesWalks.sizedWalkKind,
        'the sizes of files listed from a directory are added up here.',
      ),
    );
  }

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

/// 递归列目录的公共函数（长路径安全），与 `Directory.list` / `listSync` 同样是目录枚举。
const String _treeListingLibrary =
    'package:fushi_core/storage/long_path_tree.dart';
const Set<String> _treeListingFunctions = <String>{'listTree', 'listTreeSync'};

/// [call] 是目录枚举：`dart:io` 的 `Directory.list` / `listSync`，或
/// [_treeListingLibrary] 的公共函数。
bool _isListing(MethodInvocation call) {
  final String name = call.methodName.name;
  final Element? element = call.methodName.element;
  if (_treeListingFunctions.contains(name)) {
    return element?.library?.uri.toString() == _treeListingLibrary;
  }
  return _listMethods.contains(name) &&
      _isIoMember(element, call.realTarget?.staticType, const <String>{
        'Directory',
      });
}

const Set<String> _lengthMethods = <String>{'length', 'lengthSync'};
const Set<String> _statMethods = <String>{'stat', 'statSync'};
const Set<String> _entityTypes = <String>{
  'FileSystemEntity',
  'File',
  'Directory',
  'Link',
};

/// 本规则的四种值（见规则类注释）。
enum _Kind {
  /// 目录枚举出的实体（或用它 / 它的路径新建的文件系统实体）。
  entity,

  /// 从实体推出来的字符串（`e.path`、拼进路径的字符串）。
  entityPath,

  /// 实体的 `FileStat`。
  stat,

  /// 实体的文件大小。
  size,
}

const FlowAtom _entity = FlowAtom(_Kind.entity);
const FlowAtom _entityPath = FlowAtom(_Kind.entityPath);
const FlowAtom _stat = FlowAtom(_Kind.stat);
const FlowAtom _size = FlowAtom(_Kind.size);
const FlowMany _sizes = FlowMany(_size);

/// 本规则的领域：值怎么传交给 [LocalValueFlow]，这里只写四种值的「产生」关系。
class _StorageFlow extends LocalValueFlow {
  _StorageFlow(super.unit, super.root, {super.depth});

  @override
  LocalValueFlow nested(AstNode root, int depth) =>
      _StorageFlow(unit, root, depth: depth);

  bool isSize(Expression e) => holds(e, _size);

  bool isSizes(Expression e) => holds(e, _sizes);

  /// [node] 的值或它引用的量来自实体（实体本身或实体路径）。
  bool _fromEntity(AstNode node) =>
      (node is Expression &&
          valuesOf(node)
              .any((FlowValue v) => v == _entity || v == _entityPath)) ||
      refersTo(node, _entity) ||
      refersTo(node, _entityPath);

  bool _argumentsFromEntity(ArgumentList arguments) =>
      argumentValues(arguments).any(_fromEntity);

  @override
  Set<FlowValue> sourceOf(Expression x) {
    switch (x) {
      case MethodInvocation():
        final String name = x.methodName.name;
        if (_isListing(x)) {
          return <FlowValue>{const FlowMany(_entity)};
        }
        // `FileStat.stat(path)` / `FileStat.statSync(path)`。
        if (_statMethods.contains(name) &&
            _isIoMember(
              x.methodName.element,
              x.realTarget?.staticType,
              const <String>{'FileStat'},
            ) &&
            _argumentsFromEntity(x.argumentList)) {
          return <FlowValue>{_stat};
        }
        return _derivedPath(x);
      case InstanceCreationExpression():
        if (_isIoType(x.staticType, _entityTypes) &&
            _argumentsFromEntity(x.argumentList)) {
          return <FlowValue>{_entity};
        }
        return const <FlowValue>{};
      case Identifier():
      case PropertyAccess():
        // 读成员走 [memberOf]，量走数据流。
        return const <FlowValue>{};
      default:
        return _derivedPath(x);
    }
  }

  /// 从实体推出来的字符串是实体路径（`'${e.path}/x'`、`p.join(e.path, …)`）。
  Set<FlowValue> _derivedPath(Expression x) {
    final DartType? type = x.staticType;
    if (type == null || !type.isDartCoreString) return const <FlowValue>{};
    return refersTo(x, _entity) || refersTo(x, _entityPath)
        ? <FlowValue>{_entityPath}
        : const <FlowValue>{};
  }

  @override
  Set<FlowValue> memberOf(
    Set<FlowValue> receiver,
    Element? member,
    String name,
    DartType? receiverType,
  ) {
    final Set<FlowValue> out = <FlowValue>{};
    if (receiver.contains(_entity)) {
      if (_statMethods.contains(name) &&
          _isIoMember(member, receiverType, _entityTypes)) {
        out.add(_stat);
      }
      if (_lengthMethods.contains(name) &&
          _isIoMember(member, receiverType, const <String>{'File'})) {
        out.add(_size);
      }
      if (name == 'path' && _isIoMember(member, receiverType, _entityTypes)) {
        out.add(_entityPath);
      }
    }
    if (receiver.contains(_stat) && name == 'size') out.add(_size);
    return out;
  }

  /// 被调函数在 [bindings] 预置下把带大小的形参归约掉了（`+`、`sum`、`fold` …，见
  /// [_Reductions]）。
  bool calleeReduces(Element? function, Map<Element, Set<FlowValue>> bindings) {
    final LocalValueFlow? inner = calleeFlow(function, bindings);
    if (inner is! _StorageFlow) return false;
    final _Reductions reductions = _Reductions(
      inner,
      inner.root,
      countEscapes: false,
    );
    inner.root.accept(reductions);
    return reductions.reduction != null;
  }
}

/// [member] 是 `dart:io` 里 [types]（或其子类型）上的成员。先看解析出的成员所在的类型；
/// 解析不到（或是扩展成员）时看接收者的静态类型 [receiverType]。
bool _isIoMember(Element? member, DartType? receiverType, Set<String> types) {
  final Element? owner = member?.enclosingElement;
  if (owner is InterfaceElement) return _isIoType(owner.thisType, types);
  return _isIoType(receiverType, types);
}

bool _isIoType(DartType? type, Set<String> names) {
  if (type is! InterfaceType) return false;
  bool matches(InterfaceType t) =>
      names.contains(t.element.name) &&
      t.element.library.uri.toString() == 'dart:io';
  return matches(type) || type.allSupertypes.any(matches);
}

/// 一个声明里的数值归约（见规则类注释）；顺带记下目录枚举出现的位置。
class _Reductions extends CodeVisitor {
  _Reductions(this.flow, this.declaration, {bool countEscapes = true})
    : _escapes = countEscapes && _visibleOutsideLibrary(declaration);

  final _StorageFlow flow;
  final AstNode declaration;

  /// 这个声明的返回值会离开本库（见规则类注释）：返回 / 产出大小集合按归约算。
  final bool _escapes;

  /// 顶层函数 / 方法的名字不私有，所在的类型（类、mixin、枚举、扩展）也不私有、不匿名。
  static bool _visibleOutsideLibrary(AstNode declaration) {
    final Element? element = switch (declaration) {
      FunctionDeclaration() => declaration.declaredFragment?.element,
      MethodDeclaration() => declaration.declaredFragment?.element,
      _ => null,
    };
    bool public(Element? e) {
      final String? name = e?.name;
      return name != null && name.isNotEmpty && !name.startsWith('_');
    }

    if (!public(element)) return false;
    final Element? owner = element!.enclosingElement;
    return owner is LibraryElement || public(owner);
  }

  /// 枚举出现的位置（目录枚举调用、返回枚举结果的同单元函数调用）。
  final List<AstNode> sources = <AstNode>[];

  /// 第一处归约；没有为 null。
  AstNode? reduction;

  /// 声明自己的函数体里嵌套的闭包层数（`return` / `yield` 只看声明自己的）。
  int _closures = 0;

  void _reduced(AstNode node) => reduction ??= node;

  /// [size] 的值（经透明表达式）作 `+` / `+=` 的操作数。
  void _checkPlus(Expression size) {
    if (reduction != null) return;
    Expression node = size;
    for (Expression? up = flowParent(node); up != null; up = flowParent(up)) {
      node = up;
    }
    final AstNode? parent = node.parent;
    if ((parent is AssignmentExpression &&
            parent.operator.type == TokenType.PLUS_EQ &&
            identical(parent.rightHandSide, node)) ||
        (parent is BinaryExpression &&
            parent.operator.type == TokenType.PLUS)) {
      if (flow.isSize(size)) _reduced(size);
    }
  }

  /// 把带大小的值交给一个归约形参的同单元函数；[function] 是被调的元素。
  void _checkHandOff(AstNode at, Element? function, ArgumentList arguments) {
    if (reduction != null || !flow.declaredCallable(function)) return;
    final Map<Element, Set<FlowValue>> bindings = flow.bindingsOf(arguments);
    final bool carries = bindings.values.any(
      (Set<FlowValue> v) => carriesAtom(v, _size),
    );
    if (carries && flow.calleeReduces(function, bindings)) _reduced(at);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String name = node.methodName.name;
    final Element? element = node.methodName.element;
    final Expression? target = node.realTarget;
    if (_isListing(node)) {
      sources.add(node.methodName);
    } else if (flow.declaredCallable(element) &&
        flow.valuesOf(node).any((FlowValue v) => v is FlowMany)) {
      // 返回枚举结果 / 大小集合的同单元函数：枚举来的数据从这里进入本声明。
      sources.add(node.methodName);
    }
    if (target != null &&
        (name == 'sum' || name == 'fold' || name == 'reduce') &&
        flow.isSizes(target)) {
      if (name == 'sum') _reduced(node.methodName);
      // 合并函数是同单元函数的引用（闭包的形参已经是大小，落在 `+` 上）：`fold` 的第二个
      // 形参、`reduce` 的两个形参是大小。
      for (final Expression a in argumentValues(node.argumentList)) {
        if (a is! SimpleIdentifier) continue;
        final List<Set<FlowValue>> positional = name == 'fold'
            ? <Set<FlowValue>>[
                <FlowValue>{},
                <FlowValue>{_size},
              ]
            : <Set<FlowValue>>[
                <FlowValue>{_size},
                <FlowValue>{_size},
              ];
        if (flow.calleeReduces(
          a.element,
          flow.positionalBindings(a.element, positional),
        )) {
          _reduced(a);
        }
      }
    }
    _checkHandOff(node.methodName, element, node.argumentList);
    _checkPlus(node);
    super.visitMethodInvocation(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (node.propertyName.name == 'sum' && flow.isSizes(node.realTarget)) {
      _reduced(node.propertyName);
    }
    _checkPlus(node);
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (node.identifier.name == 'sum' && flow.isSizes(node.prefix)) {
      _reduced(node.identifier);
    }
    _checkPlus(node);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitIndexExpression(IndexExpression node) {
    _checkPlus(node);
    super.visitIndexExpression(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!node.inDeclarationContext()) _checkPlus(node);
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    // 声明自己的函数体（顶层函数的 functionExpression）不算嵌套。
    if (identical(node.parent, declaration)) {
      super.visitFunctionExpression(node);
      return;
    }
    _closures++;
    super.visitFunctionExpression(node);
    _closures--;
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    final Expression? value = node.expression;
    if (_escapes && _closures == 0 && value != null && flow.isSizes(value)) {
      _reduced(value);
    }
    super.visitReturnStatement(node);
  }

  @override
  void visitExpressionFunctionBody(ExpressionFunctionBody node) {
    if (_escapes && _closures == 0 && flow.isSizes(node.expression)) {
      _reduced(node.expression);
    }
    super.visitExpressionFunctionBody(node);
  }

  @override
  void visitYieldStatement(YieldStatement node) {
    if (_escapes && _closures == 0) {
      final Expression value = node.expression;
      if (node.star == null ? flow.isSize(value) : flow.isSizes(value)) {
        _reduced(value);
      }
    }
    super.visitYieldStatement(node);
  }
}
