import 'ledger.dart';

/// `fushi_no_legacy_design_import` 的账：规则说明见
/// `lib/src/rules/no_legacy_design_import.dart`。
abstract final class LegacyDesignImports {
  static const String ruleName = 'fushi_no_legacy_design_import';

  static const String material = 'package:flutter/material.dart';
  static const String cupertino = 'package:flutter/cupertino.dart';

  /// 豁免只收「必须把旧 SDK 类型交给未迁移第三方包」的文件。
  static const List<Allowance> exemptions = <Allowance>[
    Allowance(
      'fushi/lib/src/utils/adaptive/legacy_design_compat.dart',
      material,
      1,
      '把新主题 / 本地化桥给未迁移第三方组件，需要旧 Material 祖先',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/changelog_page.dart',
      material,
      1,
      'flutter_markdown 0.6 的 MarkdownStyleSheet.fromTheme 只收旧 ThemeData',
    ),
    Allowance(
      'fushi/lib/src/utils/misc/update_checker.dart',
      material,
      1,
      'flutter_markdown 0.6 的 MarkdownStyleSheet.fromTheme 只收旧 ThemeData',
    ),
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>['fushi/lib/'],
    kinds: <String>{material, cupertino},
    allowances: exemptions,
  );
}
