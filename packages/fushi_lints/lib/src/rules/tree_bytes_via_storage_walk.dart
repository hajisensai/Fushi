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
/// `treeBytesSync` / `pathsBytesSync` / `listChildrenSync` / `measureTreeDetailSync` /
/// `measureTreeFiles` / `treeFilesSync`）。
///
/// 被守住的那类问题：又一个模块自己列目录、把里面文件的大小加起来——同一棵 GB 级的树
/// 一次会话里被走好几遍，各自的口径（跟不跟子目录 / 符号链接、读不了的项怎么算）还不
/// 一样。
///
/// **不变式**：一个文件里，从 `dart:io` 目录枚举（`Directory.list` / `listSync`，不论
/// `recursive:`）出来的实体的文件大小，**经任何一条局部数据流**流进一次数值归约，就报。
///
/// 判据只有这一个，按已解析元素、静态类型和数据流认，不按写法枚举。数据流是一个在整个
/// 编译单元上求不动点的「装着什么」分类，每个局部变量 / 形参 / 字段（按元素认，字段的
/// getter / setter 归到同一个字段）归进下面五类：
///
/// 1. **枚举结果**：目录枚举调用；它经过保持元素的链（`where` / `whereType` / `toList` /
///    `map` …）；存它的变量；同一个编译单元里返回它的函数（看一层）。
/// 2. **实体**：遍历枚举结果的 `for` / `await for` / collection-for 变量，枚举结果上的闭包
///    里实体类型的形参，用实体路径新建的 `File(...)` 等。
/// 3. **FileStat**：实体的 `stat()` / `statSync()`、`FileStat.stat(实体路径)`。
/// 4. **大小**：`File.length()` / `lengthSync()`、`FileStat.size`、同单元 helper 返回的
///    实体大小（看一层）、大小集合的元素（遍历变量、闭包形参、下标、`first` …）。
/// 5. **大小集合**：元素是大小的集合 / 流——集合字面量（含 collection-for / if / 展开、
///    map 字面量的值）、闭包返回大小的 `map` / `expand`、`add` / `addAll` / `insert` /
///    下标赋值 / `putIfAbsent` 写进大小的变量或字段（含级联）、保持元素的链、
///    `Future.wait`、`List.of` / `from`、`.values`、同单元 helper 返回的大小集合。
///
/// **数值归约**是：大小作 `+` / `+=` 的操作数；大小集合的 `sum`；大小集合的 `fold` /
/// `reduce` 交给一个累加形参的同单元函数（闭包的形参本身就是大小，落到 `+` 上）；把大小 /
/// 大小集合交给一个累加形参的同单元函数（看一层）；以及大小集合**离开本库**——库外
/// 可见的声明（名字与所在类型都不是私有的）把它 `return` 出去、`yield` 大小 /
/// `yield*` 大小集合：调用方在别的库里，看不见它怎么用，按归约算。私有声明的返回值只在
/// 本库里用，按调用方的数据流判（同单元调用方拿到的就是大小集合）。
///
/// 报告挂在归约所在的声明上：声明里有目录枚举就挂在第一处枚举上，没有（大小经字段从
/// 别的声明流进来）挂在归约处。枚举本身（拷贝、找文件）、读单个文件的大小（与上限比较）、
/// 取大小集合的最大值 / 个数，以及不是从枚举结果来的文件大小求和，都不算。
///
/// **边界**（超出单个编译单元的静态数据流）：大小经另一个库的函数、注入的闭包、
/// `StreamController` / 隔离区消息流转再求和的，规则看不见。这类写法由
/// `fushi/test/storage/storage_usage_snapshot_guard_test.dart` 的源码兜底与各遍历入口的
/// 行为测试守住；同单元 helper 只看一层。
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
    final _Flow flow = _Flow(unit, unit)..run();
    final _Declarations declarations = _Declarations(flow);
    unit.accept(declarations);
    return declarations.sites;
  }
}

/// 逐个声明找归约：一个声明里有归约的算一处。
class _Declarations extends RecursiveAstVisitor<void> {
  _Declarations(this.flow);

