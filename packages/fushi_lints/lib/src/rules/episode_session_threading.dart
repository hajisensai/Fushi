import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/episode_session_threading.dart';
import '../ratchet.dart';

/// 「这一程起播属于谁」由起播入口开出、沿调用链传下去（架构重构 H2）。
///
/// **不变式**：异步函数里第一个 `await` 之后，不读任何从「当前一程」派生的值；形参里
/// 已有一程的函数不读当前一程；当前一程不直接当实参传下去。
///
/// 每个起播入口 `VideoEpisodeSlot.open(...)` 开一程，把拿到的 `VideoEpisodeSession`
/// 当实参交给下层；下层只认手里那一程。「从当前一程派生的值」（[currentReaders]，
/// 经 `RuleContext.allUnits` 在整个库——含各 part——里按解析出的元素求不动点，不看
/// 名字）指：
/// - 会话库里带 `@currentSessionDerived` 的成员：`VideoEpisodeSlot.current`，以及
///   返回当前一程派生物的 `beginTask` / `currentTask` 发的任务票（票的 `.session`
///   就是当前一程）、`renew` 续上的一程。这个标记集合本身是闭合的
///   （[EpisodeSessionThreading.currentDerivedMarker]，不吃豁免）：分析会话库时按
///   数据流求出「返回值来自可重新赋值的会话存储（`VideoEpisodeSlot._current`）」的
///   同步成员——经局部变量、`return _current = …` 的右边、别的已派生成员一层层
///   传——且返回类型带着一程（`VideoEpisodeSession`，或会话库里有
///   `VideoEpisodeSession` getter 的类型，如任务票），它们必须带标记，带标记的必须是
///   它们；
/// - 本库里读它的 getter——视频页的 `_episode`（本集状态）、`_episodeIdentity`、
///   `_currentProgressKey` 之类；
/// - 本库里返回值读它的**同步**方法 / 函数（`VideoEpisodeState _stateOf() =>
///   slot.current.state`；异步函数是操作入口，它自己体内的 await 前后另行检查）；
/// - 本库里被赋过它的字段 / 顶层变量（`_snapshot = slot.current`，之后读 `_snapshot`
///   与读 current 同样会读到换集后的那一程或换集前的残值）；
/// - 在 `await` 之前造好、读了它的局部闭包，在 `await` 之后被调用（调用点按读算）。
///
/// **边界**（静态分析够不着、由行为测试守住的）：别的库的函数 / 注入的回调里读当前
/// 一程（调用点看不到它的函数体）、只有副作用不返回值的 helper（`void _touch() =>
/// _episode.path = ...` 被 await 之后调用——它读的是调用那一刻的当前一程，规则按
/// 「调用不返回派生值」不报）、经集合元素 / 闭包字段转存。这些由
/// `video_episode_session_test.dart` 等换集竞态行为测试驱动「await 期间换集」断言
/// 旧一程的写不落到新一集上。
///
/// - [EpisodeSessionThreading.currentAsArgument]：把直接返回当前一程的派生成员
///   （`VideoEpisodeSlot.current`、`renew()`）当实参传下去
///   （`session: _episodeSlot.current`）；
/// - [EpisodeSessionThreading.currentWithSessionInScope]：形参里已经有一程的函数又去
///   读当前一程（直接或经 getter）——它该用手里那一程；
/// - [EpisodeSessionThreading.currentAfterAwait]：异步函数在 `await` 之后（或在含
///   `await` 的循环里）读当前一程——等的那段时间可能已换集，读到的是别的一程，写进去
///   就写到了新一集上。入口处捕获 `final VideoEpisodeSession session = ...current;`，
///   await 之后经 `session.state` / `session.identity` 读写。只有登记在
///   [EpisodeSessionThreading.sameEpisodeReloadFunctions] 的「同一集重载」函数可以
///   （它们 await 之后拿到的是自己续上的那一程）。
///
/// 三种都不吃豁免额度。
class EpisodeSessionThreadingRule extends RatchetedRule {
  EpisodeSessionThreadingRule()
    : super(
        EpisodeSessionThreading.ledger,
        description: '起播的一程沿调用链传下去，下层不读当前一程',
      );

