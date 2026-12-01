import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/stat_fact_reads_via_service.dart';
import '../ratchet.dart';

/// 统计只经事实面读（架构重构 Q2，stat-facts-no-resident-state）：喂统计事实面的
/// 那批整表读取（[StatFactReads.factReads]：legacy 四表、学习段、游玩日合计、计数面）
/// 只在统计模块里调，别处要统计一律 `loadStatFacts` / `StatFactsService`（fushi_engine
/// `stats/stat_facts.dart`）。
///
/// 被守住的那类问题：页面 / 服务自己扫一遍统计表、自己累加——每个消费者各读一遍全
/// 历史、各派生一遍（事实面有共享缓存与在途合并，自己读的绕过了它），口径（Profile
/// 隔离、legacy 可见性、身份回退）还各写一份。
///
/// 判据：引用解析到 `package:fushi_core/src/database/database.dart` 库里（`FushiDatabase`
/// 及其 part 里的 mixin）名字在 [StatFactReads.factReads] 里的方法——调用、tear-off、
/// 经子类 / 别名的引用都算；文档注释里的 `[getXxx]` 不算。kind = 方法名，豁免按
/// 「文件 × 方法」计数。统计模块（[StatFactReads.statsModules]）记在账的 `uncounted` 里。
class StatFactReadsViaService extends RatchetedRule {
  StatFactReadsViaService()
    : super(StatFactReads.ledger, description: '统计只经事实面读');

  static const String ruleName = StatFactReads.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't read {0} directly: {1}",
    correctionMessage:
        'Read statistics through loadStatFacts / StatFactsService '
        '(packages/fushi_engine/lib/stats/stat_facts.dart).',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} direct {0} read(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/stat_fact_reads_via_service.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final _Collector collector = _Collector(repoRelativePath(context)!);
    unit.accept(collector);
    return collector.sites;
  }
}

/// `FushiDatabase` 及其 part 文件所在的库。
const String _databaseLibrary = 'package:fushi_core/src/database/database.dart';

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.path);

  /// 正在看的文件（仓库相对路径）。
  final String path;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final String name = node.name;
    if (!StatFactReads.factReads.contains(name)) return;
    if (node.inDeclarationContext()) return;
    final Element? element = node.element;
    if (element is! ExecutableElement) return;
    final Element base = element.baseElement;
    if (base.library?.uri.toString() != _databaseLibrary) return;
    if (StatFactReads.ledger.isUncounted(path, name)) return;
    sites.add(
      RuleSite(
        node,
        name,
        'it bypasses the shared stat facts (cache, in-flight merge, profile '
        'and legacy visibility rules).',
      ),
    );
  }
}
