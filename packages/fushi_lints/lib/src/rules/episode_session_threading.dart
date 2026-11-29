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
/// 每个起播入口 `VideoEpisodeSlot.open()` 开一程，把拿到的 `VideoEpisodeSession` 当
/// 实参交给下层；下层只认手里那一程。两种写法会让「入口忘了开一程 / 下层在 await
/// 之后读到别的一程」看不出来：
///
/// - 把 `VideoEpisodeSlot.current` 直接当实参传下去（`session: _episodeSlot.current`）：
///   调用方没有在入口处捕获一程，等于让下层去读「此刻的当前一程」；
/// - 形参里已经有一程的函数又去读 `VideoEpisodeSlot.current`：它该用手里那一程。
///
/// 按解析出的 getter（`VideoEpisodeSlot` 上的 `current`）与形参的静态类型判定，
/// 不看变量名。两种都不吃豁免。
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
    'VideoEpisodeSlot.current read ({0}): {1}',
    correctionMessage:
        'Capture the session where the playback entry opens it '
        '(VideoEpisodeSlot.open() / a local captured at entry) and pass it '
        'down as a VideoEpisodeSession parameter.',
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
    final _Collector collector = _Collector();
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
}

class _Collector extends RecursiveAstVisitor<void> {
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!EpisodeSessionThreadingRule.isSlotCurrent(node.element)) return;
    // `slot.current` 整个表达式（前缀 / 属性访问）或裸的 `current`。
    final AstNode read = switch (node.parent) {
      final PrefixedIdentifier p when identical(p.identifier, node) => p,
      final PropertyAccess p when identical(p.propertyName, node) => p,
      _ => node,
    };
    if (_isArgument(read)) {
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
    if (_enclosingHasSessionParameter(read)) {
      sites.add(
        RuleSite(
          read,
          EpisodeSessionThreading.currentWithSessionInScope,
          'this function already receives a VideoEpisodeSession; use it.',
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

  /// 从 [read] 往外最近的具名函数 / 方法 / 构造函数（闭包按它所在的具名函数算）的
  /// 形参里有 `VideoEpisodeSession`。
  static bool _enclosingHasSessionParameter(AstNode read) {
    for (AstNode? n = read.parent; n != null; n = n.parent) {
      final FormalParameterList? params = switch (n) {
        MethodDeclaration() => n.parameters,
        FunctionDeclaration() => n.functionExpression.parameters,
        ConstructorDeclaration() => n.parameters,
        _ => null,
      };
      if (n is MethodDeclaration ||
          n is FunctionDeclaration ||
          n is ConstructorDeclaration) {
        if (params == null) return false;
        return params.parameters.any(
          (FormalParameter p) => EpisodeSessionThreadingRule.isSessionType(
            p.declaredFragment?.element.type,
          ),
        );
      }
    }
    return false;
  }
}