  static const String ruleName = EpisodeSessionThreading.ruleName;

  static const String _libraryPath =
      '/src/media/video/session/video_episode_session.dart';

  static const LintCode code = LintCode(
    ruleName,
    'Current-session read ({0}): {1}',
    correctionMessage:
        'Capture the session where the playback entry opens it '
        '(VideoEpisodeSlot.open() / a local captured at entry) and pass it '
        'down as a VideoEpisodeSession parameter; after an await, read and '
        'write episode state through that session.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} site(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/episode_session_threading.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final Set<Element> readers = currentReaders(<CompilationUnit>[
      for (final RuleContextUnit u in context.allUnits) u.unit,
    ]);
    final _Collector collector = _Collector(readers);
    unit.accept(collector);
    final LibraryElement? library = unit.declaredFragment?.element.library;
    if (library != null && _declaredInSessionLibrary(library)) {
      collector.sites.addAll(markerClosure(unit));
    }
    return collector.sites;
  }

  static bool _declaredInSessionLibrary(Element element) =>
      element.library?.uri.path.endsWith(_libraryPath) ?? false;

  static bool _isMarker(ElementAnnotation annotation) {
    final Element? element = annotation.element;
    return element is PropertyAccessorElement &&
        element.variable.name == 'currentSessionDerived' &&
        _declaredInSessionLibrary(element);
  }

  /// [element] 是会话库里带 `@currentSessionDerived` 的成员（返回当前一程或它的
  /// 派生物：`VideoEpisodeSlot.current` / `beginTask` / `currentTask` / `renew`）。
  static bool isCurrentDerived(Element? element) {
    final Element? base = element?.baseElement;
    return base is ExecutableElement &&
        _declaredInSessionLibrary(base) &&
        base.metadata.annotations.any(_isMarker);
  }

  /// [element] 是派生成员且直接返回一程（不是任务票）：它当实参传下去就是把「调用
  /// 那一刻的当前一程」交给下层。
  static bool returnsCurrentSession(Element? element) {
    final Element? base = element?.baseElement;
    return base is ExecutableElement &&
        isCurrentDerived(base) &&
        isSessionType(base.returnType);
  }

  /// [type] 带着一程：是 `VideoEpisodeSession`，或会话库里有返回
  /// `VideoEpisodeSession` 的 getter 的类型（任务票）。
  static bool carriesSession(DartType type) {
    if (isSessionType(type)) return true;
    if (type is! InterfaceType || !_declaredInSessionLibrary(type.element)) {
      return false;
    }
    return type.element.getters.any(
      (GetterElement g) => isSessionType(g.returnType),
    );
  }

  /// [element] 是会话库里可重新赋值的会话存储（非 final 的 `VideoEpisodeSession`
  /// 字段：槽位的「当前一程」）。
  static bool isMutableSessionStorage(Element? element) {
    final Element? key = readerKey(element);
    return key is FieldElement &&
        !key.isFinal &&
        _declaredInSessionLibrary(key) &&
        isSessionType(key.type);
  }

  /// 会话库里「带 `@currentSessionDerived`」与「按数据流派生当前一程」两个集合的差
  /// （见类文档）。
  static List<RuleSite> markerClosure(CompilationUnit unit) {
    final _SessionLibraryMembers members = _SessionLibraryMembers();
    unit.accept(members);
    final Set<Element> derived = <Element>{};
    bool changed = true;
    while (changed) {
      changed = false;
      for (final MapEntry<Element, List<Expression>> e
          in members.returns.entries) {
        if (derived.contains(e.key)) continue;
        final bool derives = e.value.any((Expression r) {
          final _DerivesCurrent probe = _DerivesCurrent(
            derived,
            members.locals,
          );
          r.accept(probe);
          return probe.found;
        });
        if (derives) {
          derived.add(e.key);
          changed = true;
        }
      }
    }
    final List<RuleSite> sites = <RuleSite>[];
    for (final MapEntry<ExecutableElement, AstNode> e
        in members.declarations.entries) {
      final ExecutableElement element = e.key;
      final String name = element.name ?? '';
      if (name.startsWith('_')) continue;
      final bool marked = isCurrentDerived(element);
      final bool derives =
          derived.contains(element) && carriesSession(element.returnType);
      if (derives == marked) continue;
      sites.add(
        RuleSite(
          e.value,
          EpisodeSessionThreading.currentDerivedMarker,
          derives
              ? '$name returns a value derived from the current session but '
                    'is not marked @currentSessionDerived, so reads of it '
                    'after an await go unchecked.'
              : '$name is marked @currentSessionDerived but its return value '
                    'does not come from the current session; drop the marker.',
          allowable: false,
        ),
      );
    }
    return sites;
  }

  /// [type] 是 `VideoEpisodeSession`（可空也算）。
  static bool isSessionType(DartType? type) {
    if (type is! InterfaceType) return false;
    final InterfaceElement element = type.element;
    return element.name == 'VideoEpisodeSession' &&
        _declaredInSessionLibrary(element);
  }

  /// [units]（一个库的全部编译单元）里从 `VideoEpisodeSlot.current` 派生值的元素：
  /// getter（体里读了）、方法 / 函数（返回值读了）、字段 / 顶层变量（被赋的值读了）。
  /// 不动点：读了其中任何一个的也算。字段按变量元素登记（读写两端的合成访问器都
  /// 归一到它，见 [readerKey]）。
  static Set<Element> currentReaders(List<CompilationUnit> units) {
    if (units.isEmpty) return <Element>{};
    final _Declarations d = _Declarations(
      units.first.declaredFragment?.element,
    );
    for (final CompilationUnit unit in units) {
      unit.accept(d);
    }
    final Set<Element> reading = <Element>{};
    // 值来源里的闭包不是派生值（它在被调用时才读，调用点另算，见 _closureCall）。
    bool reads(AstNode node) {
      final _ReadsCurrent probe = _ReadsCurrent(reading, intoClosures: false);
      node.accept(probe);
      return probe.found;
    }

    bool changed = true;
    while (changed) {
      changed = false;
      for (final MapEntry<Element, List<AstNode>> e in d.sources.entries) {
        if (reading.contains(e.key)) continue;
        if (e.value.any(reads)) {
          reading.add(e.key);
          changed = true;
        }
      }
    }
    return reading;
  }

  /// [element] 在 [currentReaders] 里的键：字段 / 顶层变量的合成 getter / setter 归一
  /// 到变量本身，其余取 base element。
  static Element? readerKey(Element? element) {
    final Element? base = element?.baseElement;
    if (base is PropertyAccessorElement && base.isOriginVariable) {
      return base.variable.baseElement;
    }
    return base;
  }
}

