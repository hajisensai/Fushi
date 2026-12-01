import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/manga_chapter_navigation_boundary.dart';
import '../ratchet.dart';

/// 漫画章节导航的原语只在错误边界里用（BUG-5729）。
///
/// 选章 / 开章 / 换章要先读写库，失败时抛运行期异常（章已不在章表的 `OnlineMangaChapterNotListed`、源
/// 不可用……）；而导航入口大多是 fire-and-forget（按钮回调、下载表监听、来源回看结束时的继续阅读、伴屏
/// 点章），没人接就成了未处理异步错误、用户什么也看不到。所以原语的每一处使用都必须落在边界里。
///
/// 原语（按解析出的元素认）：
/// - `OnlineMangaLibraryService.selectChapter`；
/// - 漫画阅读器状态类 `_MangaFushiPageState` 的 `_openShelfChapter`、`_switchToChapter`。
///
/// 边界只认三种（调用与 tear-off 一样判）：
/// 1. 落在顶层函数 `guardMangaChapterNavigation`（声明在 `manga_chapter_navigation_guard.dart`）的实参里，
///    含实参闭包的体；
/// 2. 所在成员名以 `Unguarded` 结尾——这种成员把边界让给唯一的入口，于是它的**每一处引用**都必须落在
///    `guardMangaChapterNavigation` 的实参里（`unguarded_ref`，只在声明阅读器状态类的库里查）；
/// 3. 在一个 `try` 的主体里，且这个 `try` 有接住 `Exception`（`on Exception` / `on Object` / 裸 `catch`）的
///    子句。
///
/// 其余位置报 `outside_boundary:<所在成员>`；确实不需要边界的（原语之前没有会抛的步骤、调用方自己接）
/// 只能在账本里按「文件 × 成员 × 个数」登记理由。
///
/// 边界（规则管不到的，评审要人看）：落在 guard 实参里就算过，不核对实参是不是真被 await；`try` 只认
/// 词法包含，调用方在另一个函数里包的 `try` 不算（那一处照样报，按账本登记）；存进变量再间接调用的那一跳
/// 不追。
class MangaChapterNavigationBoundaryRule extends RatchetedRule {
  MangaChapterNavigationBoundaryRule()
    : super(
        MangaChapterNavigationBoundary.ledger,
        description: '漫画章节导航原语只在错误边界里用',
      );

  static const String ruleName = MangaChapterNavigationBoundary.ruleName;

  /// 阅读器状态类：私有原语与 `...Unguarded` 成员都属于声明它的库。
  static const String readerStateClass = '_MangaFushiPageState';

  static const String serviceClass = 'OnlineMangaLibraryService';

  static const String guardFunction = 'guardMangaChapterNavigation';

  static const String guardLibrarySuffix =
      '/media/manga/reader/manga_chapter_navigation_guard.dart';

  static const Set<String> readerPrimitives = <String>{
    '_openShelfChapter',
    '_switchToChapter',
  };

  static const LintCode code = LintCode(
    ruleName,
    'Manga chapter navigation outside an error boundary ({0}): {1}',
    correctionMessage:
        'Wrap the entry in guardMangaChapterNavigation (or move the step into '
        'an ...Unguarded member handed to it); a step that really needs no '
        'boundary is registered in packages/fushi_lints/lib/src/ledger/'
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

class _Collector extends RecursiveAstVisitor<void> {
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element is ExecutableElement) {
      if (_isPrimitive(element)) {
        _primitiveUse(node, element.name ?? '');
      } else if (_isUnguardedMember(element)) {
        _unguardedRef(node);
      }
    }
    super.visitSimpleIdentifier(node);
  }

  void _primitiveUse(SimpleIdentifier node, String primitive) {
    final String member = _memberName(node);
    if (member.endsWith('Unguarded')) return;
    if (_insideGuardArguments(node) || _insideCatchingTry(node)) return;
    sites.add(
      RuleSite(
        node,
        '${MangaChapterNavigationBoundary.outsideBoundaryKind}:$member',
        '$primitive can throw (chapter no longer listed, source unavailable) '
            'and navigation entries are mostly fire-and-forget.',
      ),
    );
  }

  void _unguardedRef(SimpleIdentifier node) {
    if (_insideGuardArguments(node)) return;
    sites.add(
      RuleSite(
        node,
        '${MangaChapterNavigationBoundary.unguardedRefKind}:${_memberName(node)}',
        '${node.name} has no boundary of its own; only hand it to '
            '${MangaChapterNavigationBoundaryRule.guardFunction}.',
      ),
    );
  }

  static bool _isPrimitive(ExecutableElement element) {
    if (element is! MethodElement) return false;
    final Element? owner = element.enclosingElement;
    if (owner is! ClassElement) return false;
    return switch (owner.name) {
      MangaChapterNavigationBoundaryRule.serviceClass =>
        element.name == 'selectChapter',
      MangaChapterNavigationBoundaryRule.readerStateClass =>
        MangaChapterNavigationBoundaryRule.readerPrimitives.contains(
          element.name,
        ),
      _ => false,
    };
  }

  /// 阅读器库（声明阅读器状态类的库，含它的 part）里名字以 `Unguarded` 结尾的成员。
  static bool _isUnguardedMember(ExecutableElement element) {
    final String name = element.name ?? '';
    if (!name.endsWith('Unguarded')) return false;
    if (element is! MethodElement) return false;
    return element.library.getClass(
          MangaChapterNavigationBoundaryRule.readerStateClass,
        ) !=
        null;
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

  static bool _insideGuardArguments(AstNode node) {
    for (AstNode? n = node.parent; n != null; n = n.parent) {
      if (n is ArgumentList) {
        final AstNode? call = n.parent;
        if (call is MethodInvocation && _isGuard(call.methodName.element)) {
          return true;
        }
      }
    }
    return false;
  }

  static bool _isGuard(Element? element) =>
      element is TopLevelFunctionElement &&
      element.name == MangaChapterNavigationBoundaryRule.guardFunction &&
      element.library.uri.path.endsWith(
        MangaChapterNavigationBoundaryRule.guardLibrarySuffix,
      );

  static bool _insideCatchingTry(AstNode node) {
    AstNode child = node;
    for (AstNode? n = node.parent; n != null; child = n, n = n.parent) {
      if (n is TryStatement &&
          identical(child, n.body) &&
          n.catchClauses.any(_catchesException)) {
        return true;
      }
    }
    return false;
  }

  static bool _catchesException(CatchClause clause) {
    final TypeAnnotation? type = clause.exceptionType;
    if (type == null) return true;
    final DartType? caught = type.type;
    if (caught is! InterfaceType) return false;
    final InterfaceElement element = caught.element;
    return element.library.uri.toString() == 'dart:core' &&
        (element.name == 'Exception' || element.name == 'Object');
  }
}
