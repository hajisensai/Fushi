import 'dart:io';

import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';
import 'package:analyzer/file_system/file_system.dart';

import 'ledger/ledger.dart';

export 'ledger/ledger.dart' show Allowance, RuleLedger;

/// 设为 `1` 时，插件在每个被分析的文件上额外报「在跑」的 info 诊断（哨兵
/// `fushi_lints_loaded` 与各规则自己的 `<规则名>_active`），供 `tool/gate.dart`
/// 对账；分析服务器与插件进程都继承 `dart analyze` 的环境。平时不设，什么都不报。
const String sentinelEnvVar = 'FUSHI_LINTS_SENTINEL';

bool get sentinelRequested => Platform.environment[sentinelEnvVar] == '1';

/// 规则「在跑」诊断的 code 后缀：`<规则名>_active`。
const String activeCodeSuffix = '_active';

/// 规则在一个编译单元里找到的一处命中。
///
/// [kind] 区分同一条规则下的不同对象（例如「SegmentedButton」与「TabBar」），
/// 豁免按 kind 分别计数；[detail] 进违规消息，说明这一处为什么不行、该怎么改；
/// [allowable] 为 false 的命中不吃豁免额度，一律报。
final class RuleSite {
  const RuleSite(this.node, this.kind, this.detail, {this.allowable = true});

  final AstNode node;
  final String kind;
  final String detail;
  final bool allowable;
}

/// 把一个文件换算成仓库相对路径（`fushi/lib/...`、`packages/fushi_engine/lib/...`）。
///
/// 用分析器给出的 pub 包根定位：包根目录名就是包目录名，包根的父目录叫
/// `packages` 时前面补上 `packages/`。不在任何 pub 包里的文件返回 null。
String? repoRelativePath(RuleContext context) {
  final File? file = context.currentUnit?.file;
  final Folder? root = context.package?.root;
  if (file == null || root == null) return null;
  final String rootPath = root.path;
  final String filePath = file.path;
  if (!filePath.startsWith(rootPath)) return null;
  final String inPackage = filePath
      .substring(rootPath.length)
      .replaceAll(r'\', '/')
      .replaceFirst(RegExp(r'^/+'), '');
  final Folder? parent = root.parent;
  final String prefix = parent != null && parent.shortName == 'packages'
      ? 'packages/'
      : '';
  return '$prefix${root.shortName}/$inPackage';
}

/// 「找命中 → 按精确豁免计数 → 报违规或报豁免过期」的公共骨架。
///
/// 子类只写两件事：自己的诊断 code 与命中 [collect]。作用域、豁免、kind 一律从
/// [ledger] 读——那是规则放行面的唯一真相（`lib/src/ledger/`），门跨提交比较的
/// 也是它，规则类不许另写一份。豁免不用 `// ignore:` 在业务代码里铺（门会拒）。
abstract class RatchetedRule extends MultiAnalysisRule {
  RatchetedRule(this.ledger, {required super.description})
    : super(name: ledger.name);

  final RuleLedger ledger;

  /// 违规诊断；消息里的 `{0}` 是命中的 [RuleSite.kind]，`{1}` 是 [RuleSite.detail]。
  LintCode get violationCode;

  /// 豁免过期诊断；`{0}` kind，`{1}` 登记的额度，`{2}` 实际命中数。
  LintCode get staleCode;

  /// 「这条规则在这个文件上真的跑了」：[sentinelRequested] 时在作用域内的每个
  /// 文件头上报一条。由规则自己报而不是由哨兵代答——规则被
  /// `plugins: fushi_lints: diagnostics:` 之类的配置关掉时，这条就不会出现。
  late final LintCode activeCode = LintCode(
    '$name$activeCodeSuffix',
    'fushi_lints rule active: {0}',
    severity: DiagnosticSeverity.INFO,
  );

  List<Allowance> get allowances => ledger.allowances;

  bool appliesTo(String repoPath) => ledger.appliesTo(repoPath);

  List<RuleSite> collect(CompilationUnit unit, RuleContext context);

  @override
  List<DiagnosticCode> get diagnosticCodes => <DiagnosticCode>[
    violationCode,
    staleCode,
    activeCode,
  ];

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addCompilationUnit(this, _UnitVisitor(this, context));
  }

  void _check(CompilationUnit unit, RuleContext context) {
    final String? path = repoRelativePath(context);
    if (path == null || !appliesTo(path)) return;
    if (sentinelRequested) {
      reportAtOffset(
        0,
        0,
        diagnosticCode: activeCode,
        arguments: <Object>[name],
      );
    }
    final List<RuleSite> sites = collect(unit, context);
    assert(
      sites.every((RuleSite site) => ledger.manages(site.kind)),
      '$name: collect() 产出了不在账本 kinds 里的 kind，门会把它当成新纳入的',
    );
    final Map<String, int> budget = <String, int>{
      for (final Allowance a in allowances)
        if (a.path == path) a.kind: a.count,
    };
    final Map<String, List<RuleSite>> byKind = <String, List<RuleSite>>{};
    for (final RuleSite site in sites) {
      if (!site.allowable) {
        _violation(site);
        continue;
      }
      (byKind[site.kind] ??= <RuleSite>[]).add(site);
    }
    for (final MapEntry<String, List<RuleSite>> e in byKind.entries) {
      final int allowed = budget[e.key] ?? 0;
      if (e.value.length > allowed) {
        for (final RuleSite site in e.value) {
          _violation(site);
        }
      }
    }
    for (final MapEntry<String, int> e in budget.entries) {
      final int found = byKind[e.key]?.length ?? 0;
      if (found < e.value) {
        reportAtOffset(
          0,
          0,
          diagnosticCode: staleCode,
          arguments: <Object>[e.key, e.value, found],
        );
      }
    }
  }

  void _violation(RuleSite site) {
    reportAtNode(
      site.node,
      diagnosticCode: violationCode,
      arguments: <Object>[site.kind, site.detail],
    );
  }
}

class _UnitVisitor extends SimpleAstVisitor<void> {
  _UnitVisitor(this.rule, this.context);

  final RatchetedRule rule;
  final RuleContext context;

  @override
  void visitCompilationUnit(CompilationUnit node) => rule._check(node, context);
}