/// 库里每个可能派生当前一程的声明的「值来源」：getter 的函数体、方法 / 函数的返回
/// 表达式、字段 / 顶层变量的初始化与每次 `=` 赋值的右边。
class _Declarations extends RecursiveAstVisitor<void> {
  _Declarations(this.library);

  /// 被分析的库。字段快照只认本库声明的字段：别的库的字段（`VideoEpisodeState` 的
  /// 各项本集状态）是那一程自己的状态，经 `session.state.x` 读正是该有的写法。
  final LibraryElement? library;

  final Map<Element, List<AstNode>> sources = <Element, List<AstNode>>{};

  void _add(Element? element, AstNode source) {
    final Element? key = EpisodeSessionThreadingRule.readerKey(element);
    if (key == null) return;
    (sources[key] ??= <AstNode>[]).add(source);
  }

  bool _ownVariable(Element? key) =>
      (key is FieldElement || key is TopLevelVariableElement) &&
      library != null &&
      identical(key!.library?.baseElement, library!.baseElement);

  void _function(Element? element, bool isGetter, FunctionBody body) {
    // 异步函数是一次操作的入口（它在自己入口处捕获一程，体内 await 前后另行检查），
    // 返回值不是「调用那一刻的当前一程」的快照；无返回值的只有副作用（边界）。
    if (body.isAsynchronous || (!isGetter && !_returnsValue(element))) return;
    if (isGetter) {
      _add(element, body);
    } else if (body is ExpressionFunctionBody) {
      _add(element, body.expression);
    } else if (body is BlockFunctionBody) {
      final List<Expression> returns = <Expression>[];
      body.block.accept(_Returns(returns));
      for (final Expression r in returns) {
        _add(element, r);
      }
    }
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (!node.isSetter) {
      _function(node.declaredFragment?.element, node.isGetter, node.body);
    }
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    // 局部函数声明不进库级不动点（它的元素只在本函数里可见，调用点照常按读算）。
    if (node.parent is! FunctionDeclarationStatement && !node.isSetter) {
      _function(
        node.declaredFragment?.element,
        node.isGetter,
        node.functionExpression.body,
      );
    }
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    final Expression? init = node.initializer;
    if (init != null && _ownVariable(element)) {
      _add(element, init);
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Element? written = node.writeElement;
    final Element? key = EpisodeSessionThreadingRule.readerKey(written);
    if (node.operator.type == TokenType.EQ && _ownVariable(key)) {
      _add(key, node.rightHandSide);
    }
    super.visitAssignmentExpression(node);
  }
}

/// [element] 返回一个值（不是 `void` / `Future<void>` / `FutureOr<void>`）。
bool _returnsValue(Element? element) {
  if (element is! ExecutableElement) return false;
  DartType type = element.returnType;
  if (type is InterfaceType &&
      (type.isDartAsyncFuture || type.isDartAsyncFutureOr) &&
      type.typeArguments.length == 1) {
    type = type.typeArguments.single;
  }
  return type is! VoidType;
}

/// 一个函数体自己的 `return` 表达式（不进嵌套函数）。
class _Returns extends RecursiveAstVisitor<void> {
  _Returns(this.out);

