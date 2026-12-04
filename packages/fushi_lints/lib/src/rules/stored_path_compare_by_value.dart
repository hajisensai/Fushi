import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/stored_path_compare_by_value.dart';
import '../ratchet.dart';

/// 路径列（Dart 类型是 fushi_core 的 `StoredPath`）上不许用 drift 按库内文本处理的 API：
/// 文本比较 `equals` / `isIn` / `isNotIn`（一律用按值比较的 `equalsValue` / `isInValues` /
/// `isNotInValues`），以及 `TypedResult.read(列)`（拿到的是库内文本，用
/// `readWithConverter`）。
///
/// 被守住的那类问题：带转换器的列上，drift 的 `equals(String)` 比的是**库内文本**
/// （`fushi-root://…` / `fushi-src://<id>/…` / `fushi-ext:…`），调用方手里的却是本机
/// 绝对路径——类型检查照样通过（列的 SQL 类型就是 `String`），查询永远匹配不到，
/// 「按路径改写 / 删除」静默变成什么都不做（v183 D2 把路径列换成 `StoredPath` 后，
/// 视频改名迁库、目录合集换键、字幕校对按视频取作品都这样失效过）。按值比较的版本
/// 先经列转换器换成库内形态再比，传的是 `StoredPath`，类型上就排除了混用。
///
/// 按接收者的静态类型认（drift 的 `GeneratedColumnWithTypeConverter`，且 Dart 类型是
/// fushi_core 的路径值类型：`StoredPath`，或 `stored_path_values.dart` 里元素为
/// `StoredPath` 的类型化模型——字幕来源、播放列表、打开快照，及它们的 `List`），比较
/// 方法按解析出的元素认（声明在 drift 里），不按名字字面量。编码 / JSON 路径列同样按
/// 库内文本存，`equals` / `read` 一样拿到的是逻辑路径文本，一并管。
class StoredPathCompareByValue extends RatchetedRule {
  StoredPathCompareByValue()
    : super(StoredPathComparisons.ledger, description: '路径列按值比较');

  static const String ruleName = StoredPathComparisons.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't compare a StoredPath column as text ({0}): {1}",
    correctionMessage:
        'Use equalsValue / isInValues / isNotInValues with a StoredPath '
        '(rootRegistry.toStored(localPath)).',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} StoredPath text comparison(s) ({0}) in this file '
        'but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/stored_path_compare_by_value.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  /// drift 按库内文本比较的方法 → 按值比较的对应方法。
  static const Map<String, String> textComparisons = <String, String>{
    'equals': 'equalsValue',
    'isIn': 'isInValues',
    'isNotIn': 'isNotInValues',
  };

  /// 路径值类型所在的库：`StoredPath` 本身与元素为 `StoredPath` 的类型化列模型。
  static const Set<String> _pathValueLibraries = <String>{
    'package:fushi_core/src/storage/stored_path.dart',
    'package:fushi_core/src/storage/stored_path_values.dart',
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

  /// [type] 是不是路径列：Dart 类型为路径值类型（`StoredPath` 或元素为 `StoredPath` 的
  /// 类型化模型，含可空与 `List<…>`）的 drift 转换器列。
  static bool isStoredPathColumn(DartType? type) {
    if (type is! InterfaceType) return false;
    for (final InterfaceType t in <InterfaceType>[
      type,
      ...type.allSupertypes,
    ]) {
      if (t.element.name != 'GeneratedColumnWithTypeConverter' ||
          !_isDrift(t.element.library.uri)) {
        continue;
      }
      return isPathValueType(t.typeArguments.first);
    }
    return false;
  }

  /// [type] 是不是路径值类型：`StoredPath`、`stored_path_values.dart` 的类型化列模型
  /// （字幕来源、播放列表条目、打开快照），或元素为它们的 `List`（含可空）。
  static bool isPathValueType(DartType? type) {
    if (type is! InterfaceType) return false;
    if (_pathValueLibraries.contains(type.element.library.uri.toString())) {
      return true;
    }
    return type.isDartCoreList && isPathValueType(type.typeArguments.first);
  }

  static bool _isDrift(Uri uri) =>
      uri.scheme == 'package' &&
      uri.pathSegments.isNotEmpty &&
      uri.pathSegments.first == 'drift';
}

class _Collector extends RecursiveAstVisitor<void> {
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String name = node.methodName.name;
    final String? byValue = StoredPathCompareByValue.textComparisons[name];
    final Uri? declaredIn = node.methodName.element?.library?.uri;
    if (byValue != null &&
        declaredIn != null &&
        StoredPathCompareByValue._isDrift(declaredIn) &&
        StoredPathCompareByValue.isStoredPathColumn(
          node.realTarget?.staticType,
        )) {
      sites.add(
        RuleSite(
          node.methodName,
          StoredPathComparisons.textCompareKind,
          '$name compares the stored text, not the path; use $byValue.',
        ),
      );
    }
    // `typedResult.read(t.path)`：带转换器的列在 `selectOnly` / join 结果上用 `read`
    // 拿到的是库内文本（列的 SQL 类型），要 Dart 值得 `readWithConverter`。
    if (name == 'read' &&
        declaredIn != null &&
        StoredPathCompareByValue._isDrift(declaredIn) &&
        node.argumentList.arguments.length == 1 &&
        StoredPathCompareByValue.isStoredPathColumn(
          node.argumentList.arguments.first.argumentExpression.staticType,
        )) {
      sites.add(
        RuleSite(
          node.methodName,
          StoredPathComparisons.textCompareKind,
          'read returns the stored text of a StoredPath column; use '
          'readWithConverter.',
        ),
      );
    }
    super.visitMethodInvocation(node);
  }
}
