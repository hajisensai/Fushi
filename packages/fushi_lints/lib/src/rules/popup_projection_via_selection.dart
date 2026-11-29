import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/popup_projection_via_selection.dart';
import '../ratchet.dart';

/// 交给渲染方的弹窗词条只经 `DictionarySearchResult.popupJsonFor(selection)`。
///
/// 词典可见性只有一个实现（`LookupDocument.withoutDictionaries` /
/// `visibleUnder(DictionarySelection)`）：关掉的词典的释义 / 频率 / 音高、汉字部分
/// 关掉的词典的汉字条目都在那里摘。`LookupDocument.toPopupJson()` 是不带可见性的
/// 原样投影，app 里直接用它就绕过了那一步——查词历史回放、对端 / 串流结果会把关掉的
/// 词典原样交给 popup.js（它自己不过滤）。
///
/// 按引用解析出的**方法元素**判定（`fushi_dictionary` 包里 `LookupDocument` 的
/// `toPopupJson`）：调用、tear-off、经别名 / 前缀导入都算；同名的别的方法、文档注释
/// 里的 `[LookupDocument.toPopupJson]` 不算。
class PopupProjectionViaSelection extends RatchetedRule {
  PopupProjectionViaSelection()
    : super(
        PopupProjection.ledger,
        description: '弹窗词条只经 popupJsonFor(selection)',
      );

  static const String ruleName = PopupProjection.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't project {0}() directly: {1}",
    correctionMessage:
        'Use DictionarySearchResult.popupJsonFor(selection) / '
        'visibleUnder(selection) with AppModel.lookupSelection.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} direct {0}() reference(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/popup_projection_via_selection.dart.',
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

  /// [element] 是否就是 `fushi_dictionary` 包里 `LookupDocument.toPopupJson`。
  static bool isUnfilteredProjection(Element? element) {
    if (element is! MethodElement) return false;
    if (element.name != PopupProjection.toPopupJson || element.isStatic) {
      return false;
    }
    final Element? owner = element.enclosingElement;
    if (owner is! ClassElement || owner.name != 'LookupDocument') return false;
    final Uri uri = owner.library.uri;
    return uri.isScheme('package') &&
        uri.pathSegments.isNotEmpty &&
        uri.pathSegments.first == 'fushi_dictionary';
  }
}

class _Collector extends RecursiveAstVisitor<void> {
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (PopupProjectionViaSelection.isUnfilteredProjection(node.element)) {
      sites.add(
        RuleSite(
          node,
          PopupProjection.toPopupJson,
          'it ignores the dictionary selection, so a replayed / remote result '
          'hands hidden dictionaries to popup.js.',
        ),
      );
    }
  }
}