  final List<Expression> out;

  @override
  void visitReturnStatement(ReturnStatement node) {
    final Expression? e = node.expression;
    if (e != null) out.add(e);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {}
}

class _ReadsCurrent extends RecursiveAstVisitor<void> {
  _ReadsCurrent(this.readers, {this.intoClosures = true});

  final Set<Element> readers;

  /// 为 false 时不进嵌套闭包（求值来源时用：闭包不是派生值）。
  final bool intoClosures;
  bool found = false;

  @override
  void visitFunctionExpression(FunctionExpression node) {
    if (intoClosures) super.visitFunctionExpression(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (_isPlainWrite(node)) return;
    final Element? element = node.element?.baseElement;
    if (EpisodeSessionThreadingRule.isCurrentDerived(element) ||
        readers.contains(EpisodeSessionThreadingRule.readerKey(element))) {
      found = true;
    }
  }
}

/// [node] 是 `x = ...` 的左边（只写不读）。
bool _isPlainWrite(SimpleIdentifier node) {
  AstNode target = node;
  final AstNode? parent = node.parent;
  if (parent is PrefixedIdentifier && identical(parent.identifier, node)) {
    target = parent;
  } else if (parent is PropertyAccess && identical(parent.propertyName, node)) {
    target = parent;
  }
  final AstNode? assignment = target.parent;
  return assignment is AssignmentExpression &&
      identical(assignment.leftHandSide, target) &&
      assignment.operator.type == TokenType.EQ;
}

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.readers);

