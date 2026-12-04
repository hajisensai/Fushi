import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/stored_path_expect_mismatch.dart';
import '../ratchet.dart';
import 'stored_path_compare_by_value.dart';
import 'stored_path_untyped_leak.dart';

/// 测试里的 `expect(actual, matcher)` 不许一边是 fushi_core 的路径值、另一边是字符串
/// （含 `equals('…')` / `endsWith('…')` / `contains('…')` 这类字符串匹配器、
/// `List<String>` 对 `Iterable<StoredPath>`）。路径值是 `StoredPath` 与编码 / JSON 路径列的
/// 类型化模型（`List<StoredPath>` 清单、字幕来源、播放列表、打开快照，
/// [StoredPathCompareByValue.isPathValueType]）：`expect(row.audioPathsJson, '{坏 JSON')`
/// 与 `expect(row.subtitleSource, '/a.ass')` 同样永远不成立。
///
/// 被守住的那类问题：`expect` 的两个形参都是 `dynamic`，路径列换成 `StoredPath` 后
/// `expect(row.videoPath, '/a.mkv')` 照样编过，跑起来才红（`not an <Instance of
/// 'String'>`），而且只在真跑到那一条时才暴露——一次改不全，一轮轮按运行结果补。
/// 由分析器一次把它们全找出来：要比本机路径就 `rootRegistry.resolve(actual)` / `tryResolve(actual)`，要比
/// 库内值就把期望写成 `rootRegistry.toStored(…)`。
class StoredPathExpectMismatch extends RatchetedRule {
  StoredPathExpectMismatch()
    : super(StoredPathExpectMismatches.ledger, description: '测试断言路径值显式换算');

  static const String ruleName = StoredPathExpectMismatches.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't compare a StoredPath with a string in expect ({0}): {1}",
    correctionMessage:
        'Compare like with like: rootRegistry.tryResolveNullable(actual) against '
        'a local path, or rootRegistry.toStored(expected) against a StoredPath.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} StoredPath/string expect(s) ({0}) in this file '
        'but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/stored_path_expect_mismatch.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  /// 参数是字符串时整体当字符串比较的匹配器（`package:matcher`）。
  static const Set<String> stringMatchers = <String>{
    'equals',
    'endsWith',
    'startsWith',
    'contains',
    'equalsIgnoringCase',
    'equalsIgnoringWhitespace',
    'stringContainsInOrder',
    'matches',
  };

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

  static bool isExpect(MethodInvocation node) {
    if (node.methodName.name != 'expect' &&
        node.methodName.name != 'expectLater') {
      return false;
    }
    final Uri? library = node.methodName.element?.library?.uri;
    if (library == null || library.scheme != 'package') return false;
    final String package = library.pathSegments.first;
    return package == 'matcher' ||
        package == 'test' ||
        package == 'test_api' ||
        package == 'flutter_test';
  }

  static bool isStringType(DartType? type) =>
      type is InterfaceType && type.isDartCoreString;

  /// [type] 的元素类型（Iterable 家族）。
  static DartType? elementType(DartType? type) {
    if (type is! InterfaceType) return null;
    for (final InterfaceType t in <InterfaceType>[
      type,
      ...type.allSupertypes,
    ]) {
      if (t.element.name == 'Iterable' &&
          t.element.library.uri.toString() == 'dart:core' &&
          t.typeArguments.length == 1) {
        return t.typeArguments.first;
      }
    }
    return null;
  }
}

/// 一侧的「形状」：StoredPath 值、字符串值，或都不是。
enum _Side { storedPath, string, other }

class _Collector extends RecursiveAstVisitor<void> {
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (StoredPathExpectMismatch.isExpect(node)) {
      final NodeList<Argument> args = node.argumentList.arguments;
      if (args.length >= 2) {
        final Expression actual = args[0].argumentExpression;
        final Expression matcher = args[1].argumentExpression;
        final (_Side, _Side) sides = (
          _sideOfValue(actual.staticType),
          _sideOfMatcher(matcher),
        );
        final bool scalar =
            (sides.$1 == _Side.storedPath && sides.$2 == _Side.string) ||
            (sides.$1 == _Side.string && sides.$2 == _Side.storedPath);
        final (_Side, _Side) elements = (
          _sideOfValue(StoredPathExpectMismatch.elementType(actual.staticType)),
          _sideOfValue(
            StoredPathExpectMismatch.elementType(matcher.staticType),
          ),
        );
        // `expect(paths, contains('/a'))`：序列对单个元素的匹配器。
        final _Side elementMatcher = _sideOfElementMatcher(matcher);
        final bool iterable =
            (elements.$1 == _Side.storedPath &&
                (elements.$2 == _Side.string ||
                    elementMatcher == _Side.string)) ||
            (elements.$1 == _Side.string &&
                (elements.$2 == _Side.storedPath ||
                    elementMatcher == _Side.storedPath));
        if (scalar || iterable) {
          final bool actualIsPath = scalar
              ? sides.$1 == _Side.storedPath
              : elements.$1 == _Side.storedPath;
          sites.add(
            RuleSite(
              actual,
              StoredPathExpectMismatches.mismatchKind,
              '${scalar ? '' : 'elements: '}'
              '${actualIsPath ? 'actual' : 'expected'} is a StoredPath, the '
              'other side a string; the expectation can never hold.',
            ),
          );
        }
      }
    }
    super.visitMethodInvocation(node);
  }

  static _Side _sideOfValue(DartType? type) {
    if (StoredPathUntypedLeak.isStoredPath(type) ||
        StoredPathCompareByValue.isPathValueType(type)) {
      return _Side.storedPath;
    }
    if (StoredPathExpectMismatch.isStringType(type)) return _Side.string;
    return _Side.other;
  }

  /// 序列匹配器 `contains(x)`（含 `isNot(contains(x))`）里 x 的形状。
  static _Side _sideOfElementMatcher(Expression matcher) {
    if (matcher is! MethodInvocation || matcher.target != null) {
      return _Side.other;
    }
    final NodeList<Argument> args = matcher.argumentList.arguments;
    if (args.length != 1) return _Side.other;
    final Expression inner = args.first.argumentExpression;
    final String name = matcher.methodName.name;
    if (name == 'isNot') return _sideOfElementMatcher(inner);
    if (name != 'contains') return _Side.other;
    return _sideOfValue(inner.staticType);
  }

  /// 匹配器一侧：字面值按类型；`equals(x)` / `endsWith('…')` 这类按参数；`isNot(m)` 往里看。
  static _Side _sideOfMatcher(Expression matcher) {
    final _Side direct = _sideOfValue(matcher.staticType);
    if (direct != _Side.other) return direct;
    if (matcher is! MethodInvocation || matcher.target != null) {
      return _Side.other;
    }
    final Uri? library = matcher.methodName.element?.library?.uri;
    if (library == null ||
        library.scheme != 'package' ||
        library.pathSegments.first != 'matcher') {
      return _Side.other;
    }
    final NodeList<Argument> args = matcher.argumentList.arguments;
    if (args.length != 1) return _Side.other;
    final Expression inner = args.first.argumentExpression;
    final String name = matcher.methodName.name;
    if (name == 'isNot') return _sideOfMatcher(inner);
    if (!StoredPathExpectMismatch.stringMatchers.contains(name)) {
      return _Side.other;
    }
    return _sideOfValue(inner.staticType);
  }
}
