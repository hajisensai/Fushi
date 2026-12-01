import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/manga_chapter_navigation_boundary.dart';
import '../ratchet.dart';

/// 漫画章节导航的原语只在错误边界里用（BUG-5729）。
///
/// 选章 / 开章要先读写库，失败时抛运行期异常（章已不在章表的 `OnlineMangaChapterNotListed`、源不可用……）；
/// 而导航入口大多是 fire-and-forget（按钮回调、下载表监听、来源回看结束时的继续阅读、伴屏点章），没人接
/// 就成了未处理异步错误、用户什么也看不到。所以原语的每一处使用都必须落在边界里。
///
/// 原语（按解析出的元素认）：`OnlineMangaLibraryService.selectChapter`（含子类沿覆写链的覆写）与漫画
/// 阅读器状态类 `_MangaFushiPageState` 的 `_openShelfChapter`。换章 `_switchToChapter` 不是原语：它自己
/// 就是一个边界（体内 try，catch 经 `reportMangaChapterNavigationFailure` 呈现），本规则照样查它体内的原语。
///
/// 一次使用（调用或 tear-off；文档注释里的引用不算）必须满足下面之一：
/// 1. **交给导航边界**：原语的 Future 直接作为 `guardMangaChapterNavigation` 的实参（tear-off），或在直接作为
///    它实参的闭包里**被 await / 被 return / 是箭头体**；
/// 2. **在 `...Unguarded` 可执行元素的体里被 await / return**——这种元素把边界让给唯一的入口，于是任何库里
///    名字以 `Unguarded` 结尾的方法 / 函数，它的**每一处引用**同样必须按第 1 条交给导航边界（`unguarded_ref`）；
///    豁免与引用检查用同一个元素谓词；
/// 3. **在会呈现失败的 try 里被 await**（只认 await：async 函数在 try 里 `return` 一个 Future，它的失败不进
///    本函数的 catch）：同一函数体内、主体包住它的**最内层带 catch 的 try** 有一个接住 `Exception`
///    （`on Exception` / `on Object` / 裸 `catch`）的子句，且它的**每个** catch 子句体（不跨闭包）都调用了
///    `reportMangaChapterNavigationFailure`、不 `throw` / `rethrow`。不往外层 try 找——内层某个子句静默吞掉
///    或再抛，外层的呈现就收不到（或者收到的是被吞掉之外的那部分）。
///
/// 「被 await / return」要求原语的值直接在 `await` / `return` / 箭头体下（越过括号；条件表达式的两支
/// `await (c ? a : b)` 都算直接在下面）；`unawaited(...)`、存进变量、在闭包里调用都不算——那样 Future 的
/// 失败离开了边界。其余位置报 `outside_boundary:<所在成员>`；确实另有呈现的
/// 只能在账本里按「文件 × 成员 × 个数」登记理由。
///
/// 边界（规则管不到的，评审要人看）：`guardMangaChapterNavigation` 本身会不会 await 它的 body 不归本规则；
/// 原语的 Future 被 await 之后、结果再被别处丢弃不追。
class MangaChapterNavigationBoundaryRule extends RatchetedRule {
  MangaChapterNavigationBoundaryRule()
    : super(
        MangaChapterNavigationBoundary.ledger,
        description: '漫画章节导航原语只在错误边界里用',
      );

  static const String ruleName = MangaChapterNavigationBoundary.ruleName;

  /// 阅读器状态类：私有原语 `_openShelfChapter` 的宿主。
  static const String readerStateClass = '_MangaFushiPageState';

  static const String serviceClass = 'OnlineMangaLibraryService';

  static const String guardFunction = 'guardMangaChapterNavigation';

  static const String reportFunction = 'reportMangaChapterNavigationFailure';

  static const String guardLibrarySuffix =
      '/media/manga/reader/manga_chapter_navigation_guard.dart';