  final Set<Element> readers;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (node.inDeclarationContext() || _isPlainWrite(node)) return;
    final Element? element = node.element?.baseElement;
    final bool derived = EpisodeSessionThreadingRule.isCurrentDerived(element);
    if (derived ||
        readers.contains(EpisodeSessionThreadingRule.readerKey(element))) {
      _read(
        node,
        derived: derived,
        session: EpisodeSessionThreadingRule.returnsCurrentSession(element),
      );
      return;
    }
    _closureCall(node);
  }

  /// 局部闭包在 await 之前造好、读了当前一程，在 await 之后被调用：调用点按读算。
  void _closureCall(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element is! LocalVariableElement) return;
    final AstNode? parent = node.parent;
    final bool invoked =
        (parent is MethodInvocation && identical(parent.methodName, node)) ||
        (parent is FunctionExpressionInvocation &&
            identical(parent.function, node));
    if (!invoked) return;
    final AstNode? owner = _enclosingNamedDeclaration(node);
    if (owner == null) return;
    final _LocalClosures closures = _LocalClosures(element);
    owner.accept(closures);
    final bool readsCurrent = closures.values.any((FunctionExpression f) {
      final _ReadsCurrent probe = _ReadsCurrent(readers);
      f.body.accept(probe);
      return probe.found;
    });
    if (!readsCurrent || !_afterAwait(node, owner)) return;
    if (_isSameEpisodeReload(owner)) return;
    sites.add(
      RuleSite(
        parent!,
        EpisodeSessionThreading.currentAfterAwait,
        'the closure ${node.name} reads the current session and is invoked '
        'after an await, when another episode may have started; capture the '
        'session at entry and use session.state / session.identity.',
        allowable: false,
      ),
    );
  }

  static bool _isSameEpisodeReload(AstNode owner) {
    final String? name = switch (owner) {
      MethodDeclaration() => owner.name.lexeme,
      FunctionDeclaration() => owner.name.lexeme,
      _ => null,
    };
    return name != null &&
        EpisodeSessionThreading.sameEpisodeReloadFunctions.contains(name);
  }

  void _read(
    SimpleIdentifier node, {
    required bool derived,
    required bool session,
  }) {
    // `slot.current` / `slot.beginTask(k)` / `this._episode` 整个表达式，或裸的标识符。
    final AstNode read = switch (node.parent) {
      final PrefixedIdentifier p when identical(p.identifier, node) => p,
      final PropertyAccess p when identical(p.propertyName, node) => p,
      final MethodInvocation m when identical(m.methodName, node) => m,
      _ => node,
    };
    final AstNode? owner = _enclosingNamedDeclaration(read);
    // 派生当前一程的同步 getter / 方法自己的定义体不算（它就是那层间接）；异步的
    // 照常按 await 前后判。
    final (Element? ownerElement, FunctionBody? ownerBody) = switch (owner) {
      MethodDeclaration() => (owner.declaredFragment?.element, owner.body),
      FunctionDeclaration() => (
        owner.declaredFragment?.element,
        owner.functionExpression.body,
      ),
      _ => (null, null),
    };
    if (ownerBody != null &&
        !ownerBody.isAsynchronous &&
        readers.contains(EpisodeSessionThreadingRule.readerKey(ownerElement))) {
      return;
    }
    final String what = derived ? 'VideoEpisodeSlot.${node.name}' : node.name;
    if (session && _isArgument(read)) {
      sites.add(
        RuleSite(
          read,
          EpisodeSessionThreading.currentAsArgument,
          'it is passed straight down as an argument, so the callee runs '
          'against whatever session is current by then.',
          allowable: false,
        ),
      );
      return;
    }
    if (_hasSessionParameter(owner)) {
      sites.add(
        RuleSite(
          read,
          EpisodeSessionThreading.currentWithSessionInScope,
          '$what reads the current session, but this function already '
          'receives a VideoEpisodeSession; use it.',
          allowable: false,
        ),
      );
      return;
    }
    if (owner != null && _afterAwait(read, owner)) {
      if (_isSameEpisodeReload(owner)) return;
      sites.add(
        RuleSite(
          read,
          EpisodeSessionThreading.currentAfterAwait,
          '$what reads the current session after an await, when another '
          'episode may have started; capture the session at entry and use '
          'session.state / session.identity.',
          allowable: false,
        ),
      );
    }
  }

  static bool _isArgument(AstNode read) {
    AstNode? parent = read.parent;
    while (parent is ParenthesizedExpression) {
      parent = parent.parent;
    }
    if (parent is NamedArgument) parent = parent.parent;
    return parent is ArgumentList;
  }

  /// 从 [read] 往外最近的具名函数 / 方法 / 构造函数（闭包按它所在的具名函数算）。
  static AstNode? _enclosingNamedDeclaration(AstNode read) {
    for (AstNode? n = read.parent; n != null; n = n.parent) {
      if (n is MethodDeclaration ||
          n is FunctionDeclaration &&
              n.parent is! FunctionDeclarationStatement ||
          n is ConstructorDeclaration) {
        return n;
      }
    }
    return null;
  }

  static bool _hasSessionParameter(AstNode? owner) {
    final FormalParameterList? params = switch (owner) {
      MethodDeclaration() => owner.parameters,
      FunctionDeclaration() => owner.functionExpression.parameters,
      ConstructorDeclaration() => owner.parameters,
      _ => null,
    };
    if (params == null) return false;
    return params.parameters.any(
      (FormalParameter p) => EpisodeSessionThreadingRule.isSessionType(
        p.declaredFragment?.element.type,
      ),
    );
  }

  /// [read] 在 [owner] 的函数体里排在某个 `await` 之后，或在一个含 `await` 的循环里。
  /// 闭包体里的 await 不算外层的（闭包另算）；局部函数按外层算。await 所在的 `if`
  /// 分支必定 `return` / `throw`、而 [read] 不在这个分支里时，这个 await 到不了 [read]
  /// （`if (!marking) { await probe(); …; return; }` 之后的读不算 await 之后）。
  static bool _afterAwait(AstNode read, AstNode owner) {
    final FunctionBody? body = switch (owner) {
      MethodDeclaration() => owner.body,
      FunctionDeclaration() => owner.functionExpression.body,
      ConstructorDeclaration() => owner.body,
      _ => null,
    };
    if (body == null || !body.isAsynchronous) return false;
    final _Awaits awaits = _Awaits(body);
    body.accept(awaits);
    for (final AstNode a in awaits.found) {
      if (a.end <= read.offset && _reaches(a, read)) return true;
      // 循环：这次读排在 await 前面，但下一圈就在它之后。
      for (AstNode? n = read.parent; n != null && n != body; n = n.parent) {
        if ((n is ForStatement || n is WhileStatement || n is DoStatement) &&
            a.offset >= n.offset &&
            a.end <= n.end) {
          return true;
        }
      }
    }
    return false;
  }
}

