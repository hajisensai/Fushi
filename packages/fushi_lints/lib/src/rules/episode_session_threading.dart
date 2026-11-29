import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/episode_session_threading.dart';
import '../ratchet.dart';

/// 「这一程起播属于谁」由起播入口开出、沿调用链传下去（架构重构 H2）。
///
/// 每个起播入口 `VideoEpisodeSlot.open(...)` 开一程，把拿到的 `VideoEpisodeSession`
/// 当实参交给下层；下层只认手里那一程。「读当前一程」指读 `VideoEpisodeSlot.current`，
/// 或读本库里任何一个（直接或经别的 getter 间接）读它的 getter——视频页的 `_episode`
/// （本集状态）、`_episodeIdentity`、`_currentProgressKey` 之类。按解析出的元素认，
/// 不看名字；getter 经 `RuleContext.allUnits` 在整个库（含各 part）里求闭包。
///
/// - [EpisodeSessionThreading.currentAsArgument]：把 `VideoEpisodeSlot.current` 直接
///   当实参传下去（`session: _episodeSlot.current`）；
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
    final Set<Element> getters = currentReadingGetters(<CompilationUnit>[
      for (final RuleContextUnit u in context.allUnits) u.unit,
    ]);
    final _Collector collector = _Collector(getters);
    unit.accept(collector);
    return collector.sites;
  }

  static bool _declaredInSessionLibrary(Element element) =>
      element.library?.uri.path.endsWith(_libraryPath) ?? false;

  /// [element] 是 `VideoEpisodeSlot.current` 这个 getter。
  static bool isSlotCurrent(Element? element) {
    if (element is! GetterElement) return false;
    final Element? owner = element.enclosingElement;
    return element.name == 'current' &&
        owner is InterfaceElement &&
        owner.name == 'VideoEpisodeSlot' &&
        _declaredInSessionLibrary(element);
  }

  /// [type] 是 `VideoEpisodeSession`（可空也算）。
  static bool isSessionType(DartType? type) {
    if (type is! InterfaceType) return false;
    final InterfaceElement element = type.element;
    return element.name == 'VideoEpisodeSession' &&
        _declaredInSessionLibrary(element);
  }

  /// [units]（一个库的全部编译单元）里直接或间接读 `VideoEpisodeSlot.current` 的
  /// getter（不动点：读了这样一个 getter 的 getter 也算）。
  static Set<Element> currentReadingGetters(List<CompilationUnit> units) {
    final Map<Element, FunctionBody> bodies = <Element, FunctionBody>{};
    for (final CompilationUnit unit in units) {
      unit.accept(_GetterBodies(bodies));
    }
    final Set<Element> reading = <Element>{};
    bool changed = true;
    while (changed) {
      changed = false;
      for (final MapEntry<Element, FunctionBody> e in bodies.entries) {
        if (reading.contains(e.key)) continue;
        final _ReadsCurrent probe = _ReadsCurrent(reading);
        e.value.accept(probe);
        if (probe.found) {
          reading.add(e.key);
          changed = true;
        }
      }
    }
    return reading;
  }
}

/// 收集库里每个 getter（类 / 扩展 / mixin 成员与顶层）的函数体。
class _GetterBodies extends RecursiveAstVisitor<void> {
  _GetterBodies(this.bodies);

  final Map<Element, FunctionBody> bodies;

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    if (node.isGetter && element != null) bodies[element] = node.body;
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    if (node.isGetter && element != null) {
      bodies[element] = node.functionExpression.body;
    }
    super.visitFunctionDeclaration(node);
  }
}

Element? _normalized(Element? element) => element?.baseElement;

class _ReadsCurrent extends RecursiveAstVisitor<void> {
  _ReadsCurrent(this.getters);

  final Set<Element> getters;
  bool found = false;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = _normalized(node.element);
    if (EpisodeSessionThreadingRule.isSlotCurrent(element) ||
        getters.contains(element)) {
      found = true;
    }
  }
}

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.getters);

  final Set<Element> getters;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (node.inDeclarationContext()) return;
    final Element? element = _normalized(node.element);
    final bool direct = EpisodeSessionThreadingRule.isSlotCurrent(element);
    if (!direct && !getters.contains(element)) return;
    // `slot.current` / `this._episode` 整个表达式，或裸的标识符。
    final AstNode read = switch (node.parent) {
      final PrefixedIdentifier p when identical(p.identifier, node) => p,
      final PropertyAccess p when identical(p.propertyName, node) => p,
      _ => node,
    };
    final AstNode? owner = _enclosingNamedDeclaration(read);
    // 读当前一程的 getter 自己的定义体不算（它就是那层间接）。
    if (owner is MethodDeclaration && owner.isGetter) {
      if (getters.contains(_normalized(owner.declaredFragment?.element))) {
        return;
      }
    }
    if (owner is FunctionDeclaration && owner.isGetter) {
      if (getters.contains(_normalized(owner.declaredFragment?.element))) {
        return;
      }
    }
    final String what = direct ? 'VideoEpisodeSlot.current' : node.name;
    if (direct && _isArgument(read)) {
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
      final String? name = switch (owner) {
        MethodDeclaration() => owner.name.lexeme,
        FunctionDeclaration() => owner.name.lexeme,
        _ => null,
      };
      if (name != null &&
          EpisodeSessionThreading.sameEpisodeReloadFunctions.contains(name)) {
        return;
      }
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
  /// 闭包体里的 await 不算外层的（闭包另算）；局部函数按外层算。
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
      if (a.end <= read.offset) return true;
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