  static const LintCode code = LintCode(
    ruleName,
    'Manga chapter navigation outside an error boundary ({0}): {1}',
    correctionMessage:
        'Await / return it inside a closure handed directly to '
        'guardMangaChapterNavigation (or inside an ...Unguarded member handed '
        'to it), or inside a try whose Exception catch calls '
        'reportMangaChapterNavigationFailure. A step with its own presentation '
        'is registered in packages/fushi_lints/lib/src/ledger/'
        'manga_chapter_navigation_boundary.dart with a reason.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/manga_chapter_navigation_boundary.dart.',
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

class _Collector extends CodeVisitor {
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element is ExecutableElement) {
      if (_isPrimitive(element)) {
        if (!_handedToGuard(node) &&
            !_awaitedInUnguarded(node) &&
            !_awaitedInReportingTry(node)) {
          sites.add(
            RuleSite(
              node,
              '${MangaChapterNavigationBoundary.outsideBoundaryKind}:'
                  '${_memberName(node)}',
              '${element.name} can throw (chapter no longer listed, source '
                  'unavailable) and navigation entries are mostly fire-and-forget.',
            ),
          );
        }
      } else if (_isUnguarded(element)) {
        if (!_handedToGuard(node) && !_awaitedInUnguarded(node)) {
          sites.add(
            RuleSite(
              node,
              '${MangaChapterNavigationBoundary.unguardedRefKind}:'
                  '${_memberName(node)}',
              '${node.name} has no boundary of its own; only hand it to '
                  '${MangaChapterNavigationBoundaryRule.guardFunction}.',
            ),
          );
        }
      }
    }
    super.visitSimpleIdentifier(node);
  }

  static bool _isPrimitive(ExecutableElement element) {
    if (element is! MethodElement) return false;
    final Element? owner = element.enclosingElement;
    if (owner is! InterfaceElement) return false;
    if (element.name == '_openShelfChapter') {
      return owner.name == MangaChapterNavigationBoundaryRule.readerStateClass;
    }
    if (element.name != 'selectChapter') return false;
    // 沿覆写链：服务类自己，或它的任何子类（覆写的 selectChapter 解析到子类的方法元素）。
    bool isService(InterfaceElement e) =>
        e.name == MangaChapterNavigationBoundaryRule.serviceClass;
    return isService(owner) ||
        owner.allSupertypes.any((InterfaceType t) => isService(t.element));
  }

  /// 名字以 `Unguarded` 结尾的方法 / 函数（任何库）。豁免（第 2 条）与引用检查共用它。
  static bool _isUnguarded(Element? element) =>
      element is ExecutableElement &&
      element is! ConstructorElement &&
      (element.name ?? '').endsWith('Unguarded');

  static bool _isGuard(Element? element) =>
      element is TopLevelFunctionElement &&
      element.name == MangaChapterNavigationBoundaryRule.guardFunction &&
      element.library.uri.path.endsWith(
        MangaChapterNavigationBoundaryRule.guardLibrarySuffix,
      );

  static bool _isReport(Element? element) =>
      element is TopLevelFunctionElement &&
      element.name == MangaChapterNavigationBoundaryRule.reportFunction &&
      element.library.uri.path.endsWith(
        MangaChapterNavigationBoundaryRule.guardLibrarySuffix,
      );

  /// 标识符所代表的那个值（调用 / tear-off 整体，含 `a.b` / `a?.b` 的前缀）。
  static Expression _valueOf(SimpleIdentifier id) {
    final AstNode? parent = id.parent;
    if (parent is MethodInvocation && identical(parent.methodName, id)) {
      return parent;
    }
    if (parent is PrefixedIdentifier && identical(parent.identifier, id)) {
      return parent;
    }
    if (parent is PropertyAccess && identical(parent.propertyName, id)) {
      return parent;
    }
    return id;
  }

  static AstNode? _skipParens(Expression value) {
    AstNode? p = value.parent;
    while (p is ParenthesizedExpression) {
      p = p.parent;
    }
    return p;
  }

  /// 直接消费这个值的节点：越过括号与条件表达式的分支（`await (c ? a : b)` 里 `a`、`b` 都直接在
  /// `await` 下；条件本身不是分支）。
  static AstNode? _consumer(Expression value) {
    Expression v = value;
    for (;;) {
      final AstNode? p = v.parent;
      if (p is ParenthesizedExpression) {
        v = p;
      } else if (p is ConditionalExpression && !identical(p.condition, v)) {
        v = p;
      } else {
        return p;
      }
    }
  }

  /// 值被直接 await / return / 作为箭头体时，消费它的那个函数体；否则 null。
  static FunctionBody? _consumingBody(Expression value) {
    final AstNode? p = _consumer(value);
    if (p is ExpressionFunctionBody) return p;
    if (p is AwaitExpression || p is ReturnStatement) {
      return p!.thisOrAncestorOfType<FunctionBody>();
    }
    return null;
  }