/// 排在 [read] 前面的 [await] 能不能走到 [read]：从 [await] 往上，到包含 [read] 的
/// 那一层之前，经过的某个 `if` 分支必定 `return` / `throw` 就走不到。
bool _reaches(AstNode await, AstNode read) {
  for (AstNode? n = await; n != null; n = n.parent) {
    if (read.offset >= n.offset && read.end <= n.end) return true;
    final AstNode? parent = n.parent;
    if (parent is IfStatement &&
        (identical(parent.thenStatement, n) ||
            identical(parent.elseStatement, n)) &&
        _alwaysExits(n as Statement)) {
      return false;
    }
  }
  return true;
}

/// [s] 的每条路径都以 `return` / `throw` / `rethrow` 结束。
bool _alwaysExits(Statement s) => switch (s) {
  ReturnStatement() => true,
  ExpressionStatement(:final Expression expression) =>
    expression is ThrowExpression || expression is RethrowExpression,
  Block(:final NodeList<Statement> statements) =>
    statements.isNotEmpty && _alwaysExits(statements.last),
  IfStatement(
    :final Statement thenStatement,
    :final Statement? elseStatement,
  ) =>
    elseStatement != null &&
        _alwaysExits(thenStatement) &&
        _alwaysExits(elseStatement),
  _ => false,
};