  final _Flow flow;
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

/// 经过这些方法，集合 / 流里的元素还是原来那些（一部分）。
const Set<String> _keepsElements = <String>{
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
  'handleError',
  'distinct',
  'timeout',
  'asBroadcastStream',
};

/// 闭包返回什么，结果的元素就是什么。
const Set<String> _mapsElements = <String>{
  'map',
  'asyncMap',
  'expand',
  'asyncExpand',
};

/// 大小集合上这些方法的闭包，第一个形参是集合元素。
const Set<String> _elementCallbacks = <String>{
  'forEach',
  'map',
  'asyncMap',
  'expand',
  'asyncExpand',
  'where',
  'any',
  'every',
  'firstWhere',
  'lastWhere',
  'singleWhere',
  'takeWhile',
  'skipWhile',
};

/// 大小集合上取一个元素。
const Set<String> _elementGetters = <String>{'first', 'last', 'single'};

/// 写进集合：实参是元素。
const Set<String> _addsElement = <String>{'add', 'insert'};

/// 写进集合：实参是一批元素。
const Set<String> _addsElements = <String>{'addAll', 'insertAll'};

/// 同一个元素的 getter / setter 归到它们所属的字段 / 顶层变量。
Element? _key(Element? element) =>
    element is PropertyAccessorElement ? element.variable : element;

Expression _strip(Expression e) {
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

/// 被调函数的形参怎么预置：[entities] = 实参装的是实体 / 枚举结果，[sizes] = 实参装的
/// 是大小 / 大小集合。
enum _Seed { none, entities, sizes }

/// 一段代码上的数据流（见规则类注释）：整个编译单元（depth 0），或顺着调用看一层的被调
/// 函数（depth 1，形参按 [_Seed] 预置，不再往下看）。
class _Flow {
  _Flow(this.unit, this.root, {this.depth = 0, _Seed seed = _Seed.none}) {
    if (seed == _Seed.none) return;
    final FormalParameterList? parameters = switch (root) {
      FunctionDeclaration(:final FunctionExpression functionExpression) =>
        functionExpression.parameters,
      MethodDeclaration(:final FormalParameterList? parameters) => parameters,
      _ => null,
    };
    for (final FormalParameter parameter
        in parameters?.parameters ?? const <FormalParameter>[]) {
      final Element? element = parameter.declaredFragment?.element;
      if (element == null) continue;
      if (seed == _Seed.entities) {
        entities.add(element);
        listings.add(element);
      } else {
        sizes.add(element);
        sizeCollections.add(element);
      }
    }
  }

  final CompilationUnit unit;
  final AstNode root;
  final int depth;

  final Set<Element> listings = <Element>{};
  final Set<Element> entities = <Element>{};
  final Set<Element> stats = <Element>{};
  final Set<Element> sizes = <Element>{};
  final Set<Element> sizeCollections = <Element>{};

  /// depth 0 上被调函数的分析结果（同一个被调函数、同一种问法只算一次）。
  final Map<(Element, _Seed), _Flow> _callees = <(Element, _Seed), _Flow>{};

  int get _known =>
      listings.length +
      entities.length +
      stats.length +
      sizes.length +
      sizeCollections.length;

  void run() {
    int before;
    do {
      before = _known;
      root.accept(_Collect(this));
    } while (_known != before);
  }

  // ── 表达式装着什么 ────────────────────────────────────────────────────────

  bool _isIn(Set<Element> set, Expression x) => switch (x) {
    SimpleIdentifier() => set.contains(_key(x.element)),
    PrefixedIdentifier() => set.contains(_key(x.identifier.element)),
    PropertyAccess(:final Expression? target) =>
      target is ThisExpression && set.contains(_key(x.propertyName.element)),
    _ => false,
  };

  /// [e] 是目录枚举的结果（或它经过保持元素的链之后的一部分）。
  bool isListing(Expression e) {
    final Expression x = _strip(e);
    if (_isIn(listings, x)) return true;
    if (x is MethodInvocation) {
      final String name = x.methodName.name;
      if (_listMethods.contains(name) &&
          _isIoMember(x, const <String>{'Directory'})) {
        return true;
      }
      final Expression? target = x.realTarget;
      if (target != null &&
          (_keepsElements.contains(name) || _mapsElements.contains(name)) &&
          isListing(target)) {
        return true;
      }
      return _calleeReturns(
        x,
        _Seed.none,
        (_Flow flow, Expression returned) => flow.isListing(returned),
      );
    }
    return false;
  }

  /// [e] 是一个枚举出的实体（或用它的路径新建的文件系统实体）。
  bool isEntity(Expression e) {
    final Expression x = _strip(e);
    if (_isIn(entities, x)) return true;
    if (x is InstanceCreationExpression) {
      return _isIoType(x.staticType, _entityTypes) &&
          _refersTo(x.argumentList, entities);
    }
    return false;
  }

  /// [e] 是一个枚举出的实体的 `FileStat`。
  bool isStat(Expression e) {
    final Expression x = _strip(e);
    if (_isIn(stats, x)) return true;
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

  /// [e] 是一个枚举出的实体的大小（或大小集合里的一个元素）。
  bool isSize(Expression e) {
    final Expression x = _strip(e);
    if (_isIn(sizes, x)) return true;
    switch (x) {
      case MethodInvocation():
        final Expression? target = x.realTarget;
        final String name = x.methodName.name;
        if (_lengthMethods.contains(name) &&
            target != null &&
            _isIoMember(x, const <String>{'File'}) &&
            isEntity(target)) {
          return true;
        }
        if (name == 'elementAt' && target != null && isSizeCollection(target)) {
          return true;
        }
        return _declaredHere(x.methodName.element) &&
            _calleeReturns(
              x,
              _seedFor(x.argumentList),
              (_Flow flow, Expression returned) => flow.isSize(returned),
            );
      case PropertyAccess():
        final String name = x.propertyName.name;
        return (name == 'size' && isStat(x.realTarget)) ||
            (_elementGetters.contains(name) && isSizeCollection(x.realTarget));
      case PrefixedIdentifier():
        final String name = x.identifier.name;
        return (name == 'size' && isStat(x.prefix)) ||
            (_elementGetters.contains(name) && isSizeCollection(x.prefix));
      case IndexExpression():
        return isSizeCollection(x.realTarget);
      case ConditionalExpression():
        return isSize(x.thenExpression) || isSize(x.elseExpression);
      default:
        return false;
    }
  }

  /// [e] 是一个元素为大小的集合 / 流（见规则类注释第 5 类）。
  bool isSizeCollection(Expression e) {
    final Expression x = _strip(e);
    if (_isIn(sizeCollections, x)) return true;
    switch (x) {
      case ListLiteral(:final NodeList<CollectionElement> elements):
      case SetOrMapLiteral(:final NodeList<CollectionElement> elements):
        return elements.any(_carriesSize);
      case CascadeExpression():
        return isSizeCollection(x.target) ||
            x.cascadeSections.any(
              (Expression s) => s is MethodInvocation && _writesSize(s),
            );
      case PropertyAccess():
        return x.propertyName.name == 'values' &&
            isSizeCollection(x.realTarget);
      case PrefixedIdentifier():
        return x.identifier.name == 'values' && isSizeCollection(x.prefix);
      case InstanceCreationExpression():
        // `List.of(sizes)` / `List.from(sizes)` / `Set.of(…)`。
        return _isCoreCollection(x.staticType) &&
            _values(x.argumentList).any(isSizeCollection);
      case MethodInvocation():
        final String name = x.methodName.name;
        final Expression? target = x.realTarget;
        if (target != null) {
          if (_keepsElements.contains(name) && isSizeCollection(target)) {
            return true;
          }
          if (_mapsElements.contains(name) &&
              (isListing(target) || isSizeCollection(target)) &&
              _values(x.argumentList).any(_returnsSizeOrSizes)) {
            return true;
          }
        }
        if (name == 'wait' &&
            _isStaticOf(x, 'Future', 'dart:async') &&
            _values(x.argumentList).any(isSizeCollection)) {
          return true;
        }
        return _declaredHere(x.methodName.element) &&
            _calleeReturns(
              x,
              _seedFor(x.argumentList),
              (_Flow flow, Expression returned) =>
                  flow.isSizeCollection(returned),
            );
      default:
        return false;
    }
  }

  /// 集合字面量的一个元素带出大小。
  bool _carriesSize(CollectionElement element) => switch (element) {
    Expression() => isSize(element),
    ForElement(:final CollectionElement body) => _carriesSize(body),
    IfElement(
      :final CollectionElement thenElement,
      :final CollectionElement? elseElement,
    ) =>
      _carriesSize(thenElement) ||
          (elseElement != null && _carriesSize(elseElement)),
    SpreadElement(:final Expression expression) => isSizeCollection(expression),
    MapLiteralEntry(:final Expression value) => isSize(value),
    _ => false,
  };

  /// [argument] 是一个返回大小（或大小集合）的闭包。
  bool _returnsSizeOrSizes(Expression argument) {
    if (argument is! FunctionExpression) return false;
    final _Returns returns = _Returns(argument);
    argument.body.accept(returns);
    return returns.values.any(
      (Expression v) => isSize(v) || isSizeCollection(v),
    );
  }

  /// [call] 把大小写进它的接收者（`add` / `insert` / `addAll` / `insertAll` /
  /// `putIfAbsent` / `update`）。
  bool _writesSize(MethodInvocation call) {
    final String name = call.methodName.name;
    final Iterable<Expression> arguments = _values(call.argumentList);
    if (_addsElement.contains(name)) return arguments.any(isSize);
    if (_addsElements.contains(name)) return arguments.any(isSizeCollection);
    if (name == 'putIfAbsent' || name == 'update') {
      return arguments.any(_returnsSizeOrSizes);
    }
    return false;
  }

  _Seed _seedFor(ArgumentList arguments) {
    for (final Expression v in _values(arguments)) {
      if (isSize(v) || isSizeCollection(v)) return _Seed.sizes;
    }
    if (_refersTo(arguments, entities) || _refersTo(arguments, listings)) {
      return _Seed.entities;
    }
    return _Seed.none;
  }

  /// [node] 的子树里有没有引用 [elements] 里的量。
  static bool _refersTo(AstNode node, Set<Element> elements) {
    if (elements.isEmpty) return false;
    final _Refers refers = _Refers(elements);
    node.accept(refers);
    return refers.found;
  }

  /// [call] 调的同单元函数在 [seed] 预置下的数据流；不是同单元函数、或已经在被调函数
  /// 里（只看一层）时为 null。
  _Flow? callee(MethodInvocation call, _Seed seed) =>
      calleeOf(call.methodName.element, seed);

  /// 本编译单元里声明的顶层函数与方法（按元素查声明）。
  late final Map<Element, AstNode> _declarations = () {
    final _IndexDeclarations index = _IndexDeclarations();
    unit.accept(index);
    return index.found;
  }();

  /// [element] 是本编译单元里声明的函数 / 方法，且还能往里看（只看一层）。
  bool _declaredHere(Element? element) =>
      depth == 0 && element != null && _declarations.containsKey(element);

  _Flow? calleeOf(Element? element, _Seed seed) {
    if (!_declaredHere(element)) return null;
    final (Element, _Seed) key = (element!, seed);
    final _Flow? cached = _callees[key];
    if (cached != null) return cached;
    final AstNode body = _declarations[element]!;
    final _Flow inner = _Flow(unit, body, depth: depth + 1, seed: seed);
    _callees[key] = inner;
    inner.run();
    return inner;
  }

  /// [call] 调的同单元函数有一个返回值满足 [test]（在被调函数自己的数据流里判）。
  bool _calleeReturns(
    MethodInvocation call,
    _Seed seed,
    bool Function(_Flow flow, Expression returned) test,
  ) {
    final _Flow? inner = callee(call, seed);
    if (inner == null) return false;
    final _Returns returns = _Returns(inner.root);
    inner.root.accept(returns);
    return returns.values.any((Expression v) => test(inner, v));
  }

  /// 被调函数把预置成大小的形参归约掉了（`+`、`sum`、`fold` …，见 [_Reductions]）。
  bool calleeReduces(Element? element) {
    final _Flow? inner = calleeOf(element, _Seed.sizes);
    if (inner == null) return false;
    final _Reductions reductions = _Reductions(
      inner,
      inner.root,
      countEscapes: false,
    );
    inner.root.accept(reductions);
    return reductions.reduction != null;
  }

  /// 把 [value] 流进 [element]：按 [value] 装着什么给 [element] 归类。
  void flowInto(Element? element, Expression? value) {
    final Element? key = _key(element);
    if (key == null || value == null) return;
    if (isListing(value)) listings.add(key);
    if (isEntity(value)) entities.add(key);
    if (isStat(value)) stats.add(key);
    if (isSize(value)) sizes.add(key);
    if (isSizeCollection(value)) sizeCollections.add(key);
  }
}

/// 实参的值（位置实参与命名实参一样看）。
Iterable<Expression> _values(ArgumentList arguments) =>
    arguments.arguments.map((Argument a) => a.argumentExpression);

/// 写操作的目标（变量 / 字段）。
Element? _writeTarget(Expression? target) {
  if (target == null) return null;
  final Expression x = _strip(target);
  return switch (x) {
    SimpleIdentifier() => _key(x.element),
    PrefixedIdentifier() => _key(x.identifier.element),
    PropertyAccess() => _key(x.propertyName.element),
    _ => null,
  };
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

/// [node] 是 [library] 里 [className] 的静态方法调用（`Future.wait(…)`）。
bool _isStaticOf(MethodInvocation node, String className, String library) {
  final Element? owner = node.methodName.element?.enclosingElement;
  return owner is InterfaceElement &&
      owner.name == className &&
      owner.library.uri.toString() == library;
}

bool _isIoType(DartType? type, Set<String> names) {
  if (type is! InterfaceType) return false;
  bool matches(InterfaceType t) =>
      names.contains(t.element.name) &&
      t.element.library.uri.toString() == 'dart:io';
  return matches(type) || type.allSupertypes.any(matches);
}

/// `dart:core` 的 `Iterable` / `Map`（及子类型）。
bool _isCoreCollection(DartType? type) {
  if (type is! InterfaceType) return false;
  bool matches(InterfaceType t) =>
      (t.element.name == 'Iterable' || t.element.name == 'Map') &&
      t.element.library.uri.toString() == 'dart:core';
  return matches(type) || type.allSupertypes.any(matches);
}

/// 一轮收集：哪些量装着什么。
class _Collect extends RecursiveAstVisitor<void> {
  _Collect(this.flow);

  final _Flow flow;

  @override
  void visitComment(Comment node) {}

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    flow.flowInto(node.declaredFragment?.element, node.initializer);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final TokenType op = node.operator.type;
    final Expression left = node.leftHandSide;
    if (left is IndexExpression) {
      // `sizes[k] = size`：大小写进集合。
      if (flow.isSize(node.rightHandSide)) {
        final Element? target = _writeTarget(left.realTarget);
        if (target != null) flow.sizeCollections.add(target);
      }
    } else if (op == TokenType.EQ || op == TokenType.QUESTION_QUESTION_EQ) {
      flow.flowInto(node.writeElement, node.rightHandSide);
    }
    super.visitAssignmentExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (flow._writesSize(node)) {
      final Element? target = _writeTarget(node.realTarget);
      if (target != null) flow.sizeCollections.add(target);
    }
    super.visitMethodInvocation(node);
  }

  void _loopVariable(Element? element, Expression iterable) {
    if (element == null) return;
    if (flow.isListing(iterable)) flow.entities.add(element);
    if (flow.isSizeCollection(iterable)) flow.sizes.add(element);
  }

  @override
  void visitForEachPartsWithDeclaration(ForEachPartsWithDeclaration node) {
    _loopVariable(node.loopVariable.declaredFragment?.element, node.iterable);
    super.visitForEachPartsWithDeclaration(node);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    _loopVariable(_key(node.identifier.element), node.iterable);
    super.visitForEachPartsWithIdentifier(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    final AstNode? arguments = node.parent;
    final AstNode? call = arguments?.parent;
    final List<FormalParameter> parameters =
        node.parameters?.parameters ?? const <FormalParameter>[];
    if (arguments is ArgumentList &&
        call is MethodInvocation &&
        call.realTarget != null) {
      final Expression target = call.realTarget!;
      if (flow.isListing(target)) {
        // 枚举结果上的闭包：实体类型的形参是实体。
        for (final FormalParameter parameter in parameters) {
          final FormalParameterElement? element =
              parameter.declaredFragment?.element;
          if (element != null && _isIoType(element.type, _entityTypes)) {
            flow.entities.add(element);
          }
        }
      }
      if (flow.isSizeCollection(target)) {
        // 大小集合上的闭包：元素形参是大小。
        final String name = call.methodName.name;
        final Iterable<FormalParameter> elementParameters = switch (name) {
          'reduce' => parameters,
          'fold' => parameters.skip(1).take(1),
          _ when _elementCallbacks.contains(name) => parameters.take(1),
          _ => const <FormalParameter>[],
        };
        for (final FormalParameter parameter in elementParameters) {
          final Element? element = parameter.declaredFragment?.element;
          if (element != null) flow.sizes.add(element);
        }
      }
    }
    super.visitFunctionExpression(node);
  }
}

/// 一个声明里的数值归约（见规则类注释）；顺带记下目录枚举出现的位置。
class _Reductions extends RecursiveAstVisitor<void> {
  _Reductions(this.flow, this.declaration, {bool countEscapes = true})
    : _escapes = countEscapes && _visibleOutsideLibrary(declaration);

  final _Flow flow;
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

  /// [size] 作 `+` / `+=` 的操作数。
  void _checkPlus(Expression size) {
    if (reduction != null) return;
    AstNode node = size;
    AstNode? parent = node.parent;
    while (parent is ParenthesizedExpression ||
        parent is AwaitExpression ||
        parent is AsExpression ||
        (parent is PostfixExpression &&
            parent.operator.type == TokenType.BANG) ||
        (parent is BinaryExpression &&
            parent.operator.type == TokenType.QUESTION_QUESTION) ||
        (parent is ConditionalExpression &&
            !identical(parent.condition, node))) {
      node = parent!;
      parent = node.parent;
    }
    if ((parent is AssignmentExpression &&
            parent.operator.type == TokenType.PLUS_EQ &&
            identical(parent.rightHandSide, node)) ||
        (parent is BinaryExpression &&
            parent.operator.type == TokenType.PLUS)) {
      if (flow.isSize(size)) _reduced(size);
    }
  }

  /// 把大小 / 大小集合交给一个归约形参的同单元函数；[function] 是被调的元素。
  void _checkHandOff(AstNode at, Element? function, ArgumentList arguments) {
    if (reduction != null || !flow._declaredHere(function)) return;
    final bool carries = _values(arguments)
        .any((Expression v) => flow.isSize(v) || flow.isSizeCollection(v));
    if (carries && flow.calleeReduces(function)) _reduced(at);
  }

  @override
  void visitComment(Comment node) {}

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String name = node.methodName.name;
    final Expression? target = node.realTarget;
    if (_listMethods.contains(name) &&
        _isIoMember(node, const <String>{'Directory'})) {
      sources.add(node.methodName);
    } else if (flow._declaredHere(node.methodName.element) &&
        (flow.isListing(node) || flow.isSizeCollection(node))) {
      // 返回枚举结果 / 大小集合的同单元函数：枚举来的数据从这里进入本声明。
      sources.add(node.methodName);
    }
    if (target != null &&
        (name == 'sum' || name == 'fold' || name == 'reduce') &&
        flow.isSizeCollection(target)) {
      if (name == 'sum') _reduced(node.methodName);
      // 合并函数是同单元函数的引用（闭包的形参已经是大小，落在 `+` 上）。
      for (final Expression a in _values(node.argumentList)) {
        if (a is SimpleIdentifier && flow.calleeReduces(a.element)) {
          _reduced(a);
        }
      }
    }
    _checkHandOff(node.methodName, node.methodName.element, node.argumentList);
    _checkPlus(node);
    super.visitMethodInvocation(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (node.propertyName.name == 'sum' &&
        flow.isSizeCollection(node.realTarget)) {
      _reduced(node.propertyName);
    }
    _checkPlus(node);
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (node.identifier.name == 'sum' && flow.isSizeCollection(node.prefix)) {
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
    if (_escapes &&
        _closures == 0 &&
        value != null &&
        flow.isSizeCollection(value)) {
      _reduced(value);
    }
    super.visitReturnStatement(node);
  }

  @override
  void visitExpressionFunctionBody(ExpressionFunctionBody node) {
    if (_escapes && _closures == 0 && flow.isSizeCollection(node.expression)) {
      _reduced(node.expression);
    }
    super.visitExpressionFunctionBody(node);
  }

  @override
  void visitYieldStatement(YieldStatement node) {
    if (_escapes && _closures == 0) {
      final Expression value = node.expression;
      if (node.star == null
          ? flow.isSize(value)
          : flow.isSizeCollection(value)) {
        _reduced(value);
      }
    }
    super.visitYieldStatement(node);
  }
}

/// 本编译单元里的顶层函数与方法声明，按元素索引。
class _IndexDeclarations extends RecursiveAstVisitor<void> {
  final Map<Element, AstNode> found = <Element, AstNode>{};

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    if (node.parent is CompilationUnit && element != null) {
      found.putIfAbsent(element, () => node);
    }
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    if (element != null) found.putIfAbsent(element, () => node);
    super.visitMethodDeclaration(node);
  }
}

/// 子树里有没有引用给定的量。
class _Refers extends RecursiveAstVisitor<void> {
  _Refers(this.elements);

  final Set<Element> elements;
  bool found = false;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (elements.contains(_key(node.element))) found = true;
  }
}

/// 一个函数（声明或闭包）的返回值：`=>` 的表达式与 `return` 的表达式，不进嵌套的闭包。
class _Returns extends RecursiveAstVisitor<void> {
  _Returns(this.root);

  /// 被看的那个函数。
  final AstNode root;
  final List<Expression> values = <Expression>[];
  int _closures = 0;

  @override
  void visitFunctionExpression(FunctionExpression node) {
    if (identical(node, root) || identical(node.parent, root)) {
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
