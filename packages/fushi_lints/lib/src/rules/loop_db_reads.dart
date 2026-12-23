import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/loop_db_reads.dart';
import '../per_iteration.dart';
import '../ratchet.dart';

/// 循环里不许逐条调有批量版的数据库单条读口。
///
/// 被守住的那类问题：列合集成员写成
/// `for (item in items) await db.getVideoBookByBookUid(item.entryKey)`，每个成员跨
/// isolate 往返一次；作品资料逐季、逐集、逐个演职员各查一遍，一部长篇就是几千条
/// 语句。单条读口用起来最顺手，每个新入口都会再写一遍，所以由规则拦。
///
/// 判据：调用 / tear-off fushi_core 或 fushi_engine 里声明的、[LoopDbReads.batchOf]
/// 登记的方法或顶层函数，且这处代码在循环里会重复执行（[runsPerIteration]）。
///
/// 循环里每一项之间有网络 / 长耗时 IO、必须读到那一刻的新值，或者循环本身就要逐项
/// 重读确认的，登记豁免并写明理由。
class LoopDbReadsRule extends RatchetedRule {
  LoopDbReadsRule() : super(LoopDbReads.ledger, description: '循环里不逐条读库，用批量读口');

  static const String ruleName = LoopDbReads.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    '{0} is called once per loop iteration: the number of queries grows with '
    'the library. Use {1}.',
    correctionMessage:
        'Collect the keys first, then read them once with the batch method '
        '(see LoopDbReads.batchOf in '
        'packages/fushi_lints/lib/src/ledger/loop_db_reads.dart).',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} per-entry read(s) in a loop ({0}) in this file '
        'but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/loop_db_reads.dart.',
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

  static const Set<String> _packages = <String>{'fushi_core', 'fushi_engine'};

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (LoopDbReads.batchOf[node.name] case final String batch
        when _isRegisteredReader(node.element) && runsPerIteration(node)) {
      sites.add(RuleSite(node, node.name, batch));
    }
    super.visitSimpleIdentifier(node);
  }

  static bool _isRegisteredReader(Element? element) {
    if (element is! MethodElement && element is! TopLevelFunctionElement) {
      return false;
    }
    final Uri? uri = element!.library?.uri;
    return uri != null &&
        uri.isScheme('package') &&
        uri.pathSegments.isNotEmpty &&
        _packages.contains(uri.pathSegments.first);
  }
}