/// 本函数里赋给局部变量 [variable] 的闭包（初始化与 `=` 赋值）。
class _LocalClosures extends RecursiveAstVisitor<void> {
  _LocalClosures(this.variable);

  final LocalVariableElement variable;
  final List<FunctionExpression> values = <FunctionExpression>[];

  void _add(Expression? e) {
    Expression? x = e;
    while (x is ParenthesizedExpression) {
      x = x.expression;
    }
    if (x is FunctionExpression) values.add(x);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    if (identical(node.declaredFragment?.element, variable)) {
      _add(node.initializer);
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    if (identical(node.writeElement, variable) &&
        node.operator.type == TokenType.EQ) {
      _add(node.rightHandSide);
    }
    super.visitAssignmentExpression(node);
  }
}

/// [body] 里属于这一层（不在嵌套闭包里）的 `await` / `await for`。
class _Awaits extends RecursiveAstVisitor<void> {
  _Awaits(this.body);

  final FunctionBody body;
  final List<AstNode> found = <AstNode>[];

  @override
  void visitFunctionExpression(FunctionExpression node) {
    // 局部函数声明（`Future<void> f() async {...}`）的体与闭包都另算。
  }

  @override
  void visitAwaitExpression(AwaitExpression node) {
    found.add(node);
    super.visitAwaitExpression(node);
  }

  @override
  void visitForStatement(ForStatement node) {
    if (node.awaitKeyword != null) found.add(node.forLoopParts);
    super.visitForStatement(node);
  }
}

/// 会话库里的成员声明、同步成员的返回表达式、各函数里局部变量得到过的值。
class _SessionLibraryMembers extends RecursiveAstVisitor<void> {
  final Map<ExecutableElement, AstNode> declarations =
      <ExecutableElement, AstNode>{};
  final Map<Element, List<Expression>> returns = <Element, List<Expression>>{};
  final Map<Element, List<Expression>> locals = <Element, List<Expression>>{};

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final ExecutableElement? element = node.declaredFragment?.element;
    if (element != null && !node.isSetter) {
      declarations[element] = node;
      final FunctionBody body = node.body;
      if (!body.isAsynchronous) {
        final List<Expression> out = returns[element] ??= <Expression>[];
        if (body is ExpressionFunctionBody) {
          out.add(body.expression);
        } else if (body is BlockFunctionBody) {
          body.block.accept(_Returns(out));
        }
      }
    }
    super.visitMethodDeclaration(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    final Expression? init = node.initializer;
    if (element is LocalVariableElement && init != null) {
      (locals[element] ??= <Expression>[]).add(init);
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Element? element = node.writeElement;
    if (element is LocalVariableElement && node.operator.type == TokenType.EQ) {
      (locals[element] ??= <Expression>[]).add(node.rightHandSide);
    }
    super.visitAssignmentExpression(node);
  }
}

/// 表达式的值来自可重新赋值的会话存储，或来自已派生的成员：局部变量按它得到过的值
/// 展开，`x = v` 只看右边（左边是写，不是读），不进闭包。
class _DerivesCurrent extends RecursiveAstVisitor<void> {
  _DerivesCurrent(this.derived, this.locals);

  final Set<Element> derived;
  final Map<Element, List<Expression>> locals;
  final Set<Element> _seen = <Element>{};
  bool found = false;

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (found || _isPlainWrite(node)) return;
    final Element? element = node.element?.baseElement;
    if (element is LocalVariableElement) {
      final List<Expression>? values = locals[element];
      if (values == null || !_seen.add(element)) return;
      for (final Expression v in values) {
        v.accept(this);
      }
      return;
    }
    if (EpisodeSessionThreadingRule.isMutableSessionStorage(element) ||
        derived.contains(element)) {
      found = true;
    }
  }
}
