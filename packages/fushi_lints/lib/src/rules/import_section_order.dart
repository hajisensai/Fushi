import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/import_section_order.dart';
import '../ratchet.dart';

/// import 按分段排：`dart:` → `package:` → 相对路径，后一段的 import 不许出现在
/// 前一段之前。
///
/// 起因：#4723 用脚本给约 30 个文件补 `package:fushi_core/sha256_digest.dart`，
/// 一律插在文件第一行、`dart:` 之前；仓库没开 `directives_ordering`（全仓约 5800
/// 个文件段内不按字母排，开它等于一次全仓改写），分析器一声不吭。这里只管分段
/// 顺序这一层：脚本 / 手工插 import 插错段是能出错的那一类，段内字母序交给
/// 编辑器的 Organize Imports。
///
/// 条件导入按默认 URI 归段；`export` 不在此列。命中的是「排在了比它靠后的分段
/// 之后」的那条 import。
class ImportSectionOrderRule extends RatchetedRule {
  ImportSectionOrderRule()
    : super(ImportSectionOrder.ledger, description: 'import 分段顺序');

  static const String ruleName = ImportSectionOrder.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    'Import out of section ({0}): {1}',
    correctionMessage:
        "Put 'dart:' imports first, then 'package:' imports, then relative "
        'imports.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} import(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/import_section_order.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  /// 分段序号：`dart:` 0、`package:` 1、其余（相对路径）2。
  static int sectionOf(String uri) {
    if (uri.startsWith('dart:')) return 0;
    if (uri.startsWith('package:')) return 1;
    return 2;
  }

  static const List<String> _sectionNames = <String>[
    "'dart:'",
    "'package:'",
    'relative',
  ];

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final List<RuleSite> sites = <RuleSite>[];
    int latest = 0;
    for (final Directive d in unit.directives) {
      if (d is! ImportDirective) continue;
      final String? uri = d.uri.stringValue;
      if (uri == null) continue;
      final int section = sectionOf(uri);
      if (section < latest) {
        sites.add(
          RuleSite(
            d,
            ImportSectionOrder.outOfSection,
            '$uri belongs before the ${_sectionNames[latest]} imports',
          ),
        );
      } else {
        latest = section;
      }
    }
    return sites;
  }
}