  static bool _isGuardArguments(AstNode? node) {
    if (node is! ArgumentList) return false;
    final AstNode? call = node.parent;
    return call is MethodInvocation && _isGuard(call.methodName.element);
  }

  /// 第 1 条：tear-off 直接作为 guard 实参，或在直接作为 guard 实参的闭包里被 await / return / 是箭头体。
  static bool _handedToGuard(SimpleIdentifier id) {
    final Expression value = _valueOf(id);
    if (_isGuardArguments(_consumer(value))) return true;
    final FunctionBody? body = _consumingBody(value);
    final AstNode? closure = body?.parent;
    return closure is FunctionExpression && _isGuardArguments(closure.parent);
  }

  /// 第 2 条：在 `...Unguarded` 方法 / 函数自己的体里（不跨闭包）被 await / return。
  static bool _awaitedInUnguarded(SimpleIdentifier id) {
    final FunctionBody? body = _consumingBody(_valueOf(id));
    final AstNode? owner = body?.parent;
    final Element? element = switch (owner) {
      MethodDeclaration() => owner.declaredFragment?.element,
      FunctionExpression(:final AstNode? parent)
          when parent is FunctionDeclaration =>
        parent.declaredFragment?.element,
      _ => null,
    };
    return _isUnguarded(element);
  }

  /// 第 3 条：被 **await**（`return` 不算：async 函数在 try 里 return 一个 Future，它的失败不进本
  /// 函数的 catch），且同一函数体内、主体包住它的**最内层带 catch 的 try** 会呈现失败——有子句接得住
  /// `Exception`，并且它的**每个** catch 子句都调用了失败呈现、不再抛。不往外层 try 找：内层子句静默
  /// 吞掉或再抛，外层的呈现就收不到。
  static bool _awaitedInReportingTry(SimpleIdentifier id) {
    final Expression value = _valueOf(id);
    final AstNode? consumer = _consumer(value);
    if (consumer is! AwaitExpression) return false;
    final FunctionBody? body = consumer.thisOrAncestorOfType<FunctionBody>();
    if (body == null) return false;
    AstNode child = value;
    for (AstNode? n = value.parent; n != null; child = n, n = n.parent) {
      if (identical(n, body)) return false;
      if (n is TryStatement &&
          identical(child, n.body) &&
          n.catchClauses.isNotEmpty) {
        return n.catchClauses.any(_catchesException) &&
            n.catchClauses.every(_reportsWithoutRethrow);
      }
    }
    return false;
  }

  /// 子句接得住 `Exception`：`on Exception` / `on Object` / 裸 `catch`。
  static bool _catchesException(CatchClause clause) {
    final TypeAnnotation? type = clause.exceptionType;
    if (type == null) return true;
    final DartType? caught = type.type;
    if (caught is! InterfaceType) return false;
    final InterfaceElement element = caught.element;
    return element.library.uri.toString() == 'dart:core' &&
        (element.name == 'Exception' || element.name == 'Object');
  }

  /// 子句体（不跨闭包）调用了失败呈现，且不 `throw` / `rethrow`。
  static bool _reportsWithoutRethrow(CatchClause clause) {
    final _CatchBodyScan scan = _CatchBodyScan();
    clause.body.accept(scan);
    return scan.reports && !scan.throws;
  }

  /// 所在的类成员 / 顶层函数名（局部函数、闭包算进外层成员）。
  static String _memberName(AstNode node) {
    for (AstNode? n = node.parent; n != null; n = n.parent) {
      if (n is MethodDeclaration) return n.name.lexeme;
      if (n is FunctionDeclaration && n.parent is CompilationUnit) {
        return n.name.lexeme;
      }
    }
    return '<top>';
  }
}

/// catch 体（不进闭包）：有没有调用失败呈现、有没有再抛。
class _CatchBodyScan extends CodeVisitor {
  bool reports = false;
  bool throws = false;

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_Collector._isReport(node.methodName.element)) reports = true;
    super.visitMethodInvocation(node);
  }

  @override
  void visitThrowExpression(ThrowExpression node) {
    throws = true;
    super.visitThrowExpression(node);
  }

  @override
  void visitRethrowExpression(RethrowExpression node) {
    throws = true;
    super.visitRethrowExpression(node);
  }
}
