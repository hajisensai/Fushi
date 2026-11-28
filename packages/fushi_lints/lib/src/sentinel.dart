import 'dart:io';

import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'ratchet.dart';

/// 「插件已加载」哨兵：环境变量 [envVar] 为 `1` 时，在每个被分析的编译单元头上
/// 报一条 [code]，消息里带三样实况——插件算出的仓库相对路径、对这个文件生效的
/// 规则、注册表里的全部规则。
///
/// 为什么需要它：插件由分析服务器自己装（`~/.dartServer/.plugin_manager`），装
/// 不上、版本对不上、离线没缓存时分析器**不报错**，只是没有任何插件诊断，
/// `analyze` 照样 `No issues found`。规则取代的文本守卫已经删掉，这种失效没有
/// 别的东西会红。`tool/gate.dart` 在每个挂载点带着这个环境变量跑一次 analyze，
/// 断言哨兵出现、且三样实况与它自己按仓库算出来的一致：没加载、路径换算失效
/// （规则会整条静默跳过）、跑的是旧编译产物，都会让门变红。
///
/// 平时（环境变量未设）这条规则什么都不报，不影响 `flutter analyze` 的零诊断。
class FushiLintsLoaded extends AnalysisRule {
  FushiLintsLoaded(this._rules)
    : super(name: ruleName, description: 'fushi_lints 插件已加载的哨兵');

  static const String ruleName = 'fushi_lints_loaded';

  /// 设为 `1` 才报哨兵；分析服务器与插件进程都继承 `dart analyze` 的环境。
  static const String envVar = 'FUSHI_LINTS_SENTINEL';

  /// 消息各段的分隔符与键；[SentinelReport.parse] 按同一份常量解析。
  static const String fieldSeparator = '; ';
  static const String fileKey = 'file=';
  static const String appliesKey = 'applies=';
  static const String rulesKey = 'rules=';

  static const LintCode code = LintCode(
    ruleName,
    'fushi_lints loaded$fieldSeparator$fileKey{0}$fieldSeparator'
    '$appliesKey{1}$fieldSeparator$rulesKey{2}',
    severity: DiagnosticSeverity.INFO,
  );

  final List<RatchetedRule> _rules;

  @override
  DiagnosticCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    if (Platform.environment[envVar] != '1') return;
    registry.addCompilationUnit(this, _SentinelVisitor(this, context));
  }

  void _report(RuleContext context) {
    final String? path = repoRelativePath(context);
    reportAtOffset(
      0,
      0,
      arguments: <Object>[
        path ?? SentinelReport.unresolved,
        <String>[
          if (path != null)
            for (final RatchetedRule r in _rules)
              if (r.appliesTo(path)) r.name,
        ].join(','),
        <String>[for (final RatchetedRule r in _rules) r.name].join(','),
      ],
    );
  }
}

class _SentinelVisitor extends SimpleAstVisitor<void> {
  _SentinelVisitor(this.rule, this.context);

  final FushiLintsLoaded rule;
  final RuleContext context;

  @override
  void visitCompilationUnit(CompilationUnit node) => rule._report(context);
}

/// 一条哨兵诊断消息解析出的实况。
final class SentinelReport {
  const SentinelReport(this.file, this.applies, this.rules);

  /// 插件没能把文件换算成仓库相对路径时 [file] 的取值。
  static const String unresolved = '<unresolved>';

  final String file;
  final List<String> applies;
  final List<String> rules;

  /// 解析 [FushiLintsLoaded.code] 的消息；不是哨兵消息返回 null。
  static SentinelReport? parse(String message) {
    final List<String> parts = message.split(FushiLintsLoaded.fieldSeparator);
    String? field(String key) {
      for (final String p in parts) {
        if (p.startsWith(key)) return p.substring(key.length).trim();
      }
      return null;
    }

    final String? file = field(FushiLintsLoaded.fileKey);
    final String? applies = field(FushiLintsLoaded.appliesKey);
    final String? rules = field(FushiLintsLoaded.rulesKey);
    if (file == null || applies == null || rules == null) return null;
    List<String> names(String csv) => <String>[
      for (final String n in csv.split(','))
        if (n.trim().isNotEmpty) n.trim(),
    ];
    return SentinelReport(file, names(applies), names(rules));
  }
}
