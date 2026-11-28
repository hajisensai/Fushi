import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/platform_dirs_via_app_paths.dart';
import '../ratchet.dart';

/// 平台目录（`path_provider` 的 `get*Directory*`）只经 `AppPaths` 解析。
///
/// TODO-935 E0：应用数据根目录的唯一入口是 `fushi/lib/src/storage/app_paths.dart`
/// 的 `AppPaths`（桌面自定义数据根、`FUSHI_TEST_ROOT` 注入都只在那里生效）。别处
/// 直连 `path_provider` 拿到的是平台默认目录，跟不上自定义数据根。
///
/// 按引用解析出的**函数**判定：调用、tear-off（`resolver ??= getXxxDirectory`）、
/// 加前缀导入都算；`show` 组合子与文档注释里的 `[getXxx]` 不算。
///
/// 豁免表是 2026-11-28 迁移时 `fushi/lib` 的现存直连点，按「文件 × 具体函数」
/// 计数（棘轮：只减不增，迁完一处就把数字调小，归零删行）。按函数分开计，是为了
/// 保住旧守卫「收敛过的模块不再直连 documents / support 根」的那层约束：只登记了
/// getTemporaryDirectory 的文件新写一处 getApplicationDocumentsDirectory 照样红。
class PlatformDirsViaAppPaths extends RatchetedRule {
  PlatformDirsViaAppPaths()
    : super(PlatformDirs.ledger, description: '平台目录只经 AppPaths 解析');

  static const String ruleName = PlatformDirs.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't call path_provider's {0}() directly: {1}",
    correctionMessage:
        'Use AppPaths (fushi/lib/src/storage/app_paths.dart) so the custom '
        'data root and FUSHI_TEST_ROOT apply.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} direct {0}() reference(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/platform_dirs_via_app_paths.dart.',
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
  void visitShowCombinator(ShowCombinator node) {}

  @override
  void visitHideCombinator(HideCombinator node) {}

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element is TopLevelFunctionElement &&
        element.library.uri.isScheme('package') &&
        element.library.uri.path.startsWith('path_provider/')) {
      sites.add(
        RuleSite(
          node,
          element.name!,
          'it returns the platform default and ignores the custom data root.',
        ),
      );
    }
  }
}
